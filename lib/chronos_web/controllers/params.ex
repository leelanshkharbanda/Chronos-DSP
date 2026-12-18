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

  alias Chronos.RunState.Options

  defdelegate default_seed(), to: Options
  defdelegate validate_scenario(params, default), to: Options
  defdelegate validate_seed(params, default), to: Options
  defdelegate validate_noise_power(params, default), to: Options
  defdelegate max_seed(), to: Options
  defdelegate default_tx_power(), to: Options
  defdelegate tx_power_range(), to: Options
  defdelegate validate_tx_power(value), to: Options
  defdelegate carrier_freq_presets(), to: Options
  defdelegate default_carrier_freq(), to: Options
  defdelegate validate_carrier_freq(value), to: Options
  defdelegate sample_rate_range(), to: Options
  defdelegate default_sample_rate(), to: Options
  defdelegate sample_rate_presets(), to: Options
  defdelegate validate_sample_rate(value), to: Options
  defdelegate link_budget_modes(), to: Options
  defdelegate default_link_budget(), to: Options
  defdelegate default_noise_figure_db(), to: Options
  defdelegate default_bandwidth_hz(), to: Options
  defdelegate default_cable_loss_db(), to: Options
  defdelegate validate_link_budget(value), to: Options
  defdelegate modulation_schemes(), to: Options
  defdelegate default_modulation(), to: Options
  defdelegate validate_modulation(value), to: Options
  defdelegate antenna_gain_range(), to: Options
  defdelegate default_antenna_gain(), to: Options
  defdelegate validate_tx_gain(value), to: Options
  defdelegate validate_rx_gain(value), to: Options
  defdelegate noise_figure_range(), to: Options
  defdelegate bandwidth_range(), to: Options
  defdelegate cable_loss_range(), to: Options
  defdelegate validate_noise_figure(value), to: Options
  defdelegate validate_bandwidth(value), to: Options
  defdelegate validate_cable_loss(value), to: Options
  defdelegate diffraction_models(), to: Options
  defdelegate default_diffraction_model(), to: Options
  defdelegate validate_diffraction_model(value), to: Options
  defdelegate default_max_bounces(), to: Options
  defdelegate validate_max_bounces(value), to: Options
  defdelegate channel_model_profiles(), to: Options
  defdelegate default_channel_model(), to: Options
  defdelegate validate_channel_model(value), to: Options
  defdelegate delay_scale_range(), to: Options
  defdelegate default_delay_scale(), to: Options
  defdelegate validate_delay_scale(value), to: Options

  @doc "Translates transport fields and syntax to one effective run state."
  def run_settings(params, legacy_profile, syntax, transport_fields) do
    version = Chronos.RunState.settings_version()

    with {:ok, profile} <- settings_profile(params, legacy_profile, syntax, version) do
      settings = Map.drop(params, ["settings_version" | transport_fields])
      settings = if syntax == :query, do: Options.decode_numbers(settings), else: settings

      with {:ok, state} <- Chronos.RunState.resolve_settings(settings, profile) do
        {:ok, state, profile}
      end
    end
  end

  defp settings_profile(params, legacy, syntax, version) do
    case Map.fetch(params, "settings_version") do
      :error ->
        {:ok, legacy}

      {:ok, ^version} when syntax == :json ->
        {:ok, :studio}

      {:ok, version_text} when syntax == :query ->
        if version_text == Integer.to_string(version),
          do: {:ok, :studio},
          else: {:error, "settings_version must be #{version}"}

      {:ok, _version} ->
        {:error, "settings_version must be #{version}"}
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
