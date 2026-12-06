defmodule Chronos.SimFrame do
  @moduledoc """
  Builds the single JSON-safe frame consumed by the LiveView dashboard.

  A frame contains the scene geometry, every LOS/reflection path for display,
  the latest link metrics, and a small DSP snapshot (constellation, waveform,
  spectrum) for the first receiver.

  The JSON API reuses `metrics_and_dsp/2` to compute only the metrics and DSP
  snapshot, without the scene encoding or the display-path pass. The CSV export
  endpoints use `metrics/2`, which also skips the DSP snapshot.
  """

  alias Chronos.Channel
  alias Chronos.Channel.Physics
  alias Chronos.Geometry
  alias Chronos.Metrics
  alias Chronos.Material
  alias Chronos.Modem
  alias Chronos.Packing
  alias Chronos.SampleRate
  alias Chronos.Scene
  alias Chronos.Sim
  alias Chronos.World

  @constellation_points 128
  @waveform_points 128
  @spectrum_points 64
  @bit_count @constellation_points * 2

  @default_noise_power 0.01
  @default_tx_power 10
  @display_path_limit 64

  @type frame :: %{
          tick: non_neg_integer(),
          time_s: float(),
          bounds: %{min: [float()], max: [float()]},
          nodes: list(map()),
          walls: list(map()),
          paths: list(map()),
          metrics: map(),
          dsp: map()
        }

  @doc """
  Builds a frame for the current world.

  Options:

    * `:tick` - required, monotonically increasing frame number
    * `:seed` - deterministic noise seed (default `1`)
    * `:sample_rate` - samples per second (default `48_000.0`), a finite
      number in `Chronos.SampleRate.range/0` (1 kHz to 100 MHz); raising it
      resolves multipath delays into distinct taps but shortens the block's
      time span and costs more NIF work per second of signal
    * `:noise_power` - complex noise power (default `0.01`)
    * `:tx_power` - transmit power in dBm, integer `0..30` (default `10`);
      scales the rendered signal, not the noise
    * `:link_budget` - `:normalized` (default) or `:physical`; selects the
      channel's free-space amplitude mode
    * `:tx_gain_dbi` / `:rx_gain_dbi` - antenna gains in dBi (default `0`),
      applied by `:physical` mode
    * `:channel_model` - `:geometric` (default) or
      `{:statistical, profile}`; selects the ITU-R M.1225 TDL channel
    * `:delay_scale` - multiplier on the statistical profile's excess tap
      delays (default `1.0`, accepted range `0.1..1000.0`); illustrative time
      scaling, not a calibration
    * `:bounds` - fixed viewport bounds; derived from the world when absent

  Metrics carry the link-budget readout alongside the rendered values:
  `link_budget_mode` (string), `fspl_db` (free-space path loss at the
  first transmitter-receiver separation), and `tx_gain_dbi` / `rx_gain_dbi`.
  """
  @spec from_world(World.t(), keyword()) :: frame()
  def from_world(%World{} = world, opts) do
    tick = Keyword.fetch!(opts, :tick)
    bounds = Keyword.get_lazy(opts, :bounds, fn -> Scene.bounds(world) end)

    {metrics, dsp, render_opts} = metrics_and_dsp_with_opts(world, opts)

    %{
      tick: tick,
      time_s: world.time_s,
      bounds: Scene.to_map(bounds),
      nodes:
        world.nodes |> Map.values() |> Enum.sort_by(&to_string(&1.id)) |> Enum.map(&encode_node/1),
      walls:
        world.walls |> Map.values() |> Enum.sort_by(&to_string(&1.id)) |> Enum.map(&encode_wall/1),
      paths: build_paths(world, render_opts),
      metrics: metrics,
      dsp: dsp
    }
  end

  @doc """
  Computes only the link metrics and DSP snapshot for the first receiver.

  Skips scene encoding and the display-path pass, so JSON API responses do not
  pay for geometry they never return. Takes the same options as `from_world/2`:
  `:tick` is required; `:seed`, `:sample_rate`, `:noise_power`, `:tx_power`,
  `:link_budget`, `:tx_gain_dbi`, and `:rx_gain_dbi` are optional.
  """
  @spec metrics_and_dsp(World.t(), keyword()) :: {map(), map()}
  def metrics_and_dsp(%World{} = world, opts) do
    {metrics, dsp, _render_opts} = metrics_and_dsp_with_opts(world, opts)
    {metrics, dsp}
  end

  defp metrics_and_dsp_with_opts(world, opts) do
    case render_metrics(world, opts) do
      {:empty, metrics, render_opts} -> {metrics, empty_dsp(), render_opts}
      {:ok, metrics, samples, render_opts} -> {metrics, build_dsp(samples), render_opts}
    end
  end

  @doc """
  Computes only the link metrics for the first receiver, skipping the DSP
  snapshot. The CSV export endpoints emit metrics rows and never return
  constellation/waveform/spectrum data, so they avoid the spectrum transform.
  Takes the same options as `from_world/2`: `:tick` is required; `:seed`,
  `:sample_rate`, `:noise_power`, `:tx_power`, `:link_budget`, `:tx_gain_dbi`,
  and `:rx_gain_dbi` are optional.
  """
  @spec metrics(World.t(), keyword()) :: map()
  def metrics(%World{} = world, opts) do
    case render_metrics(world, opts) do
      {:empty, metrics, _render_opts} -> metrics
      {:ok, metrics, _samples, _render_opts} -> metrics
    end
  end

  defp render_metrics(world, opts) do
    tick = Keyword.fetch!(opts, :tick)
    seed = Keyword.get(opts, :seed, 1)

    sample_rate =
      opts
      |> Keyword.get(:sample_rate, SampleRate.default())
      |> SampleRate.validate!()

    noise_power = Keyword.get(opts, :noise_power, @default_noise_power)
    tx_power = Keyword.get(opts, :tx_power, @default_tx_power)

    render_opts =
      [
        sample_rate: sample_rate,
        noise_power: noise_power,
        seed: seed + tick,
        tx_power: tx_power,
        link_budget: Keyword.get(opts, :link_budget, :normalized),
        tx_gain_dbi: Keyword.get(opts, :tx_gain_dbi, 0.0),
        rx_gain_dbi: Keyword.get(opts, :rx_gain_dbi, 0.0)
      ] ++ Keyword.take(opts, [:channel_model, :delay_scale])

    build_metrics(world, render_opts)
  end

  # The dashboard draws the same paths the DSP renders, so the display paths
  # come straight from the channel model instead of a second copy of the
  # geometry code. Channel options (statistical TDL and its delay scale)
  # travel with the frame via render_opts so the canvas matches the rendered signal.
  defp build_paths(world, opts) do
    channel_opts = Keyword.put(opts, :max_paths, @display_path_limit)

    world
    |> nodes_of_type(:rx)
    |> Enum.flat_map(fn rx ->
      case Channel.paths_for_rx(world, rx.id, channel_opts) do
        {:ok, paths} -> Enum.map(paths, &encode_path/1)
        {:error, :unknown_rx} -> []
      end
    end)
  end

  defp build_metrics(world, opts) do
    # Fail loudly and uniformly on invalid channel opts before the readout
    # math touches them (the path models validate too, but the link metrics
    # run first).
    opts = Physics.validate_opts!(opts)
    link = link_metrics(world, opts)

    case nodes_of_type(world, :rx) do
      [] ->
        {:empty, Map.merge(empty_metrics(), link), opts}

      [rx | _] ->
        {bits, tx_block} = default_tx_block(@bit_count)

        rx_map = Sim.render(world, tx_block, opts)
        rx_block = Map.get(rx_map, rx.id, <<>>)
        samples = Packing.unpack_complex!(rx_block)
        rx_bits = Modem.qpsk_demodulate(samples)
        paths = Channel.paths_for_rx!(world, rx.id, opts)

        metrics =
          Map.merge(link, %{
            ber: Modem.ber(bits, rx_bits),
            path_count: length(paths),
            received_power: Metrics.received_power(samples),
            rx_id: to_string(rx.id)
          })

        {:ok, metrics, samples, opts}
    end
  end

  # Link-budget readout for the metrics map: the active mode, the
  # free-space path loss at the first transmitter-receiver separation, and
  # the antenna gains (read-only until the #70 sliders). The mode is a
  # string so the frame stays JSON-safe and matches the API values.
  defp link_metrics(world, opts) do
    %{
      link_budget_mode: opts |> Physics.link_budget_mode() |> to_string(),
      fspl_db: reference_fspl_db(world, opts),
      tx_gain_dbi: Physics.tx_gain_dbi(opts) * 1.0,
      rx_gain_dbi: Physics.rx_gain_dbi(opts) * 1.0
    }
  end

  defp reference_fspl_db(world, opts) do
    with [tx | _] <- nodes_of_type(world, :tx),
         [rx | _] <- nodes_of_type(world, :rx) do
      Physics.fspl_db(Geometry.distance(tx.pos, rx.pos), opts)
    else
      _ -> 0.0
    end
  end

  defp nodes_of_type(world, type) do
    world
    |> World.nodes_by_type(type)
    |> Enum.sort_by(&to_string(&1.id))
  end

  defp encode_node(%World.Node{id: id, type: type, pos: pos, vel: vel}) do
    %{id: to_string(id), type: to_string(type), pos: tuple_to_list(pos), vel: tuple_to_list(vel)}
  end

  defp encode_wall(%World.Wall{
         id: id,
         vertices: vertices,
         normal: normal,
         attenuation_db: att,
         material: material
       }) do
    %{
      id: to_string(id),
      vertices: Enum.map(vertices, &tuple_to_list/1),
      normal: tuple_to_list(normal),
      attenuation_db: att,
      material: to_string(material),
      loss_db: Material.reflection_loss_db(%{attenuation_db: att, material: material})
    }
  end

  defp encode_path(%{points: points, kind: kind, bounces: bounces, gain: gain, delay_s: delay_s}) do
    %{
      points: Enum.map(points, &tuple_to_list/1),
      kind: to_string(kind),
      bounces: bounces,
      gain: gain,
      delay_s: delay_s
    }
  end

  defp tuple_to_list(tuple) when is_tuple(tuple), do: Tuple.to_list(tuple)

  defp build_dsp(samples) do
    constellation =
      samples
      |> Enum.take(@constellation_points)
      |> Enum.map(fn {re, im} -> [re, im] end)

    waveform =
      samples
      |> Enum.take(@waveform_points)
      |> Enum.map(fn {re, _im} -> re end)

    spectrum = spectrum(waveform, @spectrum_points)

    %{constellation: constellation, spectrum: spectrum, waveform: waveform}
  end

  defp spectrum(waveform, points) do
    count = min(length(waveform), points)

    if count == 0 do
      []
    else
      values = Enum.take(waveform, count)

      for k <- 0..(count - 1) do
        {re, im} =
          Enum.reduce(Enum.with_index(values), {0.0, 0.0}, fn {x, n}, {acc_re, acc_im} ->
            angle = -2.0 * :math.pi() * k * n / count
            {acc_re + x * :math.cos(angle), acc_im + x * :math.sin(angle)}
          end)

        :math.sqrt(re * re + im * im) / count
      end
    end
  end

  @bit_pattern [0, 0, 0, 1, 1, 1, 1, 0]

  @doc """
  Builds the deterministic QPSK test block shared by the frame and CSV export:
  the fixed bit pattern cycled to `bit_count` bits, modulated and packed.
  Returns `{bits, packed_block}` so callers can compute BER against `bits`.
  """
  @spec default_tx_block(pos_integer()) :: {[0 | 1], binary()}
  def default_tx_block(bit_count) do
    bits = @bit_pattern |> Stream.cycle() |> Enum.take(bit_count)
    {bits, bits |> Modem.qpsk_modulate() |> Packing.pack_complex()}
  end

  defp empty_metrics do
    %{ber: 0.0, path_count: 0, received_power: 0.0, rx_id: nil}
  end

  defp empty_dsp do
    %{constellation: [], spectrum: [], waveform: []}
  end
end
