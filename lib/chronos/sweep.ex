defmodule Chronos.Sweep do
  @moduledoc """
  Runs bounded experiments in stable plan order with the same observations as
  single-case project replay. Use a background process from interactive clients.
  """

  alias Chronos.{DSP, Project, World}
  alias Chronos.Sweep.{Checkpoint, Plan, Results, RFResult}

  @pause_ms 10

  @doc """
  Runs one job at a time per application VM, with one low-priority case
  process. Cancellation finishes the in-flight case and stops before the next
  one. Progress calls the provided two-argument function with counts and the
  last row (or nil at the start). The optional checkpoint must be a local
  storage handle constructed outside a browser request, not a raw path.
  """
  def run(%Plan{} = plan, opts \\ []) do
    lock = {__MODULE__, self()}

    if :global.set_lock(lock, [node()], 0) do
      priority = Process.flag(:priority, :low)

      try do
        execute(plan, opts)
      after
        Process.flag(:priority, priority)
        :global.del_lock(lock, [node()])
      end
    else
      error(
        :sweep_busy,
        "sweep",
        "Another sweep is running. Stop it or wait before starting a new one."
      )
    end
  end

  @doc "Reads durable rows and summaries without running or modifying any case."
  def inspect_checkpoint(%Plan{} = plan, %Checkpoint{mode: :resume} = store) do
    engine = Project.engine_provenance()

    with {:ok, saved} <- Checkpoint.open(store, plan, engine) do
      build_result(plan, engine, counts(plan, saved), saved, :partial)
    end
  end

  @doc "Reads verified rows while identifying damaged entries to the local Studio."
  def inspect_partial(%Plan{} = plan, %Checkpoint{mode: :resume} = store) do
    engine = Project.engine_provenance()

    with {:ok, saved, issues} <- Checkpoint.inspect(store, plan, engine),
         {:ok, result} <- build_result(plan, engine, counts(plan, saved), saved, :partial) do
      {:ok, result, Enum.reverse(issues)}
    end
  end

  defp execute(plan, opts) do
    tools = %{
      cancelled?: Keyword.get(opts, :cancelled?, fn -> false end),
      report: Keyword.get(opts, :on_progress, fn _, _ -> :ok end),
      on_case: Keyword.get(opts, :on_case, fn _ -> :ok end),
      retry?: Keyword.get(opts, :retry_failed?, false),
      store: Keyword.get(opts, :checkpoint)
    }

    with {:ok, _} <- Application.ensure_all_started(:telemetry),
         :ok <- check_required_engine(),
         engine = Project.engine_provenance(),
         {:ok, saved} <- Checkpoint.open(tools.store, plan, engine) do
      progress = counts(plan, saved)
      tools.report.(progress, nil)
      run_cases(plan, engine, tools, progress, saved)
    end
  end

  defp check_required_engine do
    if Application.get_env(:chronos, :require_nif, false) and not DSP.nif_loaded?() do
      error(:run_failed, "engine", "Native DSP is unavailable. Reinstall the matching release.")
    else
      :ok
    end
  end

  defp run_cases(plan, engine, tools, progress, saved) do
    pending =
      Enum.filter(plan.runs, fn run ->
        if tools.retry?,
          do: match?(%{"status" => "error"}, saved[run.id]),
          else: not Map.has_key?(saved, run.id)
      end)

    Enum.reduce_while(pending, {progress, saved, false}, fn run, {progress, rows, false} ->
      if tools.cancelled?.() do
        {:halt, {progress, rows, true}}
      else
        tools.on_case.(run.id)
        row = run_case(plan, run, engine)

        outcome =
          if tools.retry?,
            do: Checkpoint.save_retry(tools.store, run, row, engine),
            else: Checkpoint.save(tools.store, run, row, engine)

        case outcome do
          {:ok, row} ->
            progress = replace_count(progress, rows[run.id], row)
            tools.report.(progress, row)
            Process.sleep(@pause_ms)
            {:cont, {progress, Map.put(rows, run.id, row), false}}

          error ->
            {:halt, error}
        end
      end
    end)
    |> case do
      {:error, _} = failure ->
        failure

      {progress, rows, stopped?} ->
        status = if stopped?, do: :cancelled, else: :partial
        build_result(plan, engine, progress, rows, status, stopped?)
    end
  end

  defp replace_count(progress, nil, row), do: count_row(row, progress)

  defp replace_count(progress, previous, row) do
    metrics = if previous["status"] == "ok", do: :succeeded, else: :failed

    prior = progress |> Map.update!(:completed, &(&1 - 1)) |> Map.update!(metrics, &(&1 - 1))
    count_row(row, prior)
  end

  defp build_result(plan, engine, counts, rows, incomplete_status, cancelled? \\ false) do
    status =
      cond do
        counts.completed < counts.total -> incomplete_status
        cancelled? and counts.failed > 0 -> :cancelled
        counts.failed > 0 -> :completed_with_errors
        true -> :completed
      end

    ordered = for run <- plan.runs, row = rows[run.id], do: row
    {:ok, Results.new(plan, engine, status, counts, ordered)}
  end

  defp counts(plan, saved) do
    Enum.reduce(
      Map.values(saved),
      %{total: length(plan.runs), completed: 0, succeeded: 0, failed: 0},
      &count_row/2
    )
  end

  defp count_row(row, progress) do
    metric = if row["status"] == "ok", do: :succeeded, else: :failed
    progress |> Map.update!(:completed, &(&1 + 1)) |> Map.update!(metric, &(&1 + 1))
  end

  defp run_case(plan, input, engine) do
    with {:ok, item} <- apply_inputs(plan, input),
         {:ok, observation} <- Project.render_batch_case(item, input.tick, input.receiver_id),
         :ok <- same_engine(RFResult.engine(observation), observation, engine) do
      Results.row(plan, input, observation)
    else
      {:error, failure} -> Results.failed_row(plan, input, failure)
    end
  end

  # A cochannel policy can retain no paths and specify exactly zero noise.
  # This valid all-zero observation never calls a DSP backend.
  defp same_engine(nil, %{engine: nil}, _expected), do: :ok

  defp same_engine(nil, _observation, _expected),
    do: error(:run_failed, "receiver", "No DSP block was produced for this receiver.")

  defp same_engine(engine, _observation, expected) do
    if engine != "mixed" and Project.engine_provenance(engine) == expected do
      :ok
    else
      error(:run_failed, "engine", "The DSP engine changed during this sweep.")
    end
  end

  defp apply_inputs(plan, input) do
    source = apply_power(plan, input)
    settings = %{source.settings | carrier_freq_hz: input.carrier_hz, seed: input.seed}
    world = source.checkpoint.world

    if plan.wall do
      with %Chronos.Material{id: material} <- Chronos.Material.fetch(input.material),
           {:ok, world} <- World.set_wall_material(world, plan.wall.id, material) do
        {:ok, %{source | settings: settings, checkpoint: %{source.checkpoint | world: world}}}
      else
        _ -> error(:invalid_input, "materials", "Cannot apply the material to the selected wall.")
      end
    else
      {:ok, %{source | settings: settings}}
    end
  end

  defp apply_power(%{source: source, power_target: nil}, _input), do: source

  defp apply_power(%{source: source, power_target: %{source_key: nil}}, input),
    do: %{source | settings: %{source.settings | tx_power: input.tx_power_dbm}}

  defp apply_power(%{source: source, experiment: experiment}, input),
    do: %{
      source
      | experiment:
          Plan.source_power_document(experiment.document, input.tx_source_key, input.tx_power_dbm)
    }

  @doc false
  def error(code, field, message), do: {:error, %{code: code, field: field, message: message}}
end
