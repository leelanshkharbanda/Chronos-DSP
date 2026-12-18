defmodule Chronos.RunState do
  @moduledoc """
  Resolves effective experiment settings and records them in studio configs.

  New configs and reruns use version 1 settings: current illustrative studio
  defaults, an explicit tick and model, and no silently ignored fields. Older
  transports keep their documented profiles. Studio share URLs retain their
  short, tolerant legacy syntax and bounded world decoder. An edited world
  can carry fixed XY survey bounds in its payload. When absent, the studio
  derives bounds from the geometry as it did for older configurations.
  """

  alias Chronos.{Scenario, Scene, World}
  alias Chronos.Channel.Version
  alias Chronos.RunState.Options

  @settings_version 1
  @settings_version_text Integer.to_string(@settings_version)
  @defaults Options.defaults()
  @render_keys [:model_version | Keyword.keys(@defaults) -- [:scenario]]

  @max_world_payload_bytes 32 * 1024
  @max_world_encoded_bytes div(@max_world_payload_bytes + 2, 3) * 4
  @world_scene_name "world"
  @dummy_node_id "__runstate_dummy__"
  @dummy_node %{
    "id" => @dummy_node_id,
    "type" => "tx",
    "pos" => [0.0, 0.0, 0.0],
    "vel" => [0.0, 0.0, 0.0]
  }
  @max_coordinate 1.0e9
  @max_bounds_coordinate @max_coordinate + 1.0
  @min_bounds_span 1.0e-6

  defstruct @defaults ++ [world: nil, bounds: nil, model_version: Version.current()]

  @type t :: %__MODULE__{
          scenario: String.t(),
          tick: non_neg_integer(),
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
          delay_scale: float(),
          channel_model: :geometric | {:statistical, atom()},
          diffraction_model: :knife_edge | :utd,
          max_bounces: pos_integer(),
          model_version: String.t(),
          world: World.t() | nil,
          bounds: Scene.bounds() | nil
        }

  @doc "Returns the default run state."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Current version of the effective-settings input and recording."
  def settings_version, do: @settings_version

  @doc "Option keys supported by a settings or compatibility profile."
  def option_fields(profile), do: Options.allowed_fields(profile)

  @doc "Largest selected tick supported by the versioned rerun interfaces."
  def max_tick, do: Options.max_tick()

  @doc "Whether a selected tick can be represented by a versioned rerun."
  def replayable_tick?(tick), do: match?({:ok, _}, Options.validate_tick(tick))

  @doc "Resets the scenario's model and options that are not active in that model."
  def scenario_model_defaults(scenario) do
    {:ok, defaults} = resolve_settings(%{scenario: scenario})
    keys = [:channel_model, :delay_scale | Options.inactive_model_fields(defaults.channel_model)]
    Map.take(defaults, keys)
  end

  @doc "Resolves typed settings for a studio rerun or an explicit legacy profile."
  def resolve_settings(params, profile \\ :studio) when is_map(params) do
    with {:ok, normalized} <- normalize_keys(params),
         {:ok, settings} <- Options.resolve(normalized, profile) do
      version =
        if profile in [:legacy_json, :legacy_csv, :legacy_stream],
          do: Version.legacy(),
          else: Version.current()

      {:ok, struct!(__MODULE__, Map.put(settings, :model_version, version))}
    end
  end

  @doc "Returns identical options for session and headless frame rendering."
  def render_opts(state) when is_map(state) do
    for key <- @render_keys, do: {key, Map.fetch!(state, key)}
  end

  @doc "Adds the scenario, snapshot world and optional fixed bounds to the render options."
  def session_opts(%__MODULE__{} = state) do
    opts = [scenario: state.scenario, world: state.world] ++ render_opts(state)
    if state.bounds, do: Keyword.put(opts, :bounds, state.bounds), else: opts
  end

  @doc "Records every effective setting, with units for numeric fields."
  def effective_settings(%__MODULE__{} = state) do
    values =
      state
      |> Map.from_struct()
      |> Map.drop([:world, :bounds, :model_version])
      |> Map.update!(:channel_model, &Options.channel_model_string/1)

    %{
      settings_version: @settings_version,
      values: values,
      units: Options.units(),
      inactive_fields: Options.inactive_model_fields(state.channel_model)
    }
  end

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
    {:ok, scenario_defaults} = resolve_settings(%{"scenario" => state.scenario})
    defaults = scalar_map(scenario_defaults) |> Map.put("scenario", new().scenario)

    query =
      state
      |> scalar_pairs()
      |> Enum.reject(fn {key, value} -> Map.get(defaults, key) == value end)
      |> Map.new()
      |> mark_selected_tick(state)
      |> put_world(state)

    if map_size(query) == 0 and state.model_version == Version.current(),
      do: query,
      else: Map.put(query, "model_version", state.model_version)
  end

  @doc "Encodes a selected studio frame as a versioned query, including tick zero."
  @spec to_selected_query(t()) :: %{String.t() => String.t()}
  def to_selected_query(%__MODULE__{} = state) do
    state
    |> to_query()
    |> Map.put("tick", Integer.to_string(state.tick))
    |> Map.put("settings_version", @settings_version_text)
    |> Map.put("model_version", state.model_version)
  end

  defp mark_selected_tick(query, %__MODULE__{tick: 0, bounds: nil}), do: query

  defp mark_selected_tick(query, _state),
    do: Map.put(query, "settings_version", @settings_version_text)

  @doc """
  Decodes and validates a query map into a run state.

  Missing fields take the struct defaults. Present fields are parsed
  (query strings arrive as binaries; native numbers/atoms are also accepted)
  and validated in the domain. Returns
  `{:ok, %RunState{}}` or `{:error, reason}`; never raises on bad input.
  """
  @spec from_query(term()) :: {:ok, t()} | {:error, String.t()}
  def from_query(params) when is_map(params) do
    with {:ok, normalized} <- normalize_keys(params) do
      decode_config(normalized, :legacy_url)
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
      |> scalar_map()
      |> Map.put("settings_version", @settings_version_text)
      |> Map.put("model_version", state.model_version)
      |> put_world(state)
      |> Enum.sort_by(fn {key, _value} -> key end)
      |> Enum.map_join("\n", fn {key, value} -> "#{key}=#{value}" end)

    text <> "\n"
  end

  @doc """
  Decodes a plain-text config (`key=value` lines or a JSON object), rejecting
  unknown settings. Returns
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

  defp scalar_map(state), do: Map.new(scalar_pairs(state))

  defp scalar_pairs(%__MODULE__{} = state) do
    state
    |> Map.from_struct()
    |> Map.drop([:world, :bounds, :model_version])
    |> Map.update!(:channel_model, &Options.channel_model_string/1)
    |> Enum.map(fn {key, value} -> {Atom.to_string(key), string_value(value)} end)
  end

  defp string_value(value) when is_atom(value), do: Atom.to_string(value)
  defp string_value(value) when is_binary(value), do: value
  defp string_value(value) when is_number(value), do: number_value(value)
  defp string_value(_value), do: ""

  defp number_value(value) when is_integer(value), do: Integer.to_string(value)

  defp number_value(value) when is_float(value),
    do: expand_scientific(:erlang.float_to_binary(value, [:short]))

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

  defp put_world(map, %__MODULE__{world: %World{} = world, scenario: scenario, bounds: bounds}) do
    if is_nil(bounds) and world == Scenario.world(string_value(scenario)) do
      map
    else
      case encode_world(world, bounds) do
        {:ok, encoded} -> Map.put(map, "world", encoded)
        {:error, _reason} -> map
      end
    end
  end

  defp put_world(map, _state), do: map

  defp encode_world(%World{} = world, bounds) do
    scene =
      world
      |> World.to_scene(@world_scene_name)
      |> Map.put("time_s", time_value(world.time_s))

    scene = if bounds, do: Map.put(scene, "bounds", Scene.to_map(bounds)), else: scene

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

  defp decode_config(params, legacy_profile) do
    with {:ok, profile} <- config_profile(params, legacy_profile),
         {:ok, version} <- config_model_version(params),
         {:ok, state} <-
           params
           |> Map.drop(["world", "settings_version", "model_version"])
           |> Options.decode_numbers()
           |> resolve_settings(profile),
         {:ok, {world, bounds}} <- world_field(params) do
      {:ok, %{state | world: world, bounds: bounds, model_version: version}}
    end
  end

  defp config_model_version(params) do
    case Map.fetch(params, "model_version") do
      {:ok, version} ->
        if Version.supported?(version),
          do: {:ok, version},
          else: {:error, "model_version must be #{Version.legacy()} or #{Version.current()}"}

      :error ->
        # Only a settings-bearing record can be a pre-versioned experiment.
        fields = ["world", "settings_version" | Options.allowed_fields(:studio)]

        version =
          if Enum.any?(fields, &Map.has_key?(params, &1)),
            do: Version.legacy(),
            else: Version.current()

        {:ok, version}
    end
  end

  defp config_profile(params, legacy_profile) do
    case Map.fetch(params, "settings_version") do
      :error -> {:ok, legacy_profile}
      {:ok, version} when version in [@settings_version, @settings_version_text] -> {:ok, :studio}
      {:ok, _version} -> {:error, "settings_version must be #{@settings_version}"}
    end
  end

  defp world_field(params) do
    case Map.fetch(params, "world") do
      :error -> {:ok, {nil, nil}}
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
           {:ok, bounds} <- world_bounds(scene),
           {:ok, world} <- scene_to_world_checked(scene) do
        {:ok, {world, bounds}}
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

  defp world_bounds(scene) do
    case Map.fetch(scene, "bounds") do
      :error ->
        {:ok, nil}

      {:ok, %{"min" => [min_x, min_y], "max" => [max_x, max_y]} = bounds}
      when map_size(bounds) == 2 and
             is_number(min_x) and is_number(min_y) and is_number(max_x) and is_number(max_y) and
             abs(min_x) <= @max_bounds_coordinate and abs(min_y) <= @max_bounds_coordinate and
             abs(max_x) <= @max_bounds_coordinate and abs(max_y) <= @max_bounds_coordinate and
             max_x - min_x >= @min_bounds_span and max_y - min_y >= @min_bounds_span ->
        {:ok, %{min: {min_x * 1.0, min_y * 1.0}, max: {max_x * 1.0, max_y * 1.0}}}

      {:ok, _other} ->
        {:error,
         "world.bounds must contain ordered, finite XY min and max within the coordinate limit"}
    end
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
        |> decode_config(:studio)

      _other ->
        {:error, "invalid JSON run state config"}
    end
  end

  defp from_kv_text(text) do
    with {:ok, params} <- parse_kv_lines(text) do
      params
      |> normalize_raw_world()
      |> decode_config(:studio)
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
