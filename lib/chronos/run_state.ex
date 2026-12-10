defmodule Chronos.RunState do
  @moduledoc """
  Canonical codec for the complete simulation run state.

  A run state is the scenario, the noise seed, every render option the
  simulator surfaces expose (`tx_power`, `link_budget`, `tx_gain_dbi`,
  `rx_gain_dbi`, `sample_rate`, `noise_power`, `noise_figure_db`,
  `bandwidth_hz`, `cable_loss_db`, `modulation`) and, optionally, an edited
  world geometry.
  This module is the one place that turns that state into a URL and back, and
  into a portable plain-text config and back, so the LiveView URL, `push_patch`
  params and the F3 config import/export can never drift apart.

  ## URL form (`to_query/1` / `from_query/1`)

  `to_query/1` returns a deterministic string-keyed map suitable for Phoenix
  `push_patch` and `URI.encode_query/1`. Fields equal to their defaults are
  omitted so the default state has an empty (canonical, short) query. An
  edited `world` is included only when it differs from the scenario default
  world; it is serialized as compact JSON (the `Chronos.World.to_scene/2`
  shape, plus `time_s`) and encoded with base64url (no padding).

  `from_query/1` accepts that map (string values from a query string, or
  native numbers/atoms from a JSON-style map), validates every field through
  `ChronosWeb.ApiParams`, and returns `{:ok, %RunState{}}` or
  `{:error, reason}`. It never raises on malformed or crafted input. Unknown
  keys are ignored, so unrelated Phoenix params can ride along. A decoded
  world payload larger than 32 KiB is rejected.

  ## Plain-text form (`to_text/1` / `from_text/1`)

  `to_text/1` emits one `key=value` per line (keys sorted), always spelling
  out every scalar field so the text is a self-contained portable config,
  with the same base64url `world` value as the URL form when the world is
  edited. `from_text/1` shares the exact schema and validation of
  `from_query/1`: it accepts the `key=value` form (blank lines and `#`/`;`
  comments allowed, a raw compact-JSON `world` value allowed) and also a
  canonical JSON object (with the world either base64url or a nested scene
  object). Empty text decodes to the default state.
  """

  alias Chronos.{Scenario, World}
  alias ChronosWeb.ApiParams

  @max_world_payload_bytes 32 * 1024
  @max_world_encoded_bytes div(@max_world_payload_bytes + 2, 3) * 4
  @world_scene_name "world"
  @default_noise_power 0.01
  @noise_power_range {0.0, 1.0}
  @dummy_node_id "__runstate_dummy__"
  @dummy_node %{
    "id" => @dummy_node_id,
    "type" => "tx",
    "pos" => [0.0, 0.0, 0.0],
    "vel" => [0.0, 0.0, 0.0]
  }
  @max_coordinate 1.0e9

  defstruct scenario: "orbit",
            seed: 1,
            tx_power: 10,
            link_budget: :absolute,
            tx_gain_dbi: 0.0,
            rx_gain_dbi: 0.0,
            sample_rate: 48_000.0,
            carrier_freq_hz: 2_400_000_000,
            noise_power: 0.01,
            noise_figure_db: 40.0,
            bandwidth_hz: 100_000_000.0,
            cable_loss_db: 2.0,
            modulation: :qpsk,
            world: nil

  @type t :: %__MODULE__{
          scenario: String.t(),
          seed: non_neg_integer(),
          tx_power: integer(),
          link_budget: :normalized | :physical | :absolute,
          tx_gain_dbi: float(),
          rx_gain_dbi: float(),
          sample_rate: float(),
          carrier_freq_hz: pos_integer(),
          noise_power: float(),
          noise_figure_db: float(),
          bandwidth_hz: float(),
          cable_loss_db: float(),
          modulation: :auto | :bpsk | :qpsk | :qam16 | :qam64,
          world: World.t() | nil
        }

  @doc "Returns the default run state."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "The maximum accepted decoded world payload size in bytes (32 KiB)."
  @spec max_world_payload_bytes() :: pos_integer()
  def max_world_payload_bytes, do: @max_world_payload_bytes

  @doc """
  Encodes the state as a deterministic string-keyed query map.

  Default-valued scalar fields are omitted; an edited world (one that differs
  from the scenario default world) is included as base64url compact JSON.
  """
  @spec to_query(t()) :: %{String.t() => String.t()}
  def to_query(%__MODULE__{} = state) do
    defaults = Map.new(scalar_pairs(%__MODULE__{}))

    state
    |> scalar_pairs()
    |> Enum.reject(fn {key, value} -> Map.get(defaults, key) == value end)
    |> Map.new()
    |> put_world(state)
  end

  @doc """
  Decodes and validates a query map into a run state.

  Missing fields take the struct defaults. Present fields are parsed
  (query strings arrive as binaries; native numbers/atoms are also accepted)
  and validated through `ChronosWeb.ApiParams`. Returns
  `{:ok, %RunState{}}` or `{:error, reason}`; never raises on bad input.
  """
  @spec from_query(term()) :: {:ok, t()} | {:error, String.t()}
  def from_query(params) when is_map(params) do
    with {:ok, normalized} <- normalize_keys(params) do
      build(normalized)
    end
  rescue
    _error -> {:error, "invalid run state parameters"}
  end

  def from_query(_params), do: {:error, "invalid run state parameters"}

  @doc """
  Encodes the state as plain-text `key=value` config (one per line, keys
  sorted, every scalar field spelled out).
  """
  @spec to_text(t()) :: String.t()
  def to_text(%__MODULE__{} = state) do
    text =
      state
      |> scalar_pairs()
      |> Map.new()
      |> put_world(state)
      |> Enum.sort_by(fn {key, _value} -> key end)
      |> Enum.map_join("\n", fn {key, value} -> "#{key}=#{value}" end)

    text <> "\n"
  end

  @doc """
  Decodes a plain-text config (`key=value` lines or a JSON object) sharing
  the exact schema and validation of `from_query/1`. Returns
  `{:ok, %RunState{}}` or `{:error, reason}`; never raises on bad input.
  """
  @spec from_text(term()) :: {:ok, t()} | {:error, String.t()}
  def from_text(text) when is_binary(text) do
    if String.valid?(text) do
      trimmed = String.trim(text)

      cond do
        trimmed == "" -> {:ok, %__MODULE__{}}
        String.starts_with?(trimmed, "{") -> from_json_text(trimmed)
        true -> from_kv_text(trimmed)
      end
    else
      {:error, "config must be valid UTF-8 text"}
    end
  rescue
    _error -> {:error, "invalid run state config"}
  end

  def from_text(_text), do: {:error, "config must be a string"}

  # -- scalar encoding -------------------------------------------------------

  defp scalar_pairs(state) do
    [
      {"scenario", string_value(state.scenario)},
      {"seed", number_value(state.seed)},
      {"tx_power", number_value(state.tx_power)},
      {"link_budget", string_value(state.link_budget)},
      {"tx_gain_dbi", number_value(state.tx_gain_dbi)},
      {"rx_gain_dbi", number_value(state.rx_gain_dbi)},
      {"sample_rate", number_value(state.sample_rate)},
      {"carrier_freq_hz", number_value(state.carrier_freq_hz)},
      {"noise_power", number_value(state.noise_power)},
      {"noise_figure_db", number_value(state.noise_figure_db)},
      {"bandwidth_hz", number_value(state.bandwidth_hz)},
      {"cable_loss_db", number_value(state.cable_loss_db)},
      {"modulation", string_value(state.modulation)}
    ]
  end

  defp string_value(value) when is_atom(value), do: Atom.to_string(value)
  defp string_value(value) when is_binary(value), do: value
  defp string_value(value) when is_number(value), do: number_value(value)
  defp string_value(_value), do: ""

  defp number_value(value) when is_integer(value), do: Integer.to_string(value)

  defp number_value(value) when is_float(value),
    do: expand_scientific(:erlang.float_to_binary(value, [:short]))

  defp number_value(value) when is_atom(value), do: Atom.to_string(value)
  defp number_value(value) when is_binary(value), do: value
  defp number_value(_value), do: ""

  # `:short` renders large floats scientifically (`2.0e7`); expand the
  # exponent into fixed decimal so the plain-text/query form stays readable
  # and matches the `20000000.0` spelling. Expanding only moves the decimal
  # point, so the value round-trips exactly. Small exponents (point <= 0)
  # keep scientific form.
  defp expand_scientific(short) do
    case String.split(short, ["e", "E"]) do
      [mantissa, exp_str] ->
        exp = String.to_integer(exp_str)

        {sign, mantissa} =
          if String.starts_with?(mantissa, "-"),
            do: {"-", String.trim_leading(mantissa, "-")},
            else: {"", mantissa}

        {int_part, frac_part} =
          case String.split(mantissa, ".", parts: 2) do
            [whole] -> {whole, ""}
            [whole, frac] -> {whole, frac}
          end

        digits = int_part <> frac_part
        point = String.length(int_part) + exp

        cond do
          point >= String.length(digits) ->
            sign <> digits <> String.duplicate("0", point - String.length(digits)) <> ".0"

          point <= 0 ->
            short

          true ->
            {whole, frac} = String.split_at(digits, point)
            sign <> whole <> "." <> frac
        end

      _no_exp ->
        short
    end
  end

  # -- world encoding --------------------------------------------------------

  defp put_world(map, %__MODULE__{world: nil}), do: map

  defp put_world(map, %__MODULE__{world: %World{} = world, scenario: scenario}) do
    if world == Scenario.world(string_value(scenario)) do
      map
    else
      case encode_world(world) do
        {:ok, encoded} -> Map.put(map, "world", encoded)
        {:error, _reason} -> map
      end
    end
  end

  defp put_world(map, _state), do: map

  defp encode_world(%World{} = world) do
    scene =
      world
      |> World.to_scene(@world_scene_name)
      |> Map.put("time_s", time_value(world.time_s))

    case Jason.encode(scene) do
      {:ok, json} -> {:ok, Base.url_encode64(json, padding: false)}
      {:error, _reason} -> {:error, :invalid_world}
    end
  rescue
    _error -> {:error, :invalid_world}
  end

  defp time_value(value) when is_number(value), do: value * 1.0
  defp time_value(_value), do: 0.0

  # -- decoding --------------------------------------------------------------

  defp normalize_keys(params) do
    Enum.reduce_while(params, {:ok, %{}}, fn
      {key, value}, {:ok, acc} when is_binary(key) ->
        {:cont, {:ok, Map.put(acc, key, value)}}

      {key, value}, {:ok, acc} when is_atom(key) ->
        {:cont, {:ok, Map.put(acc, Atom.to_string(key), value)}}

      _entry, _acc ->
        {:halt, {:error, "invalid run state parameters"}}
    end)
  end

  defp build(params) do
    with {:ok, scenario} <- scenario_field(params),
         {:ok, seed} <- seed_field(params),
         {:ok, tx_power} <- tx_power_field(params),
         {:ok, link_budget} <- link_budget_field(params),
         {:ok, tx_gain_dbi} <- tx_gain_field(params),
         {:ok, rx_gain_dbi} <- rx_gain_field(params),
         {:ok, sample_rate} <- sample_rate_field(params),
         {:ok, carrier_freq_hz} <- carrier_freq_field(params),
         {:ok, noise_power} <- noise_power_field(params),
         {:ok, noise_figure_db} <- noise_figure_field(params),
         {:ok, bandwidth_hz} <- bandwidth_field(params),
         {:ok, cable_loss_db} <- cable_loss_field(params),
         {:ok, modulation} <- modulation_field(params),
         {:ok, world} <- world_field(params) do
      {:ok,
       %__MODULE__{
         scenario: scenario,
         seed: seed,
         tx_power: tx_power,
         link_budget: link_budget,
         tx_gain_dbi: tx_gain_dbi,
         rx_gain_dbi: rx_gain_dbi,
         sample_rate: sample_rate,
         carrier_freq_hz: carrier_freq_hz,
         noise_power: noise_power,
         noise_figure_db: noise_figure_db,
         bandwidth_hz: bandwidth_hz,
         cable_loss_db: cable_loss_db,
         modulation: modulation,
         world: world
       }}
    end
  end

  defp scenario_field(params) do
    case Map.fetch(params, "scenario") do
      :error ->
        {:ok, Scenario.default_id()}

      {:ok, value} ->
        ApiParams.validate_scenario(%{"scenario" => scenario_value(value)}, Scenario.default_id())
    end
  end

  defp scenario_value(value) when is_atom(value), do: Atom.to_string(value)
  defp scenario_value(value), do: value

  defp seed_field(params) do
    int_field(params, "seed", ApiParams.default_seed(), 0, ApiParams.max_seed(), fn value ->
      ApiParams.validate_seed(%{"seed" => value}, ApiParams.default_seed())
    end)
  end

  defp tx_power_field(params) do
    {minimum, maximum} = ApiParams.tx_power_range()

    int_field(
      params,
      "tx_power",
      ApiParams.default_tx_power(),
      minimum,
      maximum,
      &ApiParams.validate_tx_power/1
    )
  end

  defp link_budget_field(params) do
    case Map.fetch(params, "link_budget") do
      :error -> {:ok, ApiParams.default_link_budget()}
      {:ok, value} -> ApiParams.validate_link_budget(value)
    end
  end

  defp tx_gain_field(params) do
    float_field(
      params,
      "tx_gain_dbi",
      ApiParams.default_antenna_gain(),
      ApiParams.antenna_gain_range(),
      &ApiParams.validate_tx_gain/1
    )
  end

  defp rx_gain_field(params) do
    float_field(
      params,
      "rx_gain_dbi",
      ApiParams.default_antenna_gain(),
      ApiParams.antenna_gain_range(),
      &ApiParams.validate_rx_gain/1
    )
  end

  defp sample_rate_field(params) do
    float_field(
      params,
      "sample_rate",
      ApiParams.default_sample_rate(),
      ApiParams.sample_rate_range(),
      &ApiParams.validate_sample_rate/1
    )
  end

  defp carrier_freq_field(params) do
    case Map.fetch(params, "carrier_freq_hz") do
      :error ->
        {:ok, ApiParams.default_carrier_freq()}

      {:ok, value} when is_binary(value) ->
        with {:ok, hz} <-
               ApiParams.parse_query_integer(
                 params,
                 "carrier_freq_hz",
                 ApiParams.default_carrier_freq(),
                 915_000_000,
                 60_000_000_000
               ),
             {:ok, hz} <- ApiParams.validate_carrier_freq(hz) do
          {:ok, hz}
        end

      {:ok, value} ->
        ApiParams.validate_carrier_freq(value)
    end
  end

  defp noise_power_field(params) do
    float_field(params, "noise_power", @default_noise_power, @noise_power_range, fn value ->
      ApiParams.validate_noise_power(%{"noise_power" => value}, @default_noise_power)
    end)
  end

  defp noise_figure_field(params) do
    float_field(
      params,
      "noise_figure_db",
      ApiParams.default_noise_figure_db(),
      ApiParams.noise_figure_range(),
      &ApiParams.validate_noise_figure/1
    )
  end

  defp bandwidth_field(params) do
    float_field(
      params,
      "bandwidth_hz",
      ApiParams.default_bandwidth_hz(),
      ApiParams.bandwidth_range(),
      &ApiParams.validate_bandwidth/1
    )
  end

  defp cable_loss_field(params) do
    float_field(
      params,
      "cable_loss_db",
      ApiParams.default_cable_loss_db(),
      ApiParams.cable_loss_range(),
      &ApiParams.validate_cable_loss/1
    )
  end

  defp modulation_field(params) do
    case Map.fetch(params, "modulation") do
      :error -> {:ok, ApiParams.default_modulation()}
      {:ok, value} -> ApiParams.validate_modulation(value)
    end
  end

  defp int_field(params, key, default, minimum, maximum, validator) do
    case Map.fetch(params, key) do
      :error ->
        {:ok, default}

      {:ok, value} when is_binary(value) ->
        ApiParams.parse_query_integer(params, key, default, minimum, maximum)

      {:ok, value} ->
        validator.(value)
    end
  end

  defp float_field(params, key, default, {minimum, maximum}, validator) do
    case Map.fetch(params, key) do
      :error ->
        {:ok, default}

      {:ok, value} when is_binary(value) ->
        ApiParams.parse_query_float(params, key, default, minimum, maximum)

      {:ok, value} ->
        validator.(value)
    end
  end

  defp world_field(params) do
    case Map.fetch(params, "world") do
      :error -> {:ok, nil}
      {:ok, encoded} when is_binary(encoded) -> decode_world(encoded)
      {:ok, _other} -> {:error, "world must be a base64url-encoded JSON string"}
    end
  end

  defp decode_world(encoded) do
    if byte_size(encoded) > @max_world_encoded_bytes do
      {:error, too_large_message()}
    else
      with {:ok, json} <- decode_base64world(encoded),
           :ok <- check_world_size(json),
           {:ok, scene} <- decode_world_json(json),
           {:ok, world} <- scene_to_world_checked(scene) do
        {:ok, world}
      end
    end
  end

  defp too_large_message,
    do: "world payload exceeds #{@max_world_payload_bytes} bytes"

  defp check_world_size(json) do
    if byte_size(json) <= @max_world_payload_bytes,
      do: :ok,
      else: {:error, too_large_message()}
  end

  defp decode_base64world(encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, json} ->
        {:ok, json}

      :error ->
        case Base.url_decode64(encoded, padding: true) do
          {:ok, json} -> {:ok, json}
          :error -> {:error, "world must be a base64url-encoded JSON string"}
        end
    end
  rescue
    ArgumentError -> {:error, "world must be a base64url-encoded JSON string"}
  end

  defp decode_world_json(json) do
    case Jason.decode(json) do
      {:ok, scene} when is_map(scene) -> {:ok, scene}
      {:ok, _other} -> {:error, "world payload is invalid"}
      {:error, _reason} -> {:error, "world payload is not valid JSON"}
    end
  rescue
    _error -> {:error, "world payload is not valid JSON"}
  end

  defp scene_to_world_checked(scene) do
    if scene_numbers_valid?(scene) do
      build_world_checked(scene)
    else
      {:error, "world payload is invalid"}
    end
  end

  defp build_world_checked(scene) do
    time_s = time_s_value(scene)

    name =
      if Chronos.SceneStore.validate_name(Map.get(scene, "name")) == :ok,
        do: Map.get(scene, "name"),
        else: @world_scene_name

    scene = Map.put(scene, "name", name)
    {dummy?, scene} = maybe_insert_dummy_node(scene)

    with :ok <- validate_scene(scene),
         {:ok, world} <- decode_scene_world(scene) do
      world =
        if dummy?,
          do: %{world | nodes: Map.delete(world.nodes, @dummy_node_id)},
          else: world

      {:ok, %{world | time_s: time_s}}
    end
  end

  defp validate_scene(scene) do
    case Chronos.SceneStore.validate(scene) do
      :ok -> :ok
      {:error, _reason} -> {:error, "world payload is invalid"}
    end
  rescue
    _error -> {:error, "world payload is invalid"}
  end

  defp decode_scene_world(scene) do
    case Chronos.SceneStore.scene_to_world(scene) do
      {:ok, world} -> {:ok, world}
      {:error, _reason} -> {:error, "world payload is invalid"}
    end
  rescue
    _error -> {:error, "world payload is invalid"}
  end

  defp maybe_insert_dummy_node(scene) do
    if Map.get(scene, "nodes") == [] do
      {true, Map.put(scene, "nodes", [@dummy_node])}
    else
      {false, scene}
    end
  end

  defp time_s_value(scene) do
    case Map.fetch(scene, "time_s") do
      {:ok, value} when is_number(value) -> value * 1.0
      _other -> 0.0
    end
  end

  defp scene_numbers_valid?(scene) do
    time_valid? =
      case Map.fetch(scene, "time_s") do
        :error -> true
        {:ok, value} -> is_number(value) and value >= 0 and abs(value) <= @max_coordinate
      end

    nodes_valid? =
      is_list(Map.get(scene, "nodes")) and
        Enum.all?(Map.get(scene, "nodes"), fn
          %{"pos" => pos, "vel" => vel} -> bounded_vec?(pos) and bounded_vec?(vel)
          _other -> false
        end)

    walls_valid? =
      is_list(Map.get(scene, "walls")) and
        Enum.all?(Map.get(scene, "walls"), fn
          %{"vertices" => vertices, "normal" => normal} = wall ->
            is_list(vertices) and Enum.all?(vertices, &bounded_vec?/1) and
              bounded_vec?(normal) and attenuation_valid?(Map.get(wall, "attenuation_db"))

          _other ->
            false
        end)

    time_valid? and nodes_valid? and walls_valid?
  end

  defp attenuation_valid?(nil), do: true
  defp attenuation_valid?(value) when is_number(value), do: value >= 0
  defp attenuation_valid?(_value), do: false

  defp bounded_vec?([x, y, z]),
    do: bounded_coordinate?(x) and bounded_coordinate?(y) and bounded_coordinate?(z)

  defp bounded_vec?(_other), do: false

  defp bounded_coordinate?(value) when is_number(value), do: abs(value) <= @max_coordinate
  defp bounded_coordinate?(_value), do: false

  # -- plain-text decoding ---------------------------------------------------

  defp from_json_text(text) do
    case Jason.decode(text) do
      {:ok, params} when is_map(params) ->
        params
        |> normalize_raw_world()
        |> from_query()

      _other ->
        {:error, "invalid JSON run state config"}
    end
  end

  defp from_kv_text(text) do
    with {:ok, params} <- parse_kv_lines(text) do
      params
      |> normalize_raw_world()
      |> from_query()
    end
  end

  defp parse_kv_lines(text) do
    text
    |> String.split(["\r\n", "\n", "\r"])
    |> Enum.reduce_while({:ok, %{}}, fn line, {:ok, acc} ->
      trimmed = String.trim(line)

      cond do
        trimmed == "" ->
          {:cont, {:ok, acc}}

        String.starts_with?(trimmed, ["#", ";"]) ->
          {:cont, {:ok, acc}}

        true ->
          case String.split(trimmed, "=", parts: 2) do
            [key, value] ->
              key = String.trim(key)

              if key == "" do
                {:halt, {:error, "invalid config line: #{trimmed}"}}
              else
                {:cont, {:ok, Map.put(acc, key, unquote_value(String.trim(value)))}}
              end

            _other ->
              {:halt, {:error, "invalid config line: #{trimmed}"}}
          end
      end
    end)
  end

  defp unquote_value(value) when byte_size(value) >= 2 do
    first = binary_part(value, 0, 1)
    last = binary_part(value, byte_size(value) - 1, 1)

    if (first == "\"" and last == "\"") or (first == "'" and last == "'") do
      binary_part(value, 1, byte_size(value) - 2)
    else
      value
    end
  end

  defp unquote_value(value), do: value

  # Accepts a nested scene object or a raw compact-JSON string as the world
  # value in text configs, normalizing both to the base64url form from_query
  # expects (the 32 KiB bound is then enforced there).
  defp normalize_raw_world(params) do
    case Map.fetch(params, "world") do
      {:ok, %{} = scene} ->
        case Jason.encode(scene) do
          {:ok, json} -> Map.put(params, "world", Base.url_encode64(json, padding: false))
          {:error, _reason} -> params
        end

      {:ok, value} when is_binary(value) ->
        trimmed = String.trim(value)

        if String.starts_with?(trimmed, "{") do
          Map.put(params, "world", Base.url_encode64(trimmed, padding: false))
        else
          Map.put(params, "world", trimmed)
        end

      _other ->
        params
    end
  end
end
