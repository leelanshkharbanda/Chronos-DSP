defmodule ChronosWeb.SimulationController do
  @moduledoc """
  Provides a stateless JSON endpoint for running simulator scenarios.
  """

  use Phoenix.Controller

  alias Chronos.Scenario
  alias Chronos.SimFrame
  alias ChronosWeb.ApiParams
  alias ChronosWeb.ApiParams.JSONParser

  @default_scenario "orbit"
  @scenario_ids Scenario.ids()
  @default_seed 1
  @max_tick 1_000_000
  @max_seed ChronosWeb.ApiParams.max_seed()
  @default_sample_rate ApiParams.default_sample_rate()
  @default_noise_power 0.01
  @default_tx_power ApiParams.default_tx_power()
  @min_noise_power 0.0
  @max_noise_power 1.0

  @doc """
  Runs a built-in scenario and returns its metrics and DSP snapshot.

  `tick` must be an integer from `0` through `1_000_000`, and `seed` must be
  an integer from `0` through `4_294_967_295` (default `1`). Values outside
  those ranges return a `400` response with a JSON error. `sample_rate` is an
  optional finite number from 1 kHz through 100 MHz (default 48 kHz),
  validated by `ChronosWeb.ApiParams.validate_sample_rate/1`: 48 kHz is flat
  for indoor multipath, while 10/100 MHz resolve path delays into distinct
  taps (more samples for the same time span, so more NIF work). `tx_power` is
  an optional integer from `0` through `30` dBm (default `10`), validated by
  `ChronosWeb.ApiParams.validate_tx_power/1`; it scales the rendered signal
  power while leaving the noise floor unchanged. `link_budget` is an optional
  `normalized` (default), `physical`, or `absolute` string, validated by
  `ChronosWeb.ApiParams.validate_link_budget/1`; it selects the Friis
  wavelength and antenna-gain terms, and `absolute` adds the dBm metrics.
  `tx_gain_dbi` and `rx_gain_dbi` are optional finite antenna gains in
  `-10..30` dBi (default `0`), validated by
  `ChronosWeb.ApiParams.validate_tx_gain/1` / `validate_rx_gain/1`; they feed
  the Friis `Gt` / `Gr` terms and have no effect in `normalized` mode.
  `noise_figure_db` (0–100 dB, default 5), `bandwidth_hz` (1–1e12 Hz,
  default: the sample rate), and `cable_loss_db` (0–1000 dB, default 2) tune
  the absolute-power readout and are validated by
  `ChronosWeb.ApiParams.validate_noise_figure/1`,
  `validate_bandwidth/1`, and `validate_cable_loss/1`. `delay_scale` is an optional finite
  number in `0.1..1000.0` (default `1.0`), validated by
  `ChronosWeb.ApiParams.validate_delay_scale/1`; it multiplies the statistical
  TDL profile's excess tap delays and is only accepted with
  `scenario: "statistical_tdl"`. The scaling is illustrative, not a
  calibration.

  Top-level request-body fields whose names start with `_` are reserved and
  return `400` with `{"error":"reserved field"}`. This deliberately rejects
  Phoenix's `_method` and `_format` parameters instead of allowing them to
  alter routing or content negotiation.

  Query strings are rejected on this endpoint: parameters come from the JSON
  body only (see `ChronosWeb.ApiParams.RequestPlug`).
  """
  @spec simulate(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def simulate(conn, params) do
    with :ok <- validate_content_type(conn),
         :ok <- validate_json(params),
         {:ok, options} <- validate_params(params) do
      render_simulation(conn, options)
    else
      {:error, message} -> bad_request(conn, message)
    end
  end

  defp render_simulation(conn, options) do
    world = Scenario.world(options.scenario)

    world =
      if options.tick > 0 do
        Scenario.step(world, options.scenario, 0.1 * options.tick)
      else
        world
      end

    {metrics, dsp} =
      SimFrame.metrics_and_dsp(
        world,
        [
          tick: options.tick,
          seed: options.seed,
          sample_rate: options.sample_rate,
          noise_power: options.noise_power,
          tx_power: options.tx_power,
          link_budget: options.link_budget,
          tx_gain_dbi: options.tx_gain_dbi,
          rx_gain_dbi: options.rx_gain_dbi,
          noise_figure_db: options.noise_figure_db,
          bandwidth_hz: options.bandwidth_hz,
          cable_loss_db: options.cable_loss_db,
          delay_scale: options.delay_scale
        ] ++ Scenario.channel_opts(options.scenario)
      )

    json(conn, %{
      tick: options.tick,
      time_s: world.time_s,
      metrics: metrics,
      dsp: dsp
    })
  end

  defp validate_content_type(conn) do
    if json_content_type?(conn) do
      :ok
    else
      {:error, "content type must be application/json"}
    end
  end

  defp json_content_type?(conn) do
    case get_req_header(conn, "content-type") do
      [content_type | _] ->
        case Plug.Conn.Utils.media_type(content_type) do
          {:ok, "application", "json", _params} -> true
          _other -> false
        end

      [] ->
        false
    end
  end

  defp validate_json(params) do
    if JSONParser.invalid?(params) do
      {:error, "malformed JSON body"}
    else
      :ok
    end
  end

  defp validate_params(params) when is_map(params) do
    with {:ok, tick} <- validate_tick(params),
         {:ok, scenario} <- validate_scenario(params),
         {:ok, delay_scale} <- validate_delay_scale(params, scenario),
         {:ok, seed} <- validate_seed(params),
         {:ok, sample_rate} <- validate_sample_rate(params),
         {:ok, noise_power} <- validate_noise_power(params),
         {:ok, tx_power} <- validate_tx_power(params),
         {:ok, link_budget} <- validate_link_budget(params),
         {:ok, tx_gain_dbi} <- validate_tx_gain(params),
         {:ok, rx_gain_dbi} <- validate_rx_gain(params),
         {:ok, noise_figure_db} <- validate_noise_figure(params),
         {:ok, bandwidth_hz} <- validate_bandwidth(params, sample_rate),
         {:ok, cable_loss_db} <- validate_cable_loss(params) do
      {:ok,
       %{
         tick: tick,
         scenario: scenario,
         delay_scale: delay_scale,
         seed: seed,
         sample_rate: sample_rate,
         noise_power: noise_power,
         tx_power: tx_power,
         link_budget: link_budget,
         tx_gain_dbi: tx_gain_dbi,
         rx_gain_dbi: rx_gain_dbi,
         noise_figure_db: noise_figure_db,
         bandwidth_hz: bandwidth_hz,
         cable_loss_db: cable_loss_db
       }}
    end
  end

  defp validate_tick(params) do
    case Map.fetch(params, "tick") do
      {:ok, tick} when is_integer(tick) and tick >= 0 and tick <= @max_tick ->
        {:ok, tick}

      {:ok, tick} when is_integer(tick) and tick > @max_tick ->
        {:error, "tick must be between 0 and #{@max_tick}"}

      :error ->
        {:error, "tick is required"}

      _other ->
        {:error, "tick must be a non-negative integer"}
    end
  end

  defp validate_scenario(params) do
    case Map.get(params, "scenario", @default_scenario) do
      scenario when scenario in @scenario_ids -> {:ok, scenario}
      _other -> {:error, "scenario must be one of: #{Enum.join(@scenario_ids, ", ")}"}
    end
  end

  # delay_scale only means something for the statistical TDL scenario; reject
  # it elsewhere instead of silently ignoring it. The range is validated by
  # ChronosWeb.ApiParams (the same rule the LiveView input uses).
  defp validate_delay_scale(params, scenario) do
    case Map.fetch(params, "delay_scale") do
      :error ->
        {:ok, ApiParams.default_delay_scale()}

      {:ok, _value} when scenario != "statistical_tdl" ->
        {:error, "delay_scale is only supported by the statistical_tdl scenario"}

      {:ok, value} ->
        ApiParams.validate_delay_scale(value)
    end
  end

  defp validate_seed(params) do
    case Map.get(params, "seed", @default_seed) do
      seed when is_integer(seed) and seed >= 0 and seed <= @max_seed ->
        {:ok, seed}

      seed when is_integer(seed) and seed > @max_seed ->
        {:error, "seed must be between 0 and #{@max_seed}"}

      _other ->
        {:error, "seed must be a non-negative integer"}
    end
  end

  defp validate_sample_rate(params) do
    ApiParams.validate_sample_rate(Map.get(params, "sample_rate", @default_sample_rate))
  end

  defp validate_noise_power(params) do
    value = Map.get(params, "noise_power", @default_noise_power)

    if is_number(value) and value >= @min_noise_power and value <= @max_noise_power do
      {:ok, value}
    else
      {:error, "noise_power must be a number between 0.0 and 1.0"}
    end
  end

  defp validate_tx_power(params) do
    ApiParams.validate_tx_power(Map.get(params, "tx_power", @default_tx_power))
  end

  defp validate_link_budget(params) do
    ApiParams.validate_link_budget(
      Map.get(params, "link_budget", ApiParams.default_link_budget())
    )
  end

  defp validate_tx_gain(params) do
    ApiParams.validate_tx_gain(Map.get(params, "tx_gain_dbi", ApiParams.default_antenna_gain()))
  end

  defp validate_rx_gain(params) do
    ApiParams.validate_rx_gain(Map.get(params, "rx_gain_dbi", ApiParams.default_antenna_gain()))
  end

  defp validate_noise_figure(params) do
    default = Chronos.Channel.Physics.default_noise_figure_db()
    ApiParams.validate_noise_figure(Map.get(params, "noise_figure_db", default))
  end

  defp validate_bandwidth(params, sample_rate) do
    ApiParams.validate_bandwidth(Map.get(params, "bandwidth_hz", sample_rate))
  end

  defp validate_cable_loss(params) do
    default = Chronos.Channel.Physics.default_cable_loss_db()
    ApiParams.validate_cable_loss(Map.get(params, "cable_loss_db", default))
  end

  defp bad_request(conn, message) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: message})
  end
end
