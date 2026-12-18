defmodule Chronos.Project.StoreDisk do
  @moduledoc false

  import Bitwise
  alias Chronos.Project
  alias Chronos.Project.Error

  @manifest_version 1
  @manifest_bytes 512
  @header_bytes 32 * 1024
  @revision_limit 9_007_199_254_740_991
  @id_pattern ~r/\A[0-9a-f]{32}\z/
  @sha_pattern ~r/\A[0-9a-f]{64}\z/
  @commit_pattern ~r/\A([1-9][0-9]{0,15})\.commit\z/
  @empty %{saved: nil, backup: nil, autosave: nil, revision: 0}

  def id, do: :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

  def open(root) do
    if Path.type(root) == :absolute do
      root = Path.expand(root)

      with :ok <- private_directory(root),
           :ok <- sync_directory(Path.dirname(root)),
           do: {:ok, root}
    else
      error(:invalid_input, "store", "Use an absolute path to the dedicated private store.")
    end
  end

  def validate_metadata(name, notes) do
    cond do
      not text?(name, 160) or String.trim(name) == "" ->
        error(:invalid_input, "name", "Enter a project name of 1 to 160 UTF-8 bytes.")

      not text?(notes, 4096) ->
        error(:invalid_input, "notes", "Project notes can use up to 4096 UTF-8 bytes.")

      true ->
        :ok
    end
  end

  def read(root, id, fun) do
    with {:ok, dir} <- project_dir(root, id),
         :ok <- existing_directory(dir),
         {:ok, generation, state} <- head(dir) do
      read_current(dir, generation, state, fun, 3)
    end
  end

  defp read_current(dir, generation, state, fun, attempts) do
    # A parallel commit can retire a blob after this read obtained its head.
    case fun.(dir, generation, state) do
      {:error, _} = failure ->
        case head(dir) do
          {:ok, newer, latest} when newer > generation and attempts > 0 ->
            read_current(dir, newer, latest, fun, attempts - 1)

          {:ok, newer, _} when newer > generation ->
            conflict()

          {:error, _} = refreshed_error ->
            refreshed_error

          _ ->
            failure
        end

      result ->
        result
    end
  end

  def update(root, id, expected, fun) do
    with {:ok, dir} <- project_dir(root, id),
         :ok <- if(expected == 0, do: private_directory(dir), else: existing_directory(dir)),
         :ok <- if(expected == 0, do: sync_directory(root), else: :ok),
         {:ok, generation, state} <- head(dir) do
      if generation == expected, do: fun.(dir, generation, state), else: conflict()
    end
  end

  def load(dir, ref) do
    with {:ok, snapshot, _bytes, _sha256} <- load_with_bytes(dir, ref), do: {:ok, snapshot}
  end

  def load_with_bytes(_dir, nil), do: error(:not_found, "project", "No saved copy is available.")

  def load_with_bytes(dir, ref) do
    max_body = Project.max_bytes()

    with {:ok, {header, body}} <- read_snapshot(dir, ref, max_body),
         true <- digest(body) == header.sha256,
         {:ok, project} <- Project.decode(body) do
      {:ok, %{name: header.name, notes: header.notes, project: project}, body, header.sha256}
    else
      false -> damaged()
      {:error, _} = failure -> failure
    end
  end

  def publish(dir, generation, state, snapshot, bytes, revision, transition, before_write) do
    ref = %{blob: id(), revision: revision}
    next = %{transition.(state, ref) | revision: revision}
    dest = blob_path(dir, ref)

    header =
      Jason.encode!(%{name: snapshot.name, notes: snapshot.notes, sha256: digest(bytes)}) <> "\n"

    with :ok <- write_new(dest, [header, bytes], :snapshot, before_write) do
      result = publish_state(dir, generation, state, next, before_write)

      case result do
        {:error, %Error{code: code}} when code != :durability_uncertain -> File.rm(dest)
        _ -> :ok
      end

      result
    end
  end

  def publish_state(dir, generation, state, next, before_write) do
    commit = Path.join(dir, "#{generation + 1}.commit")
    temporary = Path.join(dir, "#{id()}.pending")

    try do
      with :ok <- write_new(temporary, manifest(next), :manifest, before_write),
           :ok <- sync_directory(dir),
           :ok <- checked_write(before_write.(:publish), "publish"),
           :ok <- commit(temporary, commit) do
        case sync_directory(dir) do
          :ok ->
            retire(dir, state, next)
            {:ok, generation + 1}

          {:error, _} ->
            error(
              :durability_uncertain,
              "project",
              "Save may have completed but could not be synced. Reopen before retrying."
            )
        end
      end
    after
      File.rm(temporary)
    end
  end

  defp retire(dir, state, next) do
    # A retired blob can never be referenced by a later transition. Commit
    # markers stay so an old writer can never acquire its old generation slot.
    for ref <- references(state) -- references(next), ref != nil do
      File.rm(blob_path(dir, ref))
    end

    :ok
  end

  def list(root) do
    with :ok <- existing_directory(root),
         {:ok, entries} <- checked_read(File.ls(root)) do
      projects =
        entries
        |> Enum.filter(&valid_id?/1)
        |> Enum.sort()
        |> Enum.flat_map(fn id ->
          case read(root, id, &list_project(id, &1, &2, &3)) do
            {:ok, nil} -> []
            {:ok, item} -> [item]
            {:error, reason} -> [%{id: id, status: :unavailable, error: reason}]
          end
        end)

      {:ok, projects}
    end
  end

  defp list_project(_id, _dir, _generation, %{saved: nil, autosave: nil}), do: {:ok, nil}

  defp list_project(id, dir, _generation, state) do
    with {:ok, {header, _}} <- read_snapshot(dir, state.saved || state.autosave, :header) do
      {:ok,
       %{
         id: id,
         status: if(state.saved, do: :saved, else: :unsaved),
         name: header.name,
         saved_revision: revision(state.saved),
         autosave_revision: revision(state.autosave),
         backup_revision: revision(state.backup),
         updated_at: modified_at(dir, state.saved || state.autosave)
       }}
    end
  end

  defp modified_at(dir, ref) do
    case File.lstat(blob_path(dir, ref), time: :posix) do
      {:ok, %File.Stat{type: :regular, mtime: mtime}} -> mtime
      _ -> 0
    end
  end

  defp revision(nil), do: nil
  defp revision(ref), do: ref.revision

  defp references(state), do: [state.saved, state.backup, state.autosave]

  defp read_snapshot(dir, ref, max_body) do
    read_regular(blob_path(dir, ref), fn file ->
      with {:ok, data} <- read_prefix(file, @header_bytes),
           {newline, 1} <- :binary.match(data, "\n"),
           {:ok, header} <- parse_header(binary_part(data, 0, newline)),
           {:ok, body} <- read_body(file, newline + 1, max_body) do
        {:ok, {header, body}}
      else
        _ -> damaged()
      end
    end)
  end

  defp read_body(_file, _start, :header), do: {:ok, nil}

  defp read_body(file, start, max_body) do
    with {:ok, _} <- :file.position(file, start),
         {:ok, body} <- read_prefix(file, max_body + 1),
         true <- byte_size(body) <= max_body do
      {:ok, body}
    end
  end

  defp parse_header(bytes) do
    with {:ok, %{"name" => name, "notes" => notes, "sha256" => sha256}} <-
           exact_object(bytes, ~w(name notes sha256)),
         true <- is_binary(sha256) and Regex.match?(@sha_pattern, sha256),
         :ok <- validate_metadata(name, notes) do
      {:ok, %{name: name, notes: notes, sha256: sha256}}
    else
      _ -> damaged()
    end
  end

  defp manifest(state) do
    Jason.encode!(%{
      version: @manifest_version,
      revision: state.revision,
      saved: encode_ref(state.saved),
      backup: encode_ref(state.backup),
      autosave: encode_ref(state.autosave)
    })
  end

  defp encode_ref(nil), do: nil
  defp encode_ref(ref), do: [ref.blob, ref.revision]

  defp parse_manifest(bytes) do
    case decode_object(bytes) do
      {:ok, %{"version" => @manifest_version} = doc} -> parse_refs(doc)
      {:ok, %{"version" => _}} -> incompatible_manifest()
      _ -> damaged()
    end
  end

  defp parse_refs(%{"revision" => revision} = doc)
       when is_integer(revision) and revision in 1..@revision_limit do
    with true <- Enum.sort(Map.keys(doc)) == ~w(autosave backup revision saved version),
         {:ok, saved} <- parse_ref(doc["saved"]),
         {:ok, backup} <- parse_ref(doc["backup"]),
         {:ok, autosave} <- parse_ref(doc["autosave"]),
         true <- is_nil(backup) or (not is_nil(saved) and backup.revision < saved.revision),
         true <- is_nil(autosave) or is_nil(saved) or autosave.revision > saved.revision,
         refs = Enum.reject([saved, backup, autosave], &is_nil/1),
         true <- Enum.all?(refs, &(&1.revision <= revision)),
         true <- length(Enum.uniq_by(refs, & &1.blob)) == length(refs) do
      {:ok, %{saved: saved, backup: backup, autosave: autosave, revision: revision}}
    else
      _ -> damaged()
    end
  end

  defp parse_refs(_doc), do: damaged()

  defp incompatible_manifest do
    error(
      :incompatible_version,
      "local format",
      "This local format is unsupported. Open it with a compatible Chronos version."
    )
  end

  defp parse_ref(nil), do: {:ok, nil}

  defp parse_ref([blob, revision]) when is_integer(revision) and revision in 1..@revision_limit do
    if valid_id?(blob), do: {:ok, %{blob: blob, revision: revision}}, else: :invalid
  end

  defp parse_ref(_), do: :invalid

  defp exact_object(bytes, fields) do
    with {:ok, doc} <- decode_object(bytes),
         true <- Enum.sort(Map.keys(doc)) == Enum.sort(fields),
         do: {:ok, doc}
  end

  defp decode_object(bytes) do
    with {:ok, %Jason.OrderedObject{values: entries}} <-
           Jason.decode(bytes, objects: :ordered_objects),
         map = Map.new(entries),
         true <- map_size(map) == length(entries),
         do: {:ok, map}
  end

  defp head(dir) do
    with {:ok, entries} <- checked_read(File.ls(dir)) do
      case Enum.reduce(entries, 0, &highest_commit/2) do
        0 ->
          {:ok, 0, @empty}

        generation ->
          commit = Path.join(dir, "#{generation}.commit")

          with {:ok, bytes} <- read_regular(commit, &read_prefix(&1, @manifest_bytes + 1)),
               true <- byte_size(bytes) <= @manifest_bytes,
               {:ok, state} <- parse_manifest(bytes) do
            {:ok, generation, state}
          else
            false -> damaged()
            other -> other
          end
      end
    end
  end

  defp highest_commit(entry, max) do
    case Regex.run(@commit_pattern, entry) do
      [_, n] -> max(String.to_integer(n), max)
      _ -> max
    end
  end

  defp commit(source, target) do
    case File.ln(source, target) do
      {:error, :eexist} -> conflict()
      other -> checked_write(other, "publish")
    end
  end

  defp write_new(path, data, stage, before_write) do
    case :file.open(path, [:write, :binary, :raw, :exclusive]) do
      {:ok, file} ->
        result =
          try do
            with :ok <- private_mode(path, 0o600),
                 :ok <- before_write.(stage),
                 :ok <- :file.write(file, data),
                 :ok <- :file.sync(file) do
              :ok
            end
          after
            :file.close(file)
          end

        if result != :ok, do: File.rm(path)
        checked_write(result, to_string(stage))

      failure ->
        checked_write(failure, to_string(stage))
    end
  end

  defp read_regular(path, fun) do
    with {:ok, %File.Stat{type: :regular} = stat} <- checked_read(File.lstat(path)),
         :ok <- check_private(stat),
         {:ok, file} <- checked_read(:file.open(path, [:read, :binary, :raw])) do
      try do
        fun.(file)
      after
        :file.close(file)
      end
    else
      {:ok, _} -> damaged()
      failure -> failure
    end
  end

  defp read_prefix(file, size) do
    case :file.read(file, size) do
      :eof -> {:ok, ""}
      other -> checked_read(other)
    end
  end

  defp private_directory(dir) do
    case File.mkdir(dir) do
      :ok -> checked_write(private_mode(dir, 0o700), "create directory")
      {:error, :eexist} -> existing_directory(dir)
      other -> checked_write(other, "create directory")
    end
  end

  defp existing_directory(dir) do
    with {:ok, %File.Stat{type: :directory} = stat} <- checked_read(File.lstat(dir)) do
      check_private(stat)
    else
      {:ok, _} -> error(:invalid_input, "store", "Project storage must be a private directory.")
      other -> other
    end
  end

  defp private_mode(path, mode) do
    if match?({:unix, _}, :os.type()), do: File.chmod(path, mode), else: :ok
  end

  defp check_private(stat) do
    if match?({:unix, _}, :os.type()) and (stat.mode &&& 0o077) != 0 do
      error(:invalid_input, "store", "Project storage must not be accessible to other users.")
    else
      :ok
    end
  end

  defp sync_directory(path) do
    if match?({:unix, _}, :os.type()) do
      result =
        with {:ok, dir} <- :file.open(path, [:directory, :read, :raw]) do
          try do
            :file.sync(dir)
          after
            :file.close(dir)
          end
        end

      checked_write(result, "sync directory")
    else
      :ok
    end
  end

  defp project_dir(root, id) do
    with :ok <- existing_directory(root) do
      if valid_id?(id),
        do: {:ok, Path.join(root, id)},
        else: error(:invalid_input, "project ID", "Select a local project ID, not a path.")
    end
  end

  defp valid_id?(id), do: is_binary(id) and Regex.match?(@id_pattern, id)
  defp blob_path(dir, ref), do: Path.join(dir, ref.blob <> ".snapshot")
  defp text?(text, max), do: is_binary(text) and byte_size(text) <= max and String.valid?(text)
  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  defp checked_read({:ok, _} = success), do: success

  defp checked_read({:error, :enoent}),
    do: error(:not_found, "project", "No local file is available.")

  defp checked_read({:error, reason}),
    do: error(:read_failed, "project", "Cannot read local project (#{inspect(reason)}).")

  defp checked_write(:ok, _action), do: :ok

  defp checked_write({:error, :enospc}, _action),
    do: error(:write_failed, "project", "Not enough disk space. Free space and retry.")

  defp checked_write({:error, reason}, action),
    do: error(:write_failed, "project", "Cannot #{action} local project (#{inspect(reason)}).")

  defp conflict, do: error(:conflict, "revision", "Project changed. Reopen it before saving.")
  defp damaged, do: error(:invalid_input, "project", "Local project data is damaged.")

  defp error(code, field, message),
    do: {:error, %Error{code: code, field: field, message: message}}
end
