defmodule Chronos.SpatialProbe do
  @moduledoc """
  One measured receiver at the selected simulation tick, optionally at a
  temporary coordinate. A probe never changes session geometry or time.
  """

  alias Chronos.{RunState, Scene, SimFrame, SourceExperiment, SourcePolicy, World}
  alias Chronos.Channel.{Physics, Version}

  @max_height_m 5
  @display_cap 64

  @doc "Bind the studio's equal-input teaching modes to the current scene."
  def studio_policy(world, mode, serving_id, opts)
      when mode in ["independent", "synchronized_shared"] do
    seed = Keyword.fetch!(opts, :seed)

    sources =
      world
      |> bindings(:tx)
      |> Enum.with_index()
      |> Enum.map(fn {node, index} ->
        Map.merge(node, %{
          "waveform_seed" => if(mode == "independent", do: rem(seed + index, 4_294_967_296)),
          "tx_power_dbm" => Physics.tx_power_dbm(opts),
          "tx_gain_dbi" => Physics.tx_gain_dbi(opts),
          "phase_rad" => 0.0,
          "modulation" => studio_modulation(opts)
        })
      end)

    serving = Enum.find(sources, &(&1["node_id"] == serving_id))

    input = %{
      "version" => 1,
      "mode" => mode,
      "serving_source_key" => serving && serving["key"],
      "shared_waveform_seed" => if(mode == "synchronized_shared", do: seed),
      "sources" => sources,
      "receivers" => bindings(world, :rx)
    }

    with {:ok, policy} <- SourcePolicy.parse(input, world),
         do: {:ok, SourcePolicy.encode(policy)}
  end

  def studio_policy(_world, "legacy", _serving, _opts), do: {:ok, nil}
  def studio_policy(_world, _mode, _serving, _opts), do: {:error, :invalid_source_mode}

  @doc "Return finite-block measurements; null values preserve explicit states."
  def render(%World{} = world, receiver_id, position, raw_policy, opts) do
    with {:ok, receiver} <- resolve_receiver(world, receiver_id),
         {:ok, location} <- location(world, receiver, position, opts),
         {:ok, probe_world} <- World.move_node(world, receiver.id, location, receiver.vel),
         {:ok, result} <- observe(probe_world, receiver.id, raw_policy, opts) do
      {:ok,
       Map.merge(result, %{
         point_m: Tuple.to_list(location),
         tick: Keyword.fetch!(opts, :tick),
         run_seed: Keyword.fetch!(opts, :seed),
         model_version: Version.from_opts(opts),
         link_budget_mode: to_string(Physics.link_budget_mode(opts)),
         provenance: "selected_receiver_not_floor_estimate"
       })}
    end
  end

  def resolve_receiver(world, requested)
      when is_nil(requested) or is_binary(requested) or is_atom(requested) do
    world
    |> World.nodes_by_type(:rx)
    |> Enum.sort_by(&to_string(&1.id))
    |> Enum.find(&(is_nil(requested) or to_string(&1.id) == to_string(requested)))
    |> case do
      %World.Node{} = node -> {:ok, node}
      _ -> {:error, :unknown_receiver}
    end
  end

  def resolve_receiver(_world, _requested), do: {:error, :unknown_receiver}

  defp location(_world, receiver, nil, _opts), do: {:ok, receiver.pos}

  defp location(world, _receiver, [x, y, z], opts) do
    bounds = Keyword.get_lazy(opts, :bounds, fn -> Scene.bounds(world) end)
    actual = Scene.bounds(world, padding: 0)
    {min_x, min_y} = bounds.min
    {max_x, max_y} = bounds.max
    {actual_min_x, actual_min_y} = actual.min
    {actual_max_x, actual_max_y} = actual.max

    if Enum.all?([x, y, z], &Physics.finite?/1) and
         x >= min(min_x, actual_min_x) and x <= max(max_x, actual_max_x) and
         y >= min(min_y, actual_min_y) and y <= max(max_y, actual_max_y) and
         abs(z) <= @max_height_m do
      {:ok, {x * 1.0, y * 1.0, z * 1.0}}
    else
      {:error, :point_outside_bounds}
    end
  end

  defp location(_world, _receiver, _point, _opts), do: {:error, :invalid_point}

  defp observe(world, receiver, nil, opts) do
    metrics = SimFrame.metrics(world, Keyword.put(opts, :receiver_id, receiver))
    radio = metrics.radio
    paths = metrics.dsp_path_set || %{}

    {:ok,
     %{
       source_mode: "legacy_shared_block",
       serving_source_key: nil,
       serving_transmitter_id: nil,
       receiver_id: to_string(receiver),
       receiver_key: to_string(receiver),
       expected_signal_power: radio.expected_clean_signal_power,
       expected_noise_power: radio.expected_noise_power,
       expected_interference_power: nil,
       observed_block_power: radio.observed_block_power,
       power_unit: radio.power_unit,
       noise_model: radio.noise_model,
       estimator: radio.estimator,
       snr_db: radio.estimated_snr_db,
       snr_state: radio.snr_state,
       sinr_db: nil,
       sinr_state: "no_interference_policy",
       ber: metrics.ber,
       path_count: metrics.path_count,
       dsp_path_cap: paths[:cap],
       display_path_cap: @display_cap,
       path_truncation: paths[:truncation],
       engine: radio.engine,
       noise_seed: radio.noise_seed,
       carrier_freq_hz: metrics.carrier_freq_hz
     }}
  end

  defp observe(world, receiver, policy, opts) do
    receiver_mode = Keyword.get(opts, :receiver_mode, :block)
    receiver_mode = if receiver_mode == :legacy, do: :block, else: receiver_mode
    opts = Keyword.merge(opts, display_paths: false, receiver_mode: receiver_mode)

    with {:ok, result} <- SourceExperiment.render(world, receiver, policy, opts) do
      m = result.metrics
      paths = result.dsp_path_set

      {:ok,
       m
       |> Map.take([
         :expected_signal_power,
         :expected_noise_power,
         :expected_interference_power,
         :observed_block_power,
         :power_unit,
         :noise_model,
         :estimator,
         :snr_db,
         :snr_state,
         :sinr_db,
         :sinr_state,
         :ber
       ])
       |> Map.merge(%{
         source_mode: result.policy["mode"],
         serving_source_key: result.serving_source_key,
         serving_transmitter_id: result.serving_transmitter_id,
         receiver_id: result.receiver_id,
         receiver_key: result.receiver_key,
         path_count: paths.count,
         dsp_path_cap: paths.cap,
         display_path_cap: @display_cap,
         path_truncation: paths.truncation,
         engine: result.engine,
         noise_seed: result.noise_seed,
         carrier_freq_hz: result.carrier_freq_hz
       })}
    end
  end

  defp bindings(world, type) do
    world
    |> World.nodes_by_type(type)
    |> Enum.sort_by(&to_string(&1.id))
    |> Enum.map(fn node ->
      id = to_string(node.id)
      digest = :crypto.hash(:sha256, id) |> Base.url_encode64(padding: false)
      %{"node_id" => id, "key" => to_string(type) <> "-" <> digest}
    end)
  end

  defp studio_modulation(opts) do
    case Keyword.get(opts, :modulation, RunState.new().modulation) do
      :auto -> "qpsk"
      scheme -> to_string(scheme)
    end
  end
end
