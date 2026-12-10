defmodule ChronosWeb.ApiParams do
  @moduledoc """
  Shared request rules for the anonymous JSON API (`/api/*`).

  Write requests (POST/PUT/PATCH/DELETE) take their parameters from the JSON
  body only: query strings are rejected so Phoenix internals such as `_format`
  and `_method` can never ride in on the query string, and a query value can
  never satisfy a required body field. Reserved `_`-prefixed fields are
  rejected in both body and query on every API request. These rules run at the
  endpoint, before `Plug.MethodOverride` and the router's format negotiation,
  so every current and future `/api/*` route inherits them.
  """

  @doc false
  @spec api_request?(Plug.Conn.t()) :: boolean()
  def api_request?(%Plug.Conn{path_info: path_info}) do
    case decode_path_info(path_info) do
      ["api" | _] -> true
      _ -> false
    end
  end

  # URI-decodes each path segment; the rate-limit classifier shares it.
  @spec decode_path_info([String.t()]) :: [String.t()]
  def decode_path_info(path_info) do
    Enum.map(path_info, &URI.decode/1)
  rescue
    ArgumentError -> path_info
  end

  @max_seed 4_294_967_295

  # The one seed default for every web surface (dashboard, WebSocket, JSON
  # API). It matches the engine's documented default: `Chronos.Sim.render/3`,
  # `Chronos.SimFrame`, and `Chronos.Channel.StatisticalTDL` all use seed `1`.
  @default_seed 1

  @doc """
  The default seed, `#{@default_seed}`, for the dashboard, the WebSocket
  subscribe and the JSON API.

  Matches the engine's documented default (`Chronos.Sim.render/3`,
  `Chronos.SimFrame`, `Chronos.Channel.StatisticalTDL`), so the CLI/JSON
  contract and the browser show the same noisy channel realization. Defined
  once here; the three surfaces reference it so they cannot drift apart.
  """
  @spec default_seed() :: non_neg_integer()
  def default_seed, do: @default_seed

  @doc """
  Validates a `scenario` parameter against `Chronos.Scenario.ids/0`,
  defaulting to `default`. Returns `{:ok, id}` or `{:error, message}`.

  Shared by the JSON API, the WebSocket API and the export endpoints so the
  whitelist and message cannot drift apart.
  """
  @spec validate_scenario(map(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_scenario(params, default) do
    ids = Chronos.Scenario.ids()
    scenario = Map.get(params, "scenario", default)

    if scenario in ids,
      do: {:ok, scenario},
      else: {:error, "scenario must be one of: #{Enum.join(ids, ", ")}"}
  end

  @doc """
  Validates a `seed` parameter (callers pass `default_seed/0`) as an unsigned
  32-bit integer.
  Returns `{:ok, seed}` or `{:error, message}`.
  """
  @spec validate_seed(map(), non_neg_integer()) :: {:ok, non_neg_integer()} | {:error, String.t()}
  def validate_seed(params, default) do
    case Map.get(params, "seed", default) do
      seed when is_integer(seed) and seed >= 0 and seed <= @max_seed ->
        {:ok, seed}

      seed when is_integer(seed) and seed > @max_seed ->
        {:error, "seed must be between 0 and #{@max_seed}"}

      _other ->
        {:error, "seed must be a non-negative integer"}
    end
  end

  @doc """
  Validates a `noise_power` parameter (default `0.01`) in `0.0..1.0`.
  Returns `{:ok, value}` or `{:error, message}`.
  """
  @spec validate_noise_power(map(), number()) :: {:ok, number()} | {:error, String.t()}
  def validate_noise_power(params, default) do
    case Map.get(params, "noise_power", default) do
      value when is_number(value) and value >= 0.0 and value <= 1.0 -> {:ok, value}
      _other -> {:error, "noise_power must be a number between 0.0 and 1.0"}
    end
  end

  @default_tx_power 10
  @min_tx_power 0
  @max_tx_power 30

  @doc """
  The unsigned 32-bit ceiling for API noise seeds. `Chronos.SimFrame` mixes the
  tick into the seed before passing it to the native renderer's unsigned 64-bit
  seed, so capping the seed at `u32` keeps `seed + tick` in range. Shared by the
  simulation and export controllers.
  """
  @spec max_seed() :: pos_integer()
  def max_seed, do: @max_seed

  @doc """
  The default transmit power in dBm for API channel opts. Matches
  `Chronos.Channel.Physics.tx_power_dbm/1`; the model's unit-gain-at-one-metre
  normalization is calibrated to it, so the default leaves renders unchanged.
  Shared by the simulation and export controllers.
  """
  @spec default_tx_power() :: integer()
  def default_tx_power, do: @default_tx_power

  @doc """
  The transmit-power bounds in dBm (`0..30`) for API channel opts, matching the
  interactive-editing design lock. Shared by the simulation and export
  controllers.
  """
  @spec tx_power_range() :: {integer(), integer()}
  def tx_power_range, do: {@min_tx_power, @max_tx_power}

  @doc """
  Validates a `tx_power` value from a JSON body: an integer in `0..30` dBm.
  Floats, negatives, out-of-range integers, and non-numbers are rejected, the
  JSON-body counterpart to `parse_query_integer/5` on the export endpoints.
  Returns `{:ok, value}` or `{:error, message}`.
  """
  @spec validate_tx_power(term()) :: {:ok, integer()} | {:error, String.t()}
  def validate_tx_power(value) do
    {minimum, maximum} = tx_power_range()

    if is_integer(value) and value >= minimum and value <= maximum do
      {:ok, value}
    else
      {:error, "tx_power must be an integer between #{minimum} and #{maximum}"}
    end
  end

  @doc """
  The multi-band carrier-frequency presets in Hz, matching
  `Chronos.Channel.Physics.carrier_freq_presets/0`.
  """
  @spec carrier_freq_presets() :: [pos_integer()]
  def carrier_freq_presets, do: Chronos.Channel.Physics.carrier_freq_presets()

  @doc "The default carrier frequency, 2.4 GHz."
  @spec default_carrier_freq() :: pos_integer()
  def default_carrier_freq, do: 2_400_000_000

  @doc """
  Validates a `carrier_freq_hz` value: must be one of the presets.
  Returns `{:ok, hz}` or `{:error, message}`.
  """
  @spec validate_carrier_freq(term()) :: {:ok, pos_integer()} | {:error, String.t()}
  def validate_carrier_freq(value) do
    if Chronos.Channel.Physics.valid_carrier_freq_hz?(value) do
      {:ok, value}
    else
      {:error, "must be one of 915 MHz, 2.4 GHz, 5.8 GHz, 28 GHz, or 60 GHz"}
    end
  end

  @doc """
  The supported sample-rate range in Hz, `{1_000.0, 100_000_000.0}`,
  matching `Chronos.SampleRate.range/0`. Shared by the simulation controller,
  CSV export endpoints and the LiveView sample-rate control.
  """
  @spec sample_rate_range() :: {float(), float()}
  def sample_rate_range, do: Chronos.SampleRate.range()

  @doc """
  The default sample rate, 48 kHz, matching `Chronos.SampleRate.default/0`.
  """
  @spec default_sample_rate() :: float()
  def default_sample_rate, do: Chronos.SampleRate.default()

  @doc """
  The dashboard sample-rate presets (48 kHz, 10 MHz, 100 MHz), matching
  `Chronos.SampleRate.presets/0`.
  """
  @spec sample_rate_presets() :: [float()]
  def sample_rate_presets, do: Chronos.SampleRate.presets()

  @doc """
  Validates a `sample_rate` value from a JSON body or a LiveView form: a finite
  number in `sample_rate_range/0`. Anything else is rejected uniformly (never
  defaulted). Returns `{:ok, float}` or `{:error, message}`.
  """
  @spec validate_sample_rate(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_sample_rate(value) do
    if Chronos.SampleRate.valid?(value) do
      {:ok, value * 1.0}
    else
      {:error, sample_rate_message()}
    end
  end

  defp sample_rate_message do
    {minimum, maximum} = sample_rate_range()

    "sample_rate must be a number between #{format_bound(minimum)} and #{format_bound(maximum)}"
  end

  @link_budget_modes Chronos.Channel.Physics.link_budget_modes()

  @doc """
  The supported link-budget modes, `[:normalized, :physical, :absolute]`,
  matching `Chronos.Channel.Physics.link_budget_modes/0`. Shared by the
  simulation controller and the LiveView control bar.
  """
  @spec link_budget_modes() :: [atom()]
  def link_budget_modes, do: @link_budget_modes

  @doc """
  The default link-budget mode for the web surfaces, `:absolute`.

  The physics library keeps `:normalized` as its own default for direct
  callers; the simulator surfaces default to `:absolute` so the rendered
  samples and the dBm/SNR/BER readout are one physical chain on first paint.
  `:normalized` stays available when explicitly requested.
  """
  @spec default_link_budget() :: :absolute
  def default_link_budget, do: :absolute

  @doc "The absolute-mode receiver noise figure (dB) the surfaces render with by default (`40.0`)."
  @spec default_noise_figure_db() :: float()
  def default_noise_figure_db,
    do: Chronos.Scenario.absolute_noise_opts() |> Keyword.fetch!(:noise_figure_db)

  @doc "The absolute-mode noise bandwidth (Hz) the surfaces render with by default (`100 MHz`)."
  @spec default_bandwidth_hz() :: float()
  def default_bandwidth_hz,
    do: Chronos.Scenario.absolute_noise_opts() |> Keyword.fetch!(:bandwidth_hz)

  @doc "The default cable loss in dB (`2.0`), matching `Chronos.Channel.Physics.default_cable_loss_db/0`."
  @spec default_cable_loss_db() :: float()
  def default_cable_loss_db, do: Chronos.Channel.Physics.default_cable_loss_db()

  @doc """
  Validates a `link_budget` value from a JSON body or a LiveView form:
  `normalized`, `physical`, or `absolute`, as a string or an atom. Anything
  else is rejected uniformly (never defaulted). Returns `{:ok, atom}` or
  `{:error, message}`.
  """
  @spec validate_link_budget(term()) :: {:ok, atom()} | {:error, String.t()}
  def validate_link_budget(value) when value in @link_budget_modes, do: {:ok, value}

  def validate_link_budget(value) when is_binary(value) do
    case Enum.find(@link_budget_modes, &(Atom.to_string(&1) == value)) do
      nil -> {:error, link_budget_message()}
      mode -> {:ok, mode}
    end
  end

  def validate_link_budget(_value), do: {:error, link_budget_message()}

  defp link_budget_message do
    "link_budget must be one of: #{Enum.map_join(@link_budget_modes, ", ", &Atom.to_string/1)}"
  end

  @modulation_schemes [:auto, :bpsk, :qpsk, :qam16, :qam64]
  @default_modulation :qpsk

  @doc """
  The supported modulation schemes, `[:auto, :bpsk, :qpsk, :qam16, :qam64]`,
  matching `Chronos.Modem.schemes/0` plus `:auto` for Adaptive Modulation &
  Coding selection. Shared by the simulation controller and the LiveView
  control bar.
  """
  @spec modulation_schemes() :: [atom()]
  def modulation_schemes, do: @modulation_schemes

  @doc """
  The default modulation scheme for the web surfaces, `:qpsk` — the scheme
  the simulator has always rendered, so default runs are unchanged.
  """
  @spec default_modulation() :: :qpsk
  def default_modulation, do: @default_modulation

  @doc """
  Validates a `modulation` value from a JSON body or a LiveView form:
  `auto`, `bpsk`, `qpsk`, `qam16`, or `qam64`, as a string or an atom. Anything
  else is rejected uniformly (never defaulted). Returns `{:ok, atom}` or
  `{:error, message}`.
  """
  @spec validate_modulation(term()) :: {:ok, atom()} | {:error, String.t()}
  def validate_modulation(value) when value in @modulation_schemes, do: {:ok, value}

  def validate_modulation(value) when is_binary(value) do
    case Enum.find(@modulation_schemes, &(Atom.to_string(&1) == value)) do
      nil -> {:error, modulation_message()}
      scheme -> {:ok, scheme}
    end
  end

  def validate_modulation(_value), do: {:error, modulation_message()}

  defp modulation_message do
    "modulation must be one of: #{Enum.map_join(@modulation_schemes, ", ", &Atom.to_string/1)}"
  end

  @doc """
  The antenna-gain range in dBi, `{-10.0, 30.0}`, matching
  `Chronos.Channel.Physics.antenna_gain_range/0`. Shared by the simulation
  controller, the LiveView sliders (step `0.5`), and `Chronos.SimServer`.
  """
  @spec antenna_gain_range() :: {float(), float()}
  def antenna_gain_range, do: Chronos.Channel.Physics.antenna_gain_range()

  @doc """
  The default antenna gain in dBi, `0.0`, matching
  `Chronos.Channel.Physics.default_antenna_gain_dbi/0`.
  """
  @spec default_antenna_gain() :: float()
  def default_antenna_gain, do: Chronos.Channel.Physics.default_antenna_gain_dbi()

  @doc """
  Validates a `tx_gain_dbi` value: a finite number in `antenna_gain_range/0`.
  Returns `{:ok, float}` or `{:error, message}`.
  """
  @spec validate_tx_gain(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_tx_gain(value),
    do: validate_number_in_range(value, antenna_gain_range(), "tx_gain_dbi", "dBi")

  @doc """
  Validates an `rx_gain_dbi` value: a finite number in `antenna_gain_range/0`.
  Returns `{:ok, float}` or `{:error, message}`.
  """
  @spec validate_rx_gain(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_rx_gain(value),
    do: validate_number_in_range(value, antenna_gain_range(), "rx_gain_dbi", "dBi")

  @noise_figure_range Chronos.Channel.Physics.noise_figure_range()
  @bandwidth_range Chronos.Channel.Physics.bandwidth_range()
  @cable_loss_range Chronos.Channel.Physics.cable_loss_range()

  @spec noise_figure_range() :: {float(), float()}
  def noise_figure_range, do: @noise_figure_range

  @spec bandwidth_range() :: {float(), float()}
  def bandwidth_range, do: @bandwidth_range

  @spec cable_loss_range() :: {float(), float()}
  def cable_loss_range, do: @cable_loss_range

  @doc """
  Validates a `noise_figure_db` value: a finite number in `0..100` dB.
  Returns `{:ok, float}` or `{:error, message}`.
  """
  @spec validate_noise_figure(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_noise_figure(value) do
    validate_number_in_range(value, @noise_figure_range, "noise_figure_db", "dB")
  end

  @doc """
  Validates a `bandwidth_hz` value: a finite number in `1.0..1.0e12` Hz.
  Returns `{:ok, float}` or `{:error, message}`.
  """
  @spec validate_bandwidth(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_bandwidth(value) do
    validate_number_in_range(value, @bandwidth_range, "bandwidth_hz", "Hz")
  end

  @doc """
  Validates a `cable_loss_db` value: a finite number in `0..1000` dB.
  Returns `{:ok, float}` or `{:error, message}`.
  """
  @spec validate_cable_loss(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_cable_loss(value) do
    validate_number_in_range(value, @cable_loss_range, "cable_loss_db", "dB")
  end

  # Diffraction, bounce-order and channel-model rules for the WebSocket
  # subscribe surface. POST /api/simulate does not expose these (the scenario
  # implies the channel model and the channel defaults cover the rest), so
  # they live here as the one validation source the socket reuses.

  @diffraction_models [:knife_edge, :utd]

  @doc """
  The supported diffraction models, `[:knife_edge, :utd]`, matching
  `Chronos.Channel.Physics.diffraction_model/1`'s accepted set.
  """
  @spec diffraction_models() :: [atom()]
  def diffraction_models, do: @diffraction_models

  @doc "The default diffraction model, `:knife_edge`, matching `Chronos.Channel.Physics`."
  @spec default_diffraction_model() :: :knife_edge
  def default_diffraction_model, do: :knife_edge

  @doc """
  Validates a `diffraction_model` value from a JSON body: `knife_edge` or
  `utd`, as a string or an atom. Anything else is rejected uniformly.
  Returns `{:ok, atom}` or `{:error, message}`.
  """
  @spec validate_diffraction_model(term()) :: {:ok, atom()} | {:error, String.t()}
  def validate_diffraction_model(value) when value in @diffraction_models, do: {:ok, value}

  def validate_diffraction_model(value) when is_binary(value) do
    case Enum.find(@diffraction_models, &(Atom.to_string(&1) == value)) do
      nil -> {:error, diffraction_model_message()}
      model -> {:ok, model}
    end
  end

  def validate_diffraction_model(_value), do: {:error, diffraction_model_message()}

  defp diffraction_model_message do
    "diffraction_model must be one of: #{Enum.map_join(@diffraction_models, ", ", &Atom.to_string/1)}"
  end

  @doc """
  The default reflection-order cap, `2`, matching `Chronos.Channel`'s
  `:max_bounces` default.
  """
  @spec default_max_bounces() :: pos_integer()
  def default_max_bounces, do: 2

  @doc """
  Validates a `max_bounces` value from a JSON body: an integer in `1..4`.
  Zero, negatives, values above 4, floats and non-numbers are rejected (the
  channel raises on the same values). Returns `{:ok, integer}` or
  `{:error, message}`.
  """
  @spec validate_max_bounces(term()) :: {:ok, pos_integer()} | {:error, String.t()}
  def validate_max_bounces(value) when is_integer(value) and value >= 1 and value <= 4,
    do: {:ok, value}

  def validate_max_bounces(_value),
    do: {:error, "max_bounces must be an integer between 1 and 4"}

  @doc """
  The statistical TDL profiles a `channel_model` value may select, matching
  `Chronos.Channel.StatisticalTDL.profiles/0`.
  """
  @spec channel_model_profiles() :: [atom()]
  def channel_model_profiles, do: Chronos.Channel.StatisticalTDL.profiles()

  @doc "The default channel model, `:geometric`, matching `Chronos.Channel.StatisticalTDL`."
  @spec default_channel_model() :: :geometric
  def default_channel_model, do: :geometric

  @doc """
  Validates a `channel_model` value from a JSON body: `"geometric"`, or
  `"statistical:<profile>"` / `"statistical/<profile>"` where `<profile>` is a
  `channel_model_profiles/0` id. Returns `{:ok, :geometric | {:statistical,
  profile}}` or `{:error, message}`. Anything else is rejected uniformly.
  """
  @spec validate_channel_model(term()) ::
          {:ok, :geometric | {:statistical, atom()}} | {:error, String.t()}
  def validate_channel_model(:geometric), do: {:ok, :geometric}
  def validate_channel_model("geometric"), do: {:ok, :geometric}

  def validate_channel_model({:statistical, profile}) do
    if profile in channel_model_profiles() do
      {:ok, {:statistical, profile}}
    else
      {:error, channel_model_message()}
    end
  end

  def validate_channel_model(value) when is_binary(value) do
    case String.split(value, [":", "/"]) do
      ["statistical", profile] ->
        case Enum.find(channel_model_profiles(), &(Atom.to_string(&1) == profile)) do
          nil -> {:error, channel_model_message()}
          found -> {:ok, {:statistical, found}}
        end

      _other ->
        {:error, channel_model_message()}
    end
  end

  def validate_channel_model(_value), do: {:error, channel_model_message()}

  defp channel_model_message do
    profiles = Enum.map_join(channel_model_profiles(), ", ", &Atom.to_string/1)

    "channel_model must be \"geometric\" or \"statistical:<profile>\" (#{profiles})"
  end

  defp validate_number_in_range(value, {minimum, maximum}, key, unit) do
    if is_number(value) and Chronos.Channel.Physics.finite?(value) and
         value >= minimum and value <= maximum do
      canonical = if value == 0.0, do: 0.0, else: value * 1.0
      {:ok, canonical}
    else
      {:error,
       "#{key} must be a number between #{format_bound(minimum)} and #{format_bound(maximum)} #{unit}"}
    end
  end

  @doc """
  The accepted statistical-TDL delay-scale range, `{0.1, 1000.0}`, matching
  `Chronos.Channel.StatisticalTDL.delay_scale_range/0`. Shared by the
  simulation controller and the LiveView delay-scale input.
  """
  @spec delay_scale_range() :: {float(), float()}
  def delay_scale_range, do: Chronos.Channel.StatisticalTDL.delay_scale_range()

  @doc """
  The default statistical-TDL delay scale, `1.0` (the tabulated M.1225
  delays), matching `Chronos.Channel.StatisticalTDL.default_delay_scale/0`.
  """
  @spec default_delay_scale() :: float()
  def default_delay_scale, do: Chronos.Channel.StatisticalTDL.default_delay_scale()

  @doc """
  Validates a `delay_scale` value from a JSON body or a LiveView form: a finite
  number in `delay_scale_range/0`. Anything else is rejected uniformly (never
  defaulted). The scaling is illustrative time scaling, not a calibration.
  Returns `{:ok, float}` or `{:error, message}`.
  """
  @spec validate_delay_scale(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_delay_scale(value) do
    if Chronos.Channel.StatisticalTDL.valid_delay_scale?(value) do
      {:ok, value * 1.0}
    else
      {minimum, maximum} = delay_scale_range()
      {:error, "delay_scale must be a number between #{inspect(minimum)} and #{inspect(maximum)}"}
    end
  end

  @doc """
  The per-wall attenuation-override bounds in dB (`0..40`) for the editing
  panel (#35), matching the interactive-editing design lock. Mirrored by
  `Chronos.PanelEdit.attenuation_range/0`.
  """
  @spec attenuation_range() :: {float(), float()}
  def attenuation_range, do: Chronos.PanelEdit.attenuation_range()

  @doc """
  Validates a per-wall attenuation override: a finite number in `0..40` dB.
  Form values arrive as strings, so the LiveView parses them before calling;
  non-numbers, negatives, out-of-range and non-finite values are rejected.
  `nil` is NOT accepted here — "Auto (use material)" is a separate checkbox
  event that clears `wall.attenuation_db` to `nil`.
  Returns `{:ok, value}` or `{:error, message}`.
  """
  @spec validate_attenuation(term()) :: {:ok, number()} | {:error, String.t()}
  def validate_attenuation(value) do
    {minimum, maximum} = attenuation_range()

    if is_number(value) and Chronos.Channel.Physics.finite?(value) and
         value >= minimum and value <= maximum do
      {:ok, value}
    else
      {:error, "attenuation must be a number between #{minimum} and #{maximum} dB"}
    end
  end

  @doc """
  The z-height bounds in metres (`-5..+5`) for the editing panel's node/wall
  height fields (#35), matching the interactive-editing design lock. Mirrored
  by `Chronos.PanelEdit.z_range/0`.
  """
  @spec z_range() :: {float(), float()}
  def z_range, do: Chronos.PanelEdit.z_range()

  @doc """
  Validates a z-height edit: a finite number in `-5..+5` m. Form values arrive
  as strings, so the LiveView parses them before calling; non-numbers,
  out-of-range and non-finite values are rejected.
  Returns `{:ok, value}` or `{:error, message}`.
  """
  @spec validate_z(term()) :: {:ok, number()} | {:error, String.t()}
  def validate_z(value) do
    {minimum, maximum} = z_range()

    if is_number(value) and Chronos.Channel.Physics.finite?(value) and
         value >= minimum and value <= maximum do
      {:ok, value}
    else
      {:error, "z must be a number between #{minimum} and #{maximum} m"}
    end
  end

  @doc """
  Validates a wall material id against the 11-material `Chronos.Material`
  catalogue (#35). Accepts a string or atom id present in the catalogue and
  returns the catalogue atom; unknown ids are rejected (never defaulted).
  Returns `{:ok, atom_id}` or `{:error, message}`.
  """
  @spec validate_material(term()) :: {:ok, atom()} | {:error, String.t()}
  def validate_material(value) do
    case Chronos.Material.fetch(value) do
      nil -> {:error, "material must be one of the catalogue ids"}
      material -> {:ok, material.id}
    end
  end

  @doc """
  Clamps `value` into `{minimum, maximum}`.

  Shared by the LiveView controls so an out-of-range field edit lands on the
  same bound the validators enforce instead of being silently dropped.
  """
  @spec clamp(number(), {number(), number()}) :: number()
  def clamp(value, {minimum, maximum}) do
    value |> max(minimum) |> min(maximum)
  end

  @doc """
  Parses an optional integer query parameter within `[minimum, maximum]`.

  Query parameters arrive as strings (GET endpoints), so this full-consumption
  `Integer.parse/1` guard is the query-string counterpart to the JSON-body
  integer guards in `ChronosWeb.SimulationController`. Returns `{:ok, value}`
  (the default when absent) or `{:error, message}`.
  """
  @spec parse_query_integer(map(), String.t(), integer(), integer(), integer()) ::
          {:ok, integer()} | {:error, String.t()}
  def parse_query_integer(params, key, default, minimum, maximum) do
    case Map.get(params, key) do
      nil ->
        {:ok, default}

      value when is_binary(value) ->
        case Integer.parse(value) do
          {integer, ""} when integer >= minimum and integer <= maximum ->
            {:ok, integer}

          _ ->
            {:error, invalid_integer_message(key, minimum, maximum)}
        end

      _ ->
        {:error, invalid_integer_message(key, minimum, maximum)}
    end
  end

  defp invalid_integer_message(key, minimum, maximum) do
    "invalid #{key}: expected an integer between #{minimum} and #{maximum}"
  end

  @doc """
  Parses an optional float query parameter within `[minimum, maximum]`.

  Query parameters arrive as strings (GET endpoints), so this
  full-consumption `Float.parse/1` guard is the query-string counterpart to
  the JSON-body number guards. Returns `{:ok, value}` (the default when
  absent) or `{:error, message}`.
  """
  @spec parse_query_float(map(), String.t(), float(), float(), float()) ::
          {:ok, float()} | {:error, String.t()}
  def parse_query_float(params, key, default, minimum, maximum) do
    case Map.get(params, key) do
      nil ->
        {:ok, default}

      value when is_binary(value) ->
        case Float.parse(value) do
          {number, ""} when number >= minimum and number <= maximum ->
            {:ok, number}

          _ ->
            {:error, invalid_number_message(key, minimum, maximum)}
        end

      _ ->
        {:error, invalid_number_message(key, minimum, maximum)}
    end
  end

  defp invalid_number_message(key, minimum, maximum) do
    "invalid #{key}: expected a number between #{format_bound(minimum)} and #{format_bound(maximum)}"
  end

  defp format_bound(value), do: :erlang.float_to_binary(value * 1.0, decimals: 1)
end

defmodule ChronosWeb.ApiParams.JSONParser do
  @moduledoc """
  JSON parser that lets API endpoints format malformed-body errors.

  Phoenix's standard JSON parser raises before a controller can respond. For
  requests under `/api/*`, malformed JSON is retained as an internal sentinel
  so controllers can return the uniform JSON error shape. Other paths retain
  Phoenix's standard parser behavior.

  Route matching uses decoded path segments, matching Phoenix router behavior
  for percent-encoded paths.
  """

  @behaviour Plug.Parsers

  @invalid_key "chronos_invalid_json"

  @doc "Initializes the JSON parser with Phoenix's configured decoder."
  @impl Plug.Parsers
  @spec init(keyword()) :: term()
  def init(opts), do: Plug.Parsers.JSON.init(opts)

  @doc "Parses JSON and retains malformed API requests as a sentinel."
  @impl Plug.Parsers
  @spec parse(Plug.Conn.t(), binary(), binary(), list(), term()) ::
          {:ok, map(), Plug.Conn.t()}
          | {:error, :too_large, Plug.Conn.t()}
          | {:next, Plug.Conn.t()}
  def parse(conn, type, subtype, headers, opts) do
    Plug.Parsers.JSON.parse(conn, type, subtype, headers, opts)
  rescue
    error in Plug.Parsers.ParseError ->
      if ChronosWeb.ApiParams.api_request?(conn) do
        {:ok, %{@invalid_key => {:invalid_json, Exception.message(error)}}, conn}
      else
        reraise error, __STACKTRACE__
      end
  end

  @doc "Returns whether decoded parameters represent malformed JSON."
  @spec invalid?(map()) :: boolean()
  def invalid?(params) when is_map(params) do
    match?(%{@invalid_key => {:invalid_json, _message}}, params)
  end
end

defmodule ChronosWeb.ApiParams.RequestPlug do
  @moduledoc """
  Enforces the JSON API request rules before Phoenix can consume internals.

  Runs at the endpoint ahead of `Plug.MethodOverride` and format negotiation:
  write methods reject any query string, and reserved `_`-prefixed fields are
  rejected in body and query alike. GET/HEAD keep query parameters (the export
  and scene-list endpoints use them) but still reject reserved fields.
  """

  @behaviour Plug

  @write_methods ~w(POST PUT PATCH DELETE)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if ChronosWeb.ApiParams.api_request?(conn) do
      conn = Plug.Conn.fetch_query_params(conn)

      cond do
        conn.method in @write_methods and conn.query_string != "" ->
          reject(
            conn,
            "query parameters are not accepted on #{conn.method} requests; send a JSON body"
          )

        reserved_field?(conn.body_params) or reserved_field?(conn.query_params) ->
          reject(conn, "reserved field")

        true ->
          conn
      end
    else
      conn
    end
  end

  defp reject(conn, message) do
    conn
    |> Plug.Conn.put_status(:bad_request)
    |> Phoenix.Controller.json(%{error: message})
    |> Plug.Conn.halt()
  end

  defp reserved_field?(%Plug.Conn.Unfetched{}), do: false

  defp reserved_field?(params) when is_map(params) do
    Enum.any?(params, fn {key, _value} ->
      is_binary(key) and String.starts_with?(key, "_")
    end)
  end

  defp reserved_field?(_params), do: false
end
