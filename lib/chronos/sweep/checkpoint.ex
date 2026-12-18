defmodule Chronos.Sweep.Checkpoint do
  @moduledoc """
  Durable local rows. The CLI owns path selection; the Studio never accepts
  paths through its forms. An fsynced row is published atomically and cannot
  replace an earlier row. Incomplete temporary files are not read on resume.
  """

  alias Chronos.{PrivateFS, SimFrame, Sweep}
  alias Chronos.Sweep.Plan

  @row_bytes 64 * 1024
  @manifest_filename "manifest.json"
  @enforce_keys [:directory, :mode]
  defstruct @enforce_keys

  def new(directory, mode) when is_binary(directory) and mode in [:create, :resume] do
    %__MODULE__{directory: directory, mode: mode}
  end

  def open(nil, _plan, _engine), do: {:ok, %{}}

  def open(%__MODULE__{} = store, plan, engine) do
    with {:ok, rows, []} <- read(store, plan, engine), do: {:ok, rows}
  end

  @doc "Reads verified rows, including earlier successes if another row is damaged."
  def inspect(%__MODULE__{mode: :resume} = store, plan, engine),
    do: read(store, plan, engine, true)

  defp read(store, plan, engine, tolerate? \\ false) do
    manifest = %{
      "format" => "chronos-sweep-checkpoint",
      "version" => Plan.schema_version(plan),
      "plan_id" => plan.id,
      "project_sha256" => plan.project_sha256,
      "project_schema_version" => plan.project_schema_version,
      "source_case_id" => plan.source.id,
      "model_version" => plan.source.settings.model_version,
      "case_count" => length(plan.runs),
      "engine" => engine
    }

    manifest =
      if plan.experiment,
        do: Map.put(manifest, "experiment_sha256", plan.experiment.sha256),
        else: manifest

    with :ok <- prepare(store, manifest) do
      Enum.reduce_while(plan.runs, {:ok, %{}, []}, fn run, {:ok, rows, errors} ->
        case read_row(store, run, engine) do
          {:ok, row} -> {:cont, {:ok, Map.put(rows, run.id, row), errors}}
          :missing -> {:cont, {:ok, rows, errors}}
          {:error, issue} when tolerate? -> {:cont, {:ok, rows, [issue | errors]}}
          error -> {:halt, error}
        end
      end)
    end
  end

  def save(nil, _run, row, _engine), do: {:ok, row}

  def save(%__MODULE__{} = store, run, row, engine) do
    with {:ok, bytes} <- record(row),
         :ok <- publish(store, row_filename(run), bytes) do
      {:ok, row}
    else
      {:error, :eexist} ->
        # Never overwrite an already published row, even if a second CLI
        # process requested the same resume concurrently.
        case read_row(store, run, engine) do
          :missing -> failure("A checkpoint row disappeared during the write.")
          outcome -> outcome
        end

      {:error, issue} when is_map(issue) ->
        {:error, issue}

      {:error, reason} ->
        write_error(reason)
    end
  end

  # The original failure is immutable. A separately published retry may
  # supersede it; a successful observation is never eligible for retry.
  def save_retry(nil, _run, row, _engine), do: {:ok, row}

  def save_retry(%__MODULE__{} = store, run, row, engine) do
    with {:ok, %{"status" => "error"}} <- read_row(store, run, engine),
         {:ok, bytes} <- record(row),
         :ok <- publish_retry(store, run, row, bytes) do
      read_row(store, run, engine)
    else
      {:ok, row} -> {:ok, row}
      :missing -> failure("Cannot retry a case without a recorded failure.")
      {:error, :eexist} -> read_row(store, run, engine)
      {:error, issue} when is_map(issue) -> {:error, issue}
      {:error, reason} -> write_error(reason)
    end
  end

  defp publish_retry(store, run, %{"status" => "ok"}, bytes),
    do: publish(store, retry_filename(run), bytes)

  defp publish_retry(store, run, _failure, bytes),
    do: publish(store, retry_error_filename(run), bytes, &PrivateFS.replace_file/2)

  defp record(row) do
    payload = Jason.encode!(row)
    record = Jason.encode!(%{"payload" => payload, "sha256" => sha256(payload)})

    if byte_size(record) <= @row_bytes,
      do: {:ok, record},
      else: failure("A result row exceeded the checkpoint limit.")
  end

  defp prepare(%{mode: :create, directory: directory} = store, manifest) do
    case PrivateFS.mkdir(directory) do
      :ok ->
        with :ok <- publish(store, @manifest_filename, Jason.encode!(manifest)) do
          :ok
        else
          {:error, reason} -> write_error(reason)
        end

      {:error, :eexist} ->
        failure("Checkpoint exists. Use --resume or choose a new directory.")

      {:error, reason} ->
        write_error(reason)
    end
  end

  defp prepare(%{mode: :resume, directory: directory}, manifest) do
    with {:ok, %File.Stat{type: :directory}} <- File.lstat(directory),
         :ok <- PrivateFS.check_windows(Path.dirname(directory), :directory),
         :ok <- PrivateFS.check_windows(directory, :directory),
         {:ok, bytes} <- read_file(Path.join(directory, @manifest_filename)),
         {:ok, ^manifest} <- Jason.decode(bytes) do
      :ok
    else
      _ ->
        failure("Checkpoint does not match this project, sweep plan or engine, or is unreadable.")
    end
  end

  defp read_row(store, run, engine) do
    case read_record(store, row_filename(run), run, engine) do
      {:ok, %{"status" => "error"} = original} ->
        case read_record(store, retry_filename(run), run, engine) do
          :missing ->
            case read_record(store, retry_error_filename(run), run, engine) do
              :missing -> {:ok, original}
              outcome -> outcome
            end

          outcome ->
            outcome
        end

      outcome ->
        outcome
    end
  end

  defp read_record(store, filename, run, engine) do
    case read_file(Path.join(store.directory, filename)) do
      {:ok, bytes} ->
        with {:ok, %{"payload" => payload, "sha256" => digest}} when is_binary(payload) <-
               Jason.decode(bytes),
             true <- sha256(payload) == digest,
             {:ok, row} when is_map(row) <- Jason.decode(payload),
             true <- matching_row?(run, row),
             true <- valid_outcome?(row, engine, run) do
          {:ok, row}
        else
          _ -> failure("Checkpoint case #{run.index} is damaged or has different inputs.")
        end

      :missing ->
        :missing

      _ ->
        failure("Cannot read checkpoint case #{run.index}.")
    end
  end

  defp matching_row?(run, row) do
    Enum.all?(run, fn {key, value} -> Map.fetch(row, Atom.to_string(key)) == {:ok, value} end) and
      is_map(row["differences_from_source"])
  end

  defp valid_outcome?(%{"status" => "error", "error" => error}, _engine, _run) do
    is_map(error) and Enum.all?(~w(code field message), &is_binary(error[&1]))
  end

  defp valid_outcome?(
         %{"status" => "ok", "samples" => samples, "measurement" => measurement} = row,
         engine,
         %{capture_sample_bound: capture}
       ) do
    is_map(measurement) and is_list(samples) and length(samples) == capture and
      measurement["complex_sample_count"] == capture and valid_samples?(samples) and
      bounded?(measurement["sample_power_linear"], 0, 1.0e79) and
      valid_rf_score?(measurement, row["receiver_report"]) and
      valid_rf_engine?(row, engine) and
      valid_optional_samples?(row["aligned_samples"], SimFrame.sample_count()) and
      valid_optional_samples?(row["payload_window_samples"], SimFrame.sample_count())
  end

  defp valid_outcome?(
         %{
           "status" => "ok",
           "samples" => samples,
           "measurement" => measurement,
           "engine" => engine
         },
         engine,
         _run
       ) do
    is_map(measurement) and is_list(samples) and
      length(samples) == SimFrame.sample_count() and
      length(samples) == measurement["complex_sample_count"] and
      bounded?(measurement["sample_power_linear"], 0, 1.0e79) and
      bounded?(measurement["ber"], 0, 1) and
      valid_samples?(samples)
  end

  defp valid_outcome?(_, _, _), do: false

  defp valid_samples?(samples) do
    Enum.all?(samples, fn
      [re, im] -> bounded?(re, -3.403e38, 3.403e38) and bounded?(im, -3.403e38, 3.403e38)
      _ -> false
    end)
  end

  defp valid_optional_samples?(nil, _bound), do: true

  defp valid_optional_samples?(samples, bound),
    do: is_list(samples) and length(samples) <= bound and valid_samples?(samples)

  defp valid_rf_engine?(%{"engine_state" => "rendered", "engine" => engine}, engine), do: true

  defp valid_rf_engine?(
         %{"engine_state" => "not_exercised", "engine" => nil, "samples" => samples},
         _
       ),
       do: Enum.all?(samples, fn [re, im] -> re == 0 and im == 0 end)

  defp valid_rf_engine?(_, _), do: false

  defp valid_rf_score?(
         %{"ber_status" => "unsupported", "ber" => nil, "bits_evaluated" => nil},
         nil
       ),
       do: true

  defp valid_rf_score?(measurement, report) when is_map(report) do
    keys = ~w(ber sync_status trials bits_evaluated bits_discarded bit_errors)
    evaluated = report["bits_evaluated"]
    errors = report["bit_errors"]

    Map.take(measurement, keys) === Map.take(report, keys) and
      case measurement["ber_status"] do
        "evaluated" ->
          report["sync_status"] == "acquired" and is_integer(evaluated) and evaluated > 0 and
            is_integer(errors) and errors in 0..evaluated and report["ber"] == errors / evaluated

        "unavailable" ->
          report["sync_status"] in ["failed", "not_attempted"] and evaluated == 0 and
            report["ber"] == nil and errors == nil

        _ ->
          false
      end
  end

  defp valid_rf_score?(_, _), do: false

  defp bounded?(number, lo, hi), do: is_number(number) and number >= lo and number <= hi

  defp read_file(path) do
    with {:ok, %File.Stat{type: :regular, size: size}} when size <= @row_bytes <- File.lstat(path),
         :ok <- PrivateFS.check_windows(path, :file),
         {:ok, bytes} when is_binary(bytes) and byte_size(bytes) <= @row_bytes <-
           File.open(path, [:read, :binary], &IO.binread(&1, @row_bytes + 1)) do
      {:ok, bytes}
    else
      {:error, :enoent} -> :missing
      _ -> :invalid
    end
  end

  defp publish(store, destination, bytes, commit \\ &PrivateFS.publish_file/2) do
    temp = Path.join(store.directory, ".pending-" <> Base.encode16(:crypto.strong_rand_bytes(12)))
    final = Path.join(store.directory, destination)

    with :ok <- PrivateFS.check_windows(store.directory, :directory),
         {:ok, device} <- File.open(temp, [:write, :binary, :exclusive]) do
      try do
        with :ok <- PrivateFS.secure_created(temp),
             :ok <- :file.write(device, bytes),
             :ok <- :file.sync(device),
             :ok <- File.close(device) do
          with :ok <- commit.(temp, final), do: sync_dir(store.directory)
        end
      after
        File.close(device)
        File.rm(temp)
      end
    end
  end

  defp sync_dir(path), do: PrivateFS.sync_dir(path)

  defp sha256(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
  defp row_filename(run), do: "case-#{run.index}.json"
  defp retry_filename(run), do: "retry-#{run.index}.json"
  defp retry_error_filename(run), do: "retry-error-#{run.index}.json"

  defp write_error(reason),
    do: failure("Cannot write the checkpoint: #{:file.format_error(reason)}.")

  defp failure(message), do: Sweep.error(:output_failed, "checkpoint", message)
end
