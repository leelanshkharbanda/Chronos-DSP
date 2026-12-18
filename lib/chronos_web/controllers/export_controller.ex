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

  alias Chronos.{Export, Packing, RunState, Scenario, Sim, SimFrame, World}
  alias ChronosWeb.ApiParams

  @sample_count 512
  @max_ticks RunState.max_tick()
  @max_history_rows 1_000

  @doc "Exports one selected frame of receiver metrics as CSV."
  @spec metrics(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def metrics(conn, params) do
    with {:ok, state, profile} <- parse_common_params(params, ["version"]),
         {:ok, version} <- parse_metrics_version(params) do
      world = stepped_world(state.scenario, state.tick)

      conn
      |> record_settings(profile, state)
      |> send_csv(Export.metrics_csv([metric_row(world, state)], version), "metrics.csv")
    else
      {:error, message} -> send_error(conn, message)
    end
  end

  @doc "Exports an inclusive, bounded range of sampled ticks as CSV."
  @spec history(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def history(conn, params) do
    with {:ok, from, to, step, state, profile} <- parse_history_params(params),
         {:ok, version} <- parse_metrics_version(params) do
      rows = history_rows(%{state | tick: from}, to, step)

      conn
      |> record_settings(profile, %{state | tick: from}, %{from: from, to: to, step: step})
      |> send_csv(Export.metrics_csv(rows, version), "history.csv")
    else
      {:error, message} -> send_error(conn, message)
    end
  end

  @doc "Exports the first receiver's complex samples as CSV."
  @spec samples(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def samples(conn, params) do
    with {:ok, state, profile} <- parse_common_params(params, ["limit"]),
         {:ok, limit} <- parse_limit(params, profile) do
      world = stepped_world(state.scenario, state.tick)
      samples = sample_block(world, state, profile) |> Enum.take(limit)

      conn
      |> record_settings(profile, state)
      |> send_csv(Export.samples_csv(samples), "samples.csv")
    else
      {:error, message} -> send_error(conn, message)
    end
  end

  defp sample_block(world, state, :studio) do
    SimFrame.samples(world, RunState.render_opts(state))
  end

  defp sample_block(world, state, :legacy_csv) do
    rx = first_receiver(world)
    {_bits, tx_block} = SimFrame.default_tx_block(@sample_count * 2)

    world
    |> Sim.render(tx_block, RunState.render_opts(state))
    |> Map.fetch!(rx.id)
    |> Packing.unpack_complex!()
  end

  defp parse_common_params(params, extra_fields) do
    with :ok <- reject_csv_tick(params, "ticks"),
         {:ok, tick} <- ApiParams.parse_query_integer(params, "ticks", 0, 0, @max_ticks),
         {:ok, state, profile} <-
           ApiParams.run_settings(params, :legacy_csv, :query, ["ticks" | extra_fields]) do
      {:ok, %{state | tick: tick}, profile}
    end
  end

  defp parse_history_params(params) do
    with :ok <- reject_csv_tick(params, "from and to"),
         {:ok, from} <- ApiParams.parse_query_integer(params, "from", 0, 0, @max_ticks),
         {:ok, to} <- ApiParams.parse_query_integer(params, "to", 100, 0, @max_ticks),
         {:ok, step} <- ApiParams.parse_query_integer(params, "step", 1, 1, @max_ticks),
         :ok <- validate_history_range(from, to, step),
         {:ok, state, profile} <-
           ApiParams.run_settings(params, :legacy_csv, :query, ~w(from to step version)) do
      {:ok, from, to, step, state, profile}
    end
  end

  defp reject_csv_tick(%{"settings_version" => _version, "tick" => _tick}, fields),
    do: {:error, "tick is not a CSV field; use #{fields}"}

  defp reject_csv_tick(_params, _fields), do: :ok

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

  defp parse_limit(params, :studio) do
    count = SimFrame.sample_count()
    ApiParams.parse_query_integer(params, "limit", count, 1, count)
  end

  defp parse_limit(params, :legacy_csv),
    do: ApiParams.parse_query_integer(params, "limit", 128, 1, 512)

  defp parse_metrics_version(params) do
    ApiParams.parse_query_integer(params, "version", 3, 1, 3)
  end

  defp metric_row(world, state) do
    world
    |> SimFrame.metrics(RunState.render_opts(state))
    |> Map.merge(%{tick: state.tick, time_s: world.time_s})
  end

  defp history_rows(state, to, step) do
    world = stepped_world(state.scenario, state.tick)
    ticks = Enum.to_list(state.tick..to//step)

    collect_history(ticks, world, state, step, [])
  end

  defp collect_history([], _world, _state, _step, acc), do: Enum.reverse(acc)

  defp collect_history([tick | rest], world, state, step, acc) do
    row = metric_row(world, %{state | tick: tick})

    next_world =
      if rest == [], do: world, else: Scenario.advance_ticks(world, state.scenario, step)

    collect_history(rest, next_world, state, step, [row | acc])
  end

  defp stepped_world(scenario, ticks) do
    Scenario.advance_ticks(Scenario.world(scenario), scenario, ticks)
  end

  defp record_settings(conn, profile, state, selection \\ nil)

  defp record_settings(conn, :studio, state, selection) do
    settings = RunState.effective_settings(state)
    settings = if selection, do: Map.put(settings, :selection, selection), else: settings

    conn
    |> put_resp_header("x-chronos-settings", Jason.encode!(settings))
    |> put_resp_header("x-chronos-model-version", state.model_version)
  end

  defp record_settings(conn, :legacy_csv, _state, _selection), do: conn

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
