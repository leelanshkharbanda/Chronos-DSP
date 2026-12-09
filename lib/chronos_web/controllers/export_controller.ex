defmodule ChronosWeb.ExportController do
  @moduledoc """
  Read-only HTTP endpoints for exporting simulation results as CSV.

  All three endpoints are CSV-only (`Accept: text/csv`); they take their
  parameters from the query string and reject reserved `_`-prefixed fields via
  `ChronosWeb.ApiParams.RequestPlug`. Integer query parameters are validated by
  `ChronosWeb.ApiParams.parse_query_integer/5`, and `sample_rate` by
  `ChronosWeb.ApiParams.parse_query_float/5`; errors use the same uniform
  `{"error": message}` JSON shape as the rest of the JSON API. The metrics and
  history exports take `version` (`3` default, `1` legacy, `2` link-budget
  columns, `3` adds `rx_power_dbm,noise_power_dbm,snr_db`); see
  `Chronos.Export.metrics_csv/2`.
  """

  use Phoenix.Controller

  alias Chronos.Export
  alias Chronos.Packing
  alias Chronos.Scenario
  alias Chronos.Sim
  alias Chronos.SimFrame
  alias Chronos.Timestep
  alias Chronos.World
  alias ChronosWeb.ApiParams

  @noise_power 0.01
  @default_tx_power ApiParams.default_tx_power()
  @sample_count 512
  @scenario_ids Scenario.ids()
  @max_ticks 100_000
  @max_seed ApiParams.max_seed()
  @max_history_rows 1_000

  @doc """
  Exports one frame of receiver metrics as CSV.

  The `ticks` query parameter must be between 0 and #{@max_ticks}. Each tick
  advances the scenario by #{Timestep.dt_seconds()} seconds (the one fixed
  timestep), so the smaller cap keeps the per-tick simulation bounded; a
  single elapsed-time step is not equivalent because it changes the
  floating-point trajectory.

  The `seed` query parameter must be between 0 and #{@max_seed}. This keeps
  `seed + ticks` safely within the native DSP renderer's unsigned 64-bit
  seed range. The optional `scenario` is one of `#{Enum.join(@scenario_ids, "`, `")}`
  (`orbit` the default). The optional `tx_power` is an integer between 0 and 30
  dBm (default #{@default_tx_power}); it scales the rendered signal power. The
  optional `sample_rate` is a finite number from 1 kHz through 100 MHz
  (default 48 kHz): 48 kHz is flat for indoor multipath, while high rates
  resolve path delays into distinct taps at proportionally more NIF work.
  The optional `noise_power` is a number in `0.0..1.0` (default `0.01`); in
  `:absolute` mode the injected noise follows the thermal floor (see
  `Chronos.Channel.Physics.render_noise_power/1`), while in `:normalized` /
  `:physical` it is the raw scalar. The optional `link_budget`, `noise_figure_db`,
  bandwidth_hz still apply, with absolute-mode defaults from
  `Chronos.Scenario.absolute_noise_opts/0`. The optional `delay_scale` is
  validated by `ChronosWeb.ApiParams` and is only accepted with
  `scenario=statistical_tdl` (otherwise `400`).

  `version` selects the CSV column contract: `3` (default) appends
  `rx_power_dbm,noise_power_dbm,snr_db` after the v2 columns, `1` is the legacy
  columns, `2` appends the link-budget columns; any other value is rejected.
  """
  @spec metrics(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def metrics(conn, params) do
    with {:ok, ticks, seed, scenario, opts} <- parse_common_params(params),
         {:ok, version} <- parse_metrics_version(params) do
      world = stepped_world(scenario, ticks)

      send_csv(
        conn,
        Export.metrics_csv([metric_row(world, ticks, seed, scenario, opts)], version),
        "metrics.csv"
      )
    else
      {:error, message} -> send_error(conn, message)
    end
  end

  @doc """
  Exports a multi-tick metrics history as CSV, one row per sampled tick.

  `from` and `to` are inclusive tick bounds (0..#{@max_ticks}, defaults 0 and
  100) with `to >= from`; `step` (1..#{@max_ticks}, default 1) selects every
  nth tick. At most #{@max_history_rows} rows are emitted. The world is stepped
  incrementally from `from`, so the cost is bounded by `to` rather than
  re-simulating from zero for every row. `seed`, `scenario`, `tx_power`,
  `sample_rate`, `noise_power`, `delay_scale`, `link_budget`, `noise_figure_db`,
  and `bandwidth_hz` match the single-frame endpoints; `version` selects the CSV
  column contract (`3` default, `1` legacy, `2` link-budget columns).
  """
  @spec history(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def history(conn, params) do
    with {:ok, from, to, step, seed, scenario, opts} <- parse_history_params(params),
         {:ok, version} <- parse_metrics_version(params) do
      rows = history_rows(scenario, from, to, step, seed, opts)
      send_csv(conn, Export.metrics_csv(rows, version), "history.csv")
    else
      {:error, message} -> send_error(conn, message)
    end
  end

  @doc """
  Exports samples from the first receiver as CSV.

  The `ticks` query parameter must be between 0 and #{@max_ticks}. Each tick
  advances the scenario by #{Timestep.dt_seconds()} seconds (the one fixed
  timestep), so the smaller cap keeps the per-tick simulation bounded; a
  single elapsed-time step is not equivalent because it changes the
  floating-point trajectory.

  The `seed` query parameter must be between 0 and #{@max_seed}. This keeps
  the native DSP renderer's seed within its unsigned 64-bit range. The
  optional `scenario` is one of the built-in ids (`orbit` default), `limit`
  must be between 1 and 512, `tx_power` is an integer between 0 and 30
  dBm (default #{@default_tx_power}), and `sample_rate` is a finite number
  from 1 kHz through 100 MHz (default 48 kHz). `noise_power` and `delay_scale`
  match the metrics endpoints; `delay_scale` requires `statistical_tdl`.
  """
  @spec samples(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def samples(conn, params) do
    with {:ok, ticks, seed, scenario, opts} <- parse_common_params(params),
         {:ok, limit} <- parse_limit(params) do
      world = stepped_world(scenario, ticks)
      rx = first_receiver(world)

      {_bits, tx_block} = SimFrame.default_tx_block(@sample_count * 2)

      rx_block =
        world
        |> Sim.render(
          tx_block,
          [seed: seed] ++ opts ++ Scenario.channel_opts(scenario)
        )
        |> Map.fetch!(rx.id)

      samples =
        rx_block
        |> Packing.unpack_complex!()
        |> Enum.take(limit)

      send_csv(conn, Export.samples_csv(samples), "samples.csv")
    else
      {:error, message} -> send_error(conn, message)
    end
  end

  defp parse_common_params(params) do
    {min_tx, max_tx} = ApiParams.tx_power_range()

    with {:ok, ticks} <- ApiParams.parse_query_integer(params, "ticks", 0, 0, @max_ticks),
         {:ok, seed} <- ApiParams.parse_query_integer(params, "seed", 1, 0, @max_seed),
         {:ok, scenario} <- parse_scenario(params),
         {:ok, tx_power} <-
           ApiParams.parse_query_integer(params, "tx_power", @default_tx_power, min_tx, max_tx),
         {:ok, sample_rate} <- parse_sample_rate(params),
         {:ok, channel_opts} <-
           parse_channel_query_opts(params, sample_rate, tx_power, scenario) do
      {:ok, ticks, seed, scenario, channel_opts}
    end
  end

  defp parse_history_params(params) do
    {min_tx, max_tx} = ApiParams.tx_power_range()

    with {:ok, from} <- ApiParams.parse_query_integer(params, "from", 0, 0, @max_ticks),
         {:ok, to} <- ApiParams.parse_query_integer(params, "to", 100, 0, @max_ticks),
         {:ok, step} <- ApiParams.parse_query_integer(params, "step", 1, 1, @max_ticks),
         {:ok, seed} <- ApiParams.parse_query_integer(params, "seed", 1, 0, @max_seed),
         {:ok, scenario} <- parse_scenario(params),
         {:ok, tx_power} <-
           ApiParams.parse_query_integer(params, "tx_power", @default_tx_power, min_tx, max_tx),
         {:ok, sample_rate} <- parse_sample_rate(params),
         {:ok, channel_opts} <-
           parse_channel_query_opts(params, sample_rate, tx_power, scenario),
         :ok <- validate_history_range(from, to, step) do
      {:ok, from, to, step, seed, scenario, channel_opts}
    end
  end

  defp parse_channel_query_opts(params, sample_rate, tx_power, scenario) do
    {min_gain, max_gain} = ApiParams.antenna_gain_range()
    {min_nf, max_nf} = ApiParams.noise_figure_range()
    {min_bw, max_bw} = ApiParams.bandwidth_range()
    {min_cl, max_cl} = ApiParams.cable_loss_range()
    {min_ds, max_ds} = ApiParams.delay_scale_range()

    default_link = Atom.to_string(ApiParams.default_link_budget())

    with {:ok, noise_power} <-
           ApiParams.parse_query_float(params, "noise_power", @noise_power, 0.0, 1.0),
         {:ok, delay_scale} <- parse_delay_scale(params, scenario, min_ds, max_ds),
         {:ok, link_budget} <-
           ApiParams.validate_link_budget(Map.get(params, "link_budget", default_link)),
         {:ok, tx_gain_dbi} <-
           ApiParams.parse_query_float(
             params,
             "tx_gain_dbi",
             ApiParams.default_antenna_gain(),
             min_gain,
             max_gain
           ),
         {:ok, rx_gain_dbi} <-
           ApiParams.parse_query_float(
             params,
             "rx_gain_dbi",
             ApiParams.default_antenna_gain(),
             min_gain,
             max_gain
           ),
         {:ok, noise_figure_db} <-
           ApiParams.parse_query_float(
             params,
             "noise_figure_db",
             Scenario.absolute_noise_opts()[:noise_figure_db],
             min_nf,
             max_nf
           ),
         {:ok, bandwidth_hz} <-
           ApiParams.parse_query_float(
             params,
             "bandwidth_hz",
             Scenario.absolute_noise_opts()[:bandwidth_hz],
             min_bw,
             max_bw
           ),
         {:ok, cable_loss_db} <-
           ApiParams.parse_query_float(
             params,
             "cable_loss_db",
             Chronos.Channel.Physics.default_cable_loss_db(),
             min_cl,
             max_cl
           ) do
      {:ok,
       [
         sample_rate: sample_rate,
         noise_power: noise_power,
         delay_scale: delay_scale,
         tx_power: tx_power,
         link_budget: link_budget,
         tx_gain_dbi: tx_gain_dbi,
         rx_gain_dbi: rx_gain_dbi,
         noise_figure_db: noise_figure_db,
         bandwidth_hz: bandwidth_hz,
         cable_loss_db: cable_loss_db
       ]}
    end
  end

  defp parse_delay_scale(params, scenario, minimum, maximum) do
    case Map.fetch(params, "delay_scale") do
      :error when scenario == "statistical_tdl" ->
        {:ok, ApiParams.default_delay_scale()}

      :error ->
        {:ok, ApiParams.default_delay_scale()}

      {:ok, _value} when scenario != "statistical_tdl" ->
        {:error, "delay_scale is only supported by the statistical_tdl scenario"}

      {:ok, _value} ->
        ApiParams.parse_query_float(
          params,
          "delay_scale",
          ApiParams.default_delay_scale(),
          minimum,
          maximum
        )
    end
  end

  defp parse_sample_rate(params) do
    {minimum, maximum} = ApiParams.sample_rate_range()

    ApiParams.parse_query_float(
      params,
      "sample_rate",
      ApiParams.default_sample_rate(),
      minimum,
      maximum
    )
  end

  defp validate_history_range(from, to, _step) when to < from do
    {:error, "invalid history range: to must be greater than or equal to from"}
  end

  defp validate_history_range(from, to, step) do
    rows = div(to - from, step) + 1

    if rows > @max_history_rows do
      {:error,
       "invalid history range: at most #{@max_history_rows} rows (reduce the range or increase step)"}
    else
      :ok
    end
  end

  defp parse_limit(params) do
    ApiParams.parse_query_integer(params, "limit", 128, 1, 512)
  end

  defp parse_metrics_version(params) do
    ApiParams.parse_query_integer(params, "version", 3, 1, 3)
  end

  defp parse_scenario(params), do: ApiParams.validate_scenario(params, "orbit")

  defp metric_row(world, tick, seed, scenario, channel_opts) do
    metrics =
      SimFrame.metrics(
        world,
        [tick: tick, seed: seed] ++ channel_opts ++ Scenario.channel_opts(scenario)
      )

    Map.merge(metrics, %{tick: tick, time_s: world.time_s})
  end

  defp history_rows(scenario, from, to, step, seed, channel_opts) do
    world = stepped_world(scenario, from)
    ticks = Enum.to_list(from..to//step)

    opts = %{
      scenario: scenario,
      step: step,
      seed: seed,
      channel_opts: channel_opts
    }

    collect_history(ticks, world, opts, [])
  end

  defp collect_history([], _world, _opts, acc), do: Enum.reverse(acc)

  defp collect_history([tick | rest], world, opts, acc) do
    row = metric_row(world, tick, opts.seed, opts.scenario, opts.channel_opts)

    next_world = if rest == [], do: world, else: step_ticks(world, opts.scenario, opts.step)
    collect_history(rest, next_world, opts, [row | acc])
  end

  defp stepped_world(scenario, ticks) do
    step_ticks(Scenario.world(scenario), scenario, ticks)
  end

  defp step_ticks(world, _scenario, 0), do: world

  defp step_ticks(world, scenario, count) do
    Enum.reduce(1..count, world, fn _tick, current ->
      Scenario.step(current, scenario, Timestep.dt_seconds())
    end)
  end

  defp first_receiver(world) do
    world
    |> World.nodes_by_type(:rx)
    |> Enum.sort_by(&to_string(&1.id))
    |> List.first()
  end

  defp send_csv(conn, csv, filename) do
    conn
    |> put_resp_content_type("text/csv")
    |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
    |> send_resp(200, csv)
  end

  defp send_error(conn, message) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: message})
  end
end
