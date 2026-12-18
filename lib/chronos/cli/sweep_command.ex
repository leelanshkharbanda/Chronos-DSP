defmodule Chronos.CLI.SweepCommand do
  @moduledoc false

  alias Chronos.{CLI, Project, Sweep}
  alias Chronos.CLI.Output
  alias Chronos.Sweep.{Checkpoint, Plan, Results}

  @switches [
    plan: [:string, :keep],
    dry_run: [:boolean, :keep],
    checkpoint: [:string, :keep],
    resume: [:boolean, :keep],
    inspect: [:boolean, :keep],
    output: [:string, :keep],
    format: [:string, :keep]
  ]

  @help """
  Usage: chronos-run sweep PROJECT --plan SPEC [--dry-run]
         [--checkpoint NEW_DIRECTORY | --checkpoint DIRECTORY --resume]
         [--format json|rows-csv|summary-csv] [--output PATH|-]
         chronos-run sweep PROJECT --plan SPEC --checkpoint DIRECTORY --inspect

  Sweeps one saved case across material, carrier (Hz), transmitter power (dBm),
  receiver, tick and base seed. Power uses the saved common setting unless
  the RF policy binds named transmitters; then the plan needs tx_source_key.
  --dry-run previews case count and estimated work without running.
  --inspect exports only the rows already committed to a matching checkpoint.
  The project and plan are never modified. Progress goes to standard error.
  """

  def run([flag], cancelled?, stdout) when flag in ["--help", "-h"],
    do: Output.write("-", nil, @help, cancelled?, stdout)

  def run(args, cancelled?, stdout) do
    with :ok <- CLI.check_cancelled(cancelled?),
         {:ok, command} <- parse(args),
         :ok <- regular_input(command.project, "project"),
         :ok <- regular_input(command.plan, "plan"),
         :ok <- Output.validate(command.output, command.project),
         :ok <- Output.validate(command.output, command.plan),
         :ok <- protect_checkpoint(command.output, command.checkpoint),
         {:ok, bytes} <- read_plan(command.plan),
         {:ok, spec} <- Plan.decode_spec(bytes),
         {:ok, project} <- Project.read(command.project),
         {:ok, plan} <- Plan.new(project, spec),
         {:ok, result} <- execute(command, plan, cancelled?),
         :ok <-
           Output.write(
             command.output,
             command.project,
             Results.encode(result, command.format),
             cancelled?,
             stdout
           ) do
      case result do
        %{status: :completed_with_errors, progress: %{failed: failed}} when not command.inspect ->
          CLI.error(
            :run_failed,
            "cases",
            "#{failed} cases failed. Check their errors in the exported rows."
          )

        _ ->
          :ok
      end
    end
  end

  defp execute(%{dry_run: true}, plan, _), do: {:ok, Plan.preview(plan)}

  defp execute(%{inspect: true, checkpoint: checkpoint}, plan, _) do
    Sweep.inspect_checkpoint(plan, Checkpoint.new(checkpoint, :resume))
  end

  defp execute(command, plan, cancelled?) do
    mode = if command.resume, do: :resume, else: :create
    store = if command.checkpoint, do: Checkpoint.new(command.checkpoint, mode)

    result =
      Sweep.run(plan, checkpoint: store, cancelled?: cancelled?, on_progress: &report_progress/2)

    case result do
      {:ok, %{status: :cancelled}} ->
        message =
          if store,
            do: "Sweep cancelled. Completed cases remain available in the checkpoint.",
            else: "Sweep cancelled. The output was not replaced."

        CLI.error(:cancelled, "signal", message)

      outcome ->
        outcome
    end
  end

  defp report_progress(counts, row) do
    if is_nil(row) or counts.completed == counts.total or rem(counts.completed, 10) == 0 do
      IO.puts(
        :stderr,
        "chronos-run: sweep #{counts.completed}/#{counts.total} cases, #{counts.failed} failed"
      )
    end
  end

  defp parse(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [project], []} ->
        with :ok <- validate_opts(opts),
             {:ok, format} <- parse_format(opts[:format] || "json") do
          {:ok,
           %{
             project: project,
             plan: opts[:plan],
             output: opts[:output] || "-",
             checkpoint: opts[:checkpoint],
             format: format,
             dry_run: opts[:dry_run] == true,
             inspect: opts[:inspect] == true,
             resume: opts[:resume] == true
           }}
        end

      {_opts, _position, [{flag, _} | _]} ->
        CLI.error(:invalid_input, flag, "Invalid option or value. See sweep --help.")

      _ ->
        CLI.error(:invalid_input, "project", "Pass exactly one project file. See sweep --help.")
    end
  end

  defp validate_opts(opts) do
    cond do
      length(opts) != length(Enum.uniq(Keyword.keys(opts))) ->
        CLI.error(:invalid_input, "options", "Each sweep option may appear only once.")

      opts[:plan] in [nil, "", "-"] ->
        CLI.error(:invalid_input, "plan", "Pass a sweep specification with --plan PATH.")

      opts[:checkpoint] in ["", "-"] ->
        CLI.error(:invalid_input, "checkpoint", "Pass a local checkpoint directory.")

      (opts[:resume] || opts[:inspect]) && is_nil(opts[:checkpoint]) ->
        CLI.error(:invalid_input, "checkpoint", "--resume and --inspect require --checkpoint.")

      opts[:resume] && opts[:inspect] ->
        CLI.error(
          :invalid_input,
          "options",
          "Choose --resume to finish cases or --inspect to export existing cases."
        )

      opts[:dry_run] && (opts[:checkpoint] || opts[:format] not in [nil, "json"]) ->
        CLI.error(:invalid_input, "dry-run", "Preview uses JSON and does not open a checkpoint.")

      true ->
        :ok
    end
  end

  defp parse_format("json"), do: {:ok, :json}
  defp parse_format("rows-csv"), do: {:ok, :rows_csv}
  defp parse_format("summary-csv"), do: {:ok, :summary_csv}

  defp parse_format(_),
    do: CLI.error(:invalid_input, "format", "Choose json, rows-csv or summary-csv.")

  defp regular_input(path, field) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular}} -> :ok
      _ -> CLI.error(:read_failed, field, "Choose a readable regular #{field} file.")
    end
  end

  defp read_plan(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, Plan.max_spec_bytes() + 1)) do
      {:ok, bytes} when is_binary(bytes) -> {:ok, bytes}
      _ -> CLI.error(:read_failed, "plan", "Could not read the sweep specification.")
    end
  end

  defp protect_checkpoint("-", _directory), do: :ok
  defp protect_checkpoint(_output, nil), do: :ok

  defp protect_checkpoint(output, directory) do
    output = Path.expand(output)
    directory = Path.expand(directory)
    parent = Path.dirname(output)

    inside? =
      List.starts_with?(Path.split(output), Path.split(directory)) or
        same_directory?(parent, directory)

    if inside?,
      do: CLI.error(:output_failed, "output", "Export outside the checkpoint directory."),
      else: :ok
  end

  defp same_directory?(a, b) do
    with {:ok, %File.Stat{type: :directory} = left} <- File.stat(a),
         {:ok, %File.Stat{type: :directory} = right} <- File.stat(b) do
      {left.major_device, left.minor_device, left.inode} ==
        {right.major_device, right.minor_device, right.inode}
    else
      _ -> false
    end
  end
end
