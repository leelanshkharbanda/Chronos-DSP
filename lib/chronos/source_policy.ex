defmodule Chronos.SourcePolicy do
  @moduledoc """
  The explicit waveform and serving-source policy for a cochannel experiment.
  Stable keys identify physical streams; node IDs bind them to scene geometry.
  """

  alias Chronos.{Modem, World}
  alias Chronos.Channel.Physics

  @legacy_version 1
  @shared_timing_version 2
  @max_nodes 64
  @max_seed 4_294_967_295
  @two_pi 2.0 * :math.pi()
  @enforce_keys [
    :version,
    :mode,
    :serving_source_key,
    :shared_waveform_seed,
    :sources,
    :receivers
  ]
  defstruct @enforce_keys

  defmodule Error do
    defexception [:field, :message]
  end

  @doc "Checks a JSON-safe policy against the selected world and resolves its scene bindings."
  def parse(input, %World{} = world) do
    keys!(
      input,
      ~w(version mode serving_source_key shared_waveform_seed sources receivers),
      "source_policy"
    )

    version = input["version"]

    check!(
      version === @legacy_version or version === @shared_timing_version,
      "version",
      "Use source policy version 1, or version 2 for synchronized timing."
    )

    mode =
      case input["mode"] do
        "synchronized_shared" -> :synchronized_shared
        "independent" -> :independent
        _ -> fail!("mode", "Use synchronized_shared or independent.")
      end

    check!(
      version == @legacy_version or mode == :synchronized_shared,
      "version",
      "Source policy version 2 requires synchronized_shared."
    )

    shared_seed =
      case mode do
        :synchronized_shared -> seed!(input["shared_waveform_seed"], "shared_waveform_seed")
        :independent -> absent!(input["shared_waveform_seed"], "shared_waveform_seed")
      end

    sources =
      input["sources"]
      |> entries!("sources", &source!(&1, &2, mode))
      |> bind!(world, :tx, "sources")
      |> Enum.sort_by(& &1.key)

    if mode == :synchronized_shared do
      check!(
        Enum.uniq_by(sources, & &1.modulation) |> length() == 1,
        "sources",
        "Synchronized transmitters must use the same modulation."
      )
    end

    serving_source_key = key!(input["serving_source_key"], "serving_source_key")

    check!(
      Enum.any?(sources, &(&1.key == serving_source_key)),
      "serving_source_key",
      "Select an explicitly bound source; the serving source never changes automatically."
    )

    receivers =
      input["receivers"]
      |> entries!("receivers", &receiver!/2)
      |> bind!(world, :rx, "receivers")
      |> Enum.sort_by(& &1.key)

    {:ok,
     %__MODULE__{
       version: version,
       mode: mode,
       serving_source_key: serving_source_key,
       shared_waveform_seed: shared_seed,
       sources: sources,
       receivers: receivers
     }}
  rescue
    error in Error -> {:error, error}
  end

  @doc "Selects the policy version for newly authored source and receiver choices."
  def version_for(:synchronized_shared, :timing_aligned), do: @shared_timing_version
  def version_for(_mode, _receiver), do: @legacy_version

  def shared_timing?(%__MODULE__{version: version}), do: version == @shared_timing_version
  def shared_timing?(%{"version" => @shared_timing_version}), do: true
  def shared_timing?(_), do: false

  def model(policy) do
    if shared_timing?(policy), do: "cochannel_v2_shared_training", else: "cochannel_v1"
  end

  @doc "Rejects unsupported source and receiver combinations without migrating v1."
  def validate_receiver(%__MODULE__{mode: mode, version: version}, receiver) do
    case {version, mode, receiver} do
      {@legacy_version, :synchronized_shared, :timing_aligned} ->
        invalid_receiver(
          "Timing alignment with source policy v1 requires independent sources. Use source policy v2 for synchronized timing."
        )

      {@shared_timing_version, :synchronized_shared, :block} ->
        invalid_receiver("Source policy v2 requires the timing-aligned receiver.")

      {_, _, :block} ->
        :ok

      {_, _, :timing_aligned} ->
        :ok

      _ ->
        invalid_receiver("Choose a supported receiver.")
    end
  end

  defp invalid_receiver(message), do: {:error, %Error{field: "receiver_mode", message: message}}

  @doc "Encodes the normalized policy, ordered by physical key, without runtime data."
  def encode(%__MODULE__{} = policy) do
    %{
      "version" => policy.version,
      "mode" => to_string(policy.mode),
      "serving_source_key" => policy.serving_source_key,
      "shared_waveform_seed" => policy.shared_waveform_seed,
      "sources" =>
        Enum.map(policy.sources, fn source ->
          %{
            "key" => source.key,
            "node_id" => to_string(source.node_id),
            "waveform_seed" => source.seed,
            "tx_power_dbm" => source.power,
            "tx_gain_dbi" => source.gain,
            "phase_rad" => source.phase,
            "modulation" => to_string(source.modulation)
          }
        end),
      "receivers" =>
        Enum.map(policy.receivers, &%{"key" => &1.key, "node_id" => to_string(&1.node_id)})
    }
  end

  defp source!(input, field, mode) do
    keys!(
      input,
      ~w(key node_id waveform_seed tx_power_dbm tx_gain_dbi phase_rad modulation),
      field
    )

    seed =
      case mode do
        :synchronized_shared -> absent!(input["waveform_seed"], field <> ".waveform_seed")
        :independent -> seed!(input["waveform_seed"], field <> ".waveform_seed")
      end

    check!(
      is_integer(input["tx_power_dbm"]) and input["tx_power_dbm"] in 0..30,
      field <> ".tx_power_dbm",
      "Use an integer from 0 to 30 dBm."
    )

    {min_gain, max_gain} = Physics.antenna_gain_range()
    gain = number!(input["tx_gain_dbi"], field <> ".tx_gain_dbi", min_gain, max_gain)
    phase = number!(input["phase_rad"], field <> ".phase_rad", -@two_pi, @two_pi)

    modulation =
      Enum.find(Modem.schemes(), &(to_string(&1) == input["modulation"])) ||
        fail!(field <> ".modulation", "Use bpsk, qpsk, qam16 or qam64.")

    input
    |> receiver!(field, false)
    |> Map.merge(%{
      seed: seed,
      power: input["tx_power_dbm"],
      gain: gain,
      phase: phase,
      modulation: modulation
    })
  end

  defp receiver!(input, field, strict? \\ true) do
    if strict?, do: keys!(input, ~w(key node_id), field)
    id = input["node_id"]

    check!(
      is_binary(id) and byte_size(id) in 1..128 and String.valid?(id),
      field <> ".node_id",
      "Bind to a scene node ID of 1 to 128 bytes."
    )

    %{key: key!(input["key"], field <> ".key"), node_id: id}
  end

  defp entries!(input, field, parse) do
    check!(
      is_list(input) and length(input) in 1..@max_nodes,
      field,
      "Include 1 to #{@max_nodes} entries."
    )

    entries = Enum.map(Enum.with_index(input), fn {item, i} -> parse.(item, "#{field}[#{i}]") end)
    unique!(Enum.map(entries, & &1.key), field, "Physical keys must be unique.")
    unique!(Enum.map(entries, & &1.node_id), field, "Scene node bindings must be unique.")
    entries
  end

  defp bind!(entries, world, node_type, field) do
    node_ids = world |> World.nodes_by_type(node_type) |> Enum.map(& &1.id)
    strings = Enum.map(node_ids, &to_string/1)
    unique!(strings, field, "Scene IDs must be unambiguous.")
    by_name = Map.new(Enum.zip(strings, node_ids))

    check!(
      MapSet.new(strings) == MapSet.new(entries, & &1.node_id),
      field,
      "Bind every scene #{node_type} node once; do not retain a binding to a removed node."
    )

    Enum.map(entries, &%{&1 | node_id: Map.fetch!(by_name, &1.node_id)})
  end

  defp key!(value, field) do
    check!(
      is_binary(value) and byte_size(value) in 1..64 and
        Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/, value),
      field,
      "Use a stable key of 1 to 64 letters, digits, underscores or dashes, starting with a letter or digit."
    )

    value
  end

  defp keys!(input, keys, field) do
    check!(
      is_map(input) and Enum.sort(Map.keys(input)) == Enum.sort(keys),
      field,
      "Expected exactly these fields: #{Enum.join(keys, ", ")}."
    )
  end

  defp seed!(value, field) do
    check!(
      is_integer(value) and value in 0..@max_seed,
      field,
      "Use an integer seed from 0 to #{@max_seed}."
    )

    value
  end

  defp absent!(value, field), do: check!(is_nil(value), field, "Use null for this mode.")

  defp number!(value, field, low, high) do
    check!(
      Physics.finite?(value) and value >= low and value <= high,
      field,
      "Use a finite number from #{low} to #{high}."
    )

    value * 1.0
  end

  defp unique!(values, field, message),
    do: check!(length(Enum.uniq(values)) == length(values), field, message)

  defp check!(true, _field, _message), do: nil
  defp check!(false, field, message), do: fail!(field, message)
  defp fail!(field, message), do: raise(Error, field: field, message: message)
end
