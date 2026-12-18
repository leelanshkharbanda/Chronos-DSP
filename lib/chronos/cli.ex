defmodule Chronos.CLI do
  @moduledoc "Offline project replay entry point for the bundled Chronos runtime."

  alias Chronos.{DSP, Project, RunState}
  alias Chronos.CLI.{Experiment, Output, Result, SweepCommand}

  @max_range_ticks 64
  @advance_batch 1_000
  @switches [
    variant: :string,
    receiver: :string,
    experiment: :string,
    tick: :integer,
    range: :string,
    format: :string,
    output: :string
  ]

  @switches_with_duplicates Enum.map(@switches, fn {key, type} -> {key, [type, :keep]} end)

  @help """
  Usage: chronos-run PROJECT [--variant ID] [--receiver ID] [--tick N | --range FIRST:LAST]
         [--experiment PATH] [--format json|metrics-csv|samples-csv|markdown] [--output PATH|-]
         chronos-run sweep --help
         chronos-run --help

  Replays a saved Chronos project without starting the Studio or a web server.
  Defaults: active variant, saved receiver and tick, JSON to standard output.
  Cases with embedded RF policies replay them by default. Use --experiment only for a
  case without an embedded policy. The project is unchanged.
  Ranges include both endpoints and are limited to #{@max_range_ticks} ticks.
  Earlier ticks cannot be reconstructed from an edited checkpoint.
  Files are replaced only after a successful run; the project is never overwritten.
  """

  @doc false
  def main(args) do
    owner = self()
    cancellation = make_ref()
    cancel_file = System.get_env("CHRONOS_CANCEL_FILE")

    System.trap_signal(:sigterm, __MODULE__, fn ->
      send(owner, cancellation)
      :ok
    end)

    status =
      case run(args, cancelled?: fn -> cancelled?(cancellation, cancel_file) end) do
        :ok ->
          0

        {:error, error} ->
          IO.puts(:stderr, "chronos-run: #{error.code} (#{error.field}): #{error.message}")
          error.status
      end

    System.halt(status)
  end

  @doc false
  def run(args, opts \\ []) do
    cancelled? = Keyword.get(opts, :cancelled?, fn -> false end)
    stdout = Keyword.get(opts, :stdout, :standard_io)

    case args do
      ["sweep" | rest] ->
        case SweepCommand.run(rest, cancelled?, stdout) do
          {:error, error} -> {:error, normalize_error(error)}
          :ok -> :ok
        end

      [help] when help in ["--help", "-h"] ->
        Output.write("-", nil, @help, cancelled?, stdout)

      _ ->
        with :ok <- check_cancelled(cancelled?),
             {:ok, command} <- parse(args),
             :ok <- regular_input(command.input),
             {:ok, %{project: project, sha256: sha256}} <- Project.read_with_digest(command.input),
             {:ok, selected} <- Project.case_for(project, command.variant),
             {:ok, ticks} <- selected_ticks(command, selected.settings.tick),
             {:ok, experiment} <- Experiment.open(command.experiment, selected),
             :ok <- Experiment.validate_export(experiment, command.format, ticks),
             inputs <-
               if(command.experiment,
                 do: [command.input, {:experiment, command.experiment}],
                 else: command.input
               ),
             :ok <- Output.validate(command.output, inputs),
             :ok <- start_runtime(),
             {:ok, frames} <-
               render(project, selected, command.receiver, ticks, cancelled?, experiment),
             :ok <- check_cancelled(cancelled?),
             bytes <- encode(project, sha256, selected, frames, command.format, experiment) do
          Output.write(command.output, inputs, bytes, cancelled?, stdout)
        else
          {:error, error} -> {:error, normalize_error(error)}
        end
    end
  end

  @doc false
  def check_cancelled(cancelled?) do
    if cancelled?.(),
      do: error(:cancelled, "signal", "Run cancelled. The destination was not replaced."),
      else: :ok
  end

  @doc false
  def error(code, field, message),
    do: {:error, normalize_error(%{code: code, field: field, message: message})}

  defp parse(args) do
    case OptionParser.parse(args, strict: @switches_with_duplicates) do
      {_opts, _positions, [{flag, _value} | _]} ->
        error(:invalid_input, flag, "Unknown option or invalid value. See --help.")

      {opts, [input], []} ->
        with :ok <- unique_options(opts),
             {:ok, selection} <- parse_selection(opts),
             {:ok, format} <- parse_format(opts[:format] || "json") do
          {:ok,
           %{
             input: input,
             variant: opts[:variant],
             receiver: opts[:receiver],
             experiment: opts[:experiment],
             selection: selection,
             format: format,
             output: opts[:output] || "-"
           }}
        end

      {_opts, _positions, []} ->
        error(:invalid_input, "project", "Pass exactly one project file. See --help.")
    end
  end

  defp unique_options(opts) do
    case opts |> Keyword.keys() |> Enum.frequencies() |> Enum.find(fn {_, n} -> n > 1 end) do
      nil -> :ok
      {key, _} -> error(:invalid_input, "--#{key}", "Option must appear at most once.")
    end
  end

  defp regular_input(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular}} ->
        :ok

      {:ok, _} ->
        error(:invalid_input, "project", "Expected a regular project file.")

      {:error, reason} ->
        error(
          :read_failed,
          "project",
          "Could not open #{inspect(path)}: #{:file.format_error(reason)}."
        )
    end
  end

  defp parse_selection(opts) do
    case {opts[:tick], opts[:range]} do
      {nil, nil} -> {:ok, :checkpoint}
      {tick, nil} -> {:ok, {tick, tick}}
      {nil, range} -> parse_range(range)
      {_, _} -> error(:invalid_input, "tick", "Use --tick or --range, not both.")
    end
  end

  defp parse_range(range) do
    with [first, last] <- String.split(range, ":", parts: 2),
         {first, ""} <- Integer.parse(first),
         {last, ""} <- Integer.parse(last),
         true <- first <= last and last - first < @max_range_ticks do
      {:ok, {first, last}}
    else
      _ ->
        error(
          :invalid_input,
          "range",
          "Use FIRST:LAST in ascending order, with at most #{@max_range_ticks} ticks."
        )
    end
  end

  defp parse_format("json"), do: {:ok, :json}
  defp parse_format("metrics-csv"), do: {:ok, :metrics_csv}
  defp parse_format("samples-csv"), do: {:ok, :samples_csv}
  defp parse_format("markdown"), do: {:ok, :markdown}

  defp parse_format(_),
    do: error(:invalid_input, "format", "Choose json, metrics-csv, samples-csv or markdown.")

  defp selected_ticks(%{selection: :checkpoint}, checkpoint), do: {:ok, checkpoint..checkpoint}

  defp selected_ticks(%{selection: {first, last}}, checkpoint) do
    cond do
      first < 0 or last > RunState.max_tick() ->
        error(:invalid_input, "tick", "Use ticks between 0 and #{RunState.max_tick()}.")

      first < checkpoint ->
        error(
          :invalid_input,
          "tick",
          "This case starts at saved tick #{checkpoint}. Select that tick or a later one."
        )

      true ->
        {:ok, first..last}
    end
  end

  defp start_runtime do
    with {:ok, _} <- Application.ensure_all_started(:telemetry),
         true <-
           not Application.get_env(:chronos, :require_nif, false) or DSP.nif_loaded?() do
      :ok
    else
      false ->
        error(:run_failed, "engine", "Native DSP is unavailable. Reinstall the matching release.")

      {:error, reason} ->
        error(:run_failed, "engine", "Could not start the simulation runtime: #{inspect(reason)}")
    end
  end

  defp render(project, selected, receiver, ticks, cancelled?, experiment) do
    with :ok <- check_cancelled(cancelled?),
         {:ok, pid} <- Project.open_session(project, selected.id) do
      Process.unlink(pid)
      receiver = receiver || selected.receiver_id

      try do
        with :ok <-
               advance_to_range(
                 pid,
                 selected.settings.tick,
                 ticks.first,
                 receiver,
                 cancelled?,
                 experiment
               ) do
          ticks
          |> Enum.reduce_while({:ok, []}, fn tick, {:ok, acc} ->
            with :ok <- check_cancelled(cancelled?),
                 {:ok, frame} <- observe(pid, tick, receiver, experiment) do
              {:cont, {:ok, [frame | acc]}}
            else
              error -> {:halt, error}
            end
          end)
          |> case do
            {:ok, frames} -> {:ok, Enum.reverse(frames)}
            error -> error
          end
        end
      catch
        :exit, _ -> error(:run_failed, "engine", "The simulation stopped before it finished.")
      after
        Project.close_session(pid)
      end
    end
  end

  defp advance_to_range(pid, current, first, receiver, cancelled?, experiment)
       when first - current > @advance_batch do
    # Unexported jumps cap the work between cancellation checks.
    with :ok <- check_cancelled(cancelled?),
         {:ok, _} <- advance_unexported(pid, current + @advance_batch, receiver, experiment) do
      advance_to_range(pid, current + @advance_batch, first, receiver, cancelled?, experiment)
    end
  end

  defp advance_to_range(_pid, _current, _first, _receiver, _cancelled?, _experiment), do: :ok

  defp advance_unexported(pid, tick, receiver, nil), do: Project.observe(pid, tick, receiver)

  defp advance_unexported(pid, tick, receiver, _experiment),
    do: Experiment.world(pid, tick, receiver)

  defp observe(pid, tick, receiver, nil), do: Project.observe(pid, tick, receiver)

  defp observe(pid, tick, receiver, experiment),
    do: Experiment.observe(pid, tick, receiver, experiment)

  defp encode(project, digest, selected, frames, format, nil) do
    project |> Result.new(digest, selected, frames) |> Result.encode(format)
  end

  defp encode(project, digest, selected, frames, format, experiment) do
    Experiment.encode(project, digest, selected, frames, format, experiment)
  end

  defp normalize_error(%{status: _} = error), do: error

  defp normalize_error(%{code: :render_failed} = error),
    do: normalize_error(%{error | code: :run_failed})

  defp normalize_error(%{code: code, field: field, message: message}) do
    status =
      case code do
        :incompatible_version -> 3
        :output_failed -> 4
        :run_failed -> 5
        :cancelled -> 130
        _ -> 2
      end

    %{code: code, field: field || "project", message: message, status: status}
  end

  defp cancelled?(signal, cancel_file) do
    receive do
      ^signal ->
        send(self(), signal)
        true
    after
      0 -> is_binary(cancel_file) and File.exists?(cancel_file)
    end
  end
end
