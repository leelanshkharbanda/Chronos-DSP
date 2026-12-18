defmodule ChronosWeb.LocalSweeps.Store do
  @moduledoc false

  import Bitwise, only: [band: 2]

  alias Chronos.{Project, Sweep}
  alias Chronos.Project.Store, as: Projects
  alias Chronos.Sweep.{Checkpoint, Plan}
  alias ChronosWeb.LocalProjects

  @ledger "study.json"
  @source "source.chronos.json"
  @checkpoint "rows"
  @state "state.json"
  @max_ledger_bytes 24 * 1024
  @job_pattern ~r/\A[0-9a-f]{64}\z/

  def source(%Projects{} = store, id) do
    with {:ok, id} <- LocalProjects.id(id), do: Projects.saved_source(store, id)
  end

  def create(%Projects{} = store, displayed, spec, %Plan{} = plan) do
    with {:ok, current} <- source(store, displayed.project_id),
         :ok <- same_save(displayed, current),
         {:ok, root} <- project_dir(store, current.project_id, :create) do
      metadata = %{
        "version" => 1,
        "project_id" => current.project_id,
        "revision" => current.revision,
        "generation" => current.generation,
        "snapshot_sha256" => current.snapshot_sha256,
        "plan_id" => plan.id,
        "model_version" => plan.source.settings.model_version,
        "spec" => spec
      }

      id = study_id(metadata)
      directory = Path.join(root, id)

      with :ok <- publish_study(root, directory, current.bytes, metadata),
           do: open(store, current.project_id, id)
    end
  end

  def open(%Projects{} = store, project_id, id) do
    with {:ok, id} <- job_id(id),
         {:ok, root} <- project_dir(store, project_id, :read),
         directory = Path.join(root, id),
         :ok <- existing_dir(directory),
         {:ok, bytes} <- read(Path.join(directory, @ledger), @max_ledger_bytes),
         {:ok, %{"version" => 1, "project_id" => ^project_id} = metadata} <- Jason.decode(bytes),
         true <- valid_identity?(metadata, id),
         {:ok, source} <- read(Path.join(directory, @source), Project.max_bytes()),
         true <- digest(source) == metadata["snapshot_sha256"],
         {:ok, project} <- Project.decode(source),
         {:ok, plan} <- Plan.new(project, metadata["spec"]),
         true <- plan.id == metadata["plan_id"],
         true <- plan.source.settings.model_version == metadata["model_version"] do
      {:ok,
       %{id: id, project_id: project_id, directory: directory, metadata: metadata, plan: plan}}
    else
      {:error, %{code: _}} = error -> error
      :missing -> not_found()
      _ -> failure("This sweep’s saved source or identity is damaged or incompatible.")
    end
  end

  def recent(%Projects{} = store, project_id) do
    with {:ok, root} <- project_dir(store, project_id, :read),
         {:ok, names} <- File.ls(root) do
      names
      |> Enum.filter(&match?({:ok, _}, job_id(&1)))
      |> Enum.flat_map(fn id ->
        dir = Path.join(root, id)

        with :ok <- existing_dir(dir),
             {:ok, bytes} <- read(Path.join(dir, @ledger), @max_ledger_bytes),
             {:ok, %{"version" => 1, "project_id" => ^project_id} = metadata} <-
               Jason.decode(bytes),
             true <- valid_identity?(metadata, id),
             {:ok, stat} <- File.stat(Path.join(dir, @ledger), time: :posix) do
          [%{id: id, metadata: metadata, updated_at: stat.mtime, state: status(dir)}]
        else
          _ -> []
        end
      end)
      |> Enum.sort_by(&{-&1.updated_at, &1.id})
      |> Enum.take(20)
    else
      _ -> []
    end
  end

  def frozen_source(job) do
    with {:ok, bytes} <- read(Path.join(job.directory, @source), Project.max_bytes()),
         true <- digest(bytes) == job.metadata["snapshot_sha256"] do
      {:ok, bytes}
    else
      _ -> failure("This sweep’s frozen project is unavailable or damaged.")
    end
  end

  def checkpoint(job) do
    directory = Path.join(job.directory, @checkpoint)

    case existing_dir(directory) do
      :ok -> {:ok, Checkpoint.new(directory, :resume)}
      :missing -> {:ok, Checkpoint.new(directory, :create)}
      {:error, _} = error -> error
    end
  end

  def status(directory) do
    with {:ok, bytes} <- read(Path.join(directory, @state), 8192),
         {:ok, %{"state" => state} = status} <- Jason.decode(bytes),
         true <- state in ~w(running stopping cancelled failed completed completed_with_errors) do
      status
    else
      _ -> %{"state" => "ready"}
    end
  end

  def write_status(job, state, error \\ nil) do
    data = %{
      "state" => to_string(state),
      "message" => error && String.slice(error.message, 0, 512)
    }

    path = Path.join(job.directory, @state)
    temp = Path.join(job.directory, ".state-" <> nonce())

    try do
      with :ok <- write_new(temp, Jason.encode!(data)),
           :ok <- File.rename(temp, path),
           do: sync_dir(job.directory)
    after
      File.rm(temp)
    end
  end

  def path(project_id, id \\ nil)
  def path(project_id, nil), do: "/studio/projects/#{project_id}/sweeps"
  def path(project_id, id), do: path(project_id) <> "/" <> id

  defp valid_identity?(metadata, id) do
    with %{
           "revision" => revision,
           "generation" => generation,
           "snapshot_sha256" => sha,
           "plan_id" => plan,
           "model_version" => model,
           "spec" => %{"case_id" => case_id}
         } <- metadata,
         true <- is_integer(revision) and revision > 0,
         true <- is_integer(generation) and generation > 0,
         {:ok, _} <- job_id(sha),
         {:ok, _} <- job_id(plan),
         true <- is_binary(model) and is_binary(case_id) do
      study_id(metadata) == id
    else
      _ -> false
    end
  end

  defp study_id(metadata) do
    ~w(version project_id revision generation snapshot_sha256 plan_id model_version)
    |> Enum.map(&Map.fetch!(metadata, &1))
    |> Jason.encode!()
    |> digest()
  end

  defp same_save(%{generation: generation, revision: revision, snapshot_sha256: sha}, %{
         generation: generation,
         revision: revision,
         snapshot_sha256: sha
       }),
       do: :ok

  defp same_save(_, _),
    do:
      Sweep.error(
        :conflict,
        "revision",
        "The project changed after preview. Reload and preview the saved revision again."
      )

  defp publish_study(root, directory, bytes, metadata) do
    case existing_dir(directory) do
      :ok -> :ok
      :missing -> publish_new(root, directory, bytes, metadata)
      error -> error
    end
  end

  defp publish_new(root, directory, bytes, metadata) do
    temp = Path.join(root, ".pending-" <> nonce())

    try do
      with :ok <- ensure_dir(temp),
           :ok <- write_new(Path.join(temp, @source), bytes),
           :ok <- write_new(Path.join(temp, @ledger), Jason.encode!(metadata)),
           :ok <- sync_dir(temp),
           :ok <- File.rename(temp, directory),
           :ok <- sync_dir(root) do
        :ok
      else
        {:error, reason} when reason in [:eexist, :enotempty] -> existing_dir(directory)
        _ -> failure("Could not freeze the project or save this sweep on this laptop.")
      end
    after
      File.rm(Path.join(temp, @ledger))
      File.rm(Path.join(temp, @source))
      File.rmdir(temp)
    end
  end

  defp project_dir(%Projects{root: root}, project_id, mode) do
    with {:ok, id} <- LocalProjects.id(project_id),
         :ok <- existing_dir(root),
         base = Path.join(root, ".sweeps"),
         :ok <- checked_dir(base, mode),
         directory = Path.join(base, id),
         :ok <- checked_dir(directory, mode) do
      {:ok, directory}
    end
  end

  defp checked_dir(path, :create), do: ensure_dir(path)
  defp checked_dir(path, :read), do: existing_dir(path)

  defp ensure_dir(path) do
    case File.mkdir(path) do
      :ok ->
        case File.chmod(path, 0o700) do
          :ok ->
            with :ok <- existing_dir(path),
                 :ok <- sync_dir(Path.dirname(path)) do
              :ok
            else
              _ -> failure("The local sweep folder could not be verified or synced.")
            end

          _ ->
            failure("The local sweep folder could not be made private.")
        end

      {:error, :eexist} ->
        existing_dir(path)

      _ ->
        failure("The local sweep folder could not be created.")
    end
  end

  defp existing_dir(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory, mode: mode}} when band(mode, 0o077) == 0 -> :ok
      {:error, :enoent} -> :missing
      _ -> failure("The local sweep folder is not a private directory.")
    end
  end

  defp read(path, limit) do
    with {:ok, %File.Stat{type: :regular, size: size, mode: mode}}
         when size <= limit and band(mode, 0o077) == 0 <- File.lstat(path),
         {:ok, bytes} when is_binary(bytes) and byte_size(bytes) <= limit <-
           File.open(path, [:read, :binary], &IO.binread(&1, limit + 1)) do
      {:ok, bytes}
    else
      {:error, :enoent} -> :missing
      _ -> failure("A local sweep file is unavailable or damaged.")
    end
  end

  defp write_new(path, bytes) do
    File.open(path, [:write, :exclusive, :binary], fn file ->
      with :ok <- File.chmod(path, 0o600),
           :ok <- :file.write(file, bytes),
           do: :file.sync(file)
    end)
    |> case do
      {:ok, result} -> result
      {:error, _} = error -> error
    end
  end

  defp sync_dir(path) do
    with {:ok, dir} <- :file.open(path, [:directory, :read, :raw]) do
      try do
        :file.sync(dir)
      after
        :file.close(dir)
      end
    end
  end

  defp job_id(id) when is_binary(id) do
    if Regex.match?(@job_pattern, id), do: {:ok, id}, else: not_found()
  end

  defp job_id(_), do: not_found()

  defp nonce(), do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
  defp digest(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)
  defp failure(message), do: Sweep.error(:output_failed, "sweep", message)
  defp not_found(), do: Sweep.error(:not_found, "sweep", "This local sweep is not available.")
end
