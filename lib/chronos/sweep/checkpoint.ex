defmodule Chronos.Sweep.Checkpoint do
  @moduledoc """
  Durable local rows. The CLI owns path selection; the Studio never accepts
  paths through its forms. An fsynced row is published atomically and cannot
  replace an earlier row. Incomplete temporary files are not read on resume.
  """

  alias Chronos.{Project, SimFrame, Sweep}

  @row_bytes 64 * 1024
  @manifest_filename "manifest.json"
  @enforce_keys [:directory, :mode]
  defstruct @enforce_keys

  def new(directory, mode) when is_binary(directory) and mode in [:create, :resume] do
    %__MODULE__{directory: directory, mode: mode}
  end

  def open(nil, _plan, _engine), do: {:ok, %{}}

  def open(%__MODULE__{} = store, plan, engine) do
    manifest = %{
      "format" => "chronos-sweep-checkpoint",
      "version" => 1,
      "plan_id" => plan.id,
      "project_sha256" => plan.project_sha256,
      "project_schema_version" => Project.schema_version(),
      "source_case_id" => plan.source.id,
      "model_version" => plan.source.settings.model_version,
      "case_count" => length(plan.runs),
      "engine" => engine
    }

    with :ok <- prepare(store, manifest) do
      Enum.reduce_while(plan.runs, {:ok, %{}}, fn run, {:ok, rows} ->
        case read_row(store, run, engine) do
          {:ok, row} -> {:cont, {:ok, Map.put(rows, run.id, row)}}
          :missing -> {:cont, {:ok, rows}}
          error -> {:halt, error}
        end
      end)
    end
  end

  def save(nil, _run, row, _engine), do: {:ok, row}

  def save(%__MODULE__{} = store, run, row, engine) do
    payload = Jason.encode!(row)
    record = Jason.encode!(%{"payload" => payload, "sha256" => sha256(payload)})

    with true <- byte_size(record) <= @row_bytes,
         :ok <- publish(store, row_filename(run), record) do
      {:ok, row}
    else
      false ->
        failure("A result row exceeded the checkpoint limit.")

      {:error, :eexist} ->
        # Never overwrite an already published row, even if a second CLI
        # process requested the same resume concurrently.
        case read_row(store, run, engine) do
          :missing -> failure("A checkpoint row disappeared during the write.")
          outcome -> outcome
        end

      {:error, reason} ->
        write_error(reason)
    end
  end

  defp prepare(%{mode: :create, directory: directory} = store, manifest) do
    case File.mkdir(directory) do
      :ok ->
        with :ok <- File.chmod(directory, 0o700),
             :ok <- publish(store, @manifest_filename, Jason.encode!(manifest)) do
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
         {:ok, bytes} <- read_file(Path.join(directory, @manifest_filename)),
         {:ok, ^manifest} <- Jason.decode(bytes) do
      :ok
    else
      _ ->
        failure("Checkpoint does not match this project, sweep plan or engine, or is unreadable.")
    end
  end

  defp read_row(store, run, engine) do
    case read_file(Path.join(store.directory, row_filename(run))) do
      {:ok, bytes} ->
        with {:ok, %{"payload" => payload, "sha256" => digest}} when is_binary(payload) <-
               Jason.decode(bytes),
             true <- sha256(payload) == digest,
             {:ok, row} when is_map(row) <- Jason.decode(payload),
             true <- matching_row?(run, row),
             true <- valid_outcome?(row, engine) do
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

  defp valid_outcome?(%{"status" => "error", "error" => error}, _engine) do
    is_map(error) and Enum.all?(~w(code field message), &is_binary(error[&1]))
  end

  defp valid_outcome?(
         %{
           "status" => "ok",
           "samples" => samples,
           "measurement" => measurement,
           "engine" => engine
         },
         engine
       ) do
    is_map(measurement) and is_list(samples) and
      length(samples) == SimFrame.sample_count() and
      length(samples) == measurement["complex_sample_count"] and
      bounded?(measurement["sample_power_linear"], 0, 1.0e79) and
      bounded?(measurement["ber"], 0, 1) and
      Enum.all?(samples, fn
        [re, im] -> bounded?(re, -3.403e38, 3.403e38) and bounded?(im, -3.403e38, 3.403e38)
        _ -> false
      end)
  end

  defp valid_outcome?(_, _), do: false

  defp bounded?(number, lo, hi), do: is_number(number) and number >= lo and number <= hi

  defp read_file(path) do
    with {:ok, %File.Stat{type: :regular, size: size}} when size <= @row_bytes <- File.lstat(path),
         {:ok, bytes} when is_binary(bytes) and byte_size(bytes) <= @row_bytes <-
           File.open(path, [:read, :binary], &IO.binread(&1, @row_bytes + 1)) do
      {:ok, bytes}
    else
      {:error, :enoent} -> :missing
      _ -> :invalid
    end
  end

  defp publish(store, destination, bytes) do
    temp = Path.join(store.directory, ".pending-" <> Base.encode16(:crypto.strong_rand_bytes(12)))
    final = Path.join(store.directory, destination)

    with {:ok, device} <- File.open(temp, [:write, :binary, :exclusive]) do
      try do
        with :ok <- File.chmod(temp, 0o600),
             :ok <- :file.write(device, bytes),
             :ok <- :file.sync(device),
             :ok <- File.close(device) do
          File.ln(temp, final)
        end
      after
        File.close(device)
        File.rm(temp)
      end
    end
  end

  defp sha256(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
  defp row_filename(run), do: "case-#{run.index}.json"

  defp write_error(reason),
    do: failure("Cannot write the checkpoint: #{:file.format_error(reason)}.")

  defp failure(message), do: Sweep.error(:output_failed, "checkpoint", message)
end
