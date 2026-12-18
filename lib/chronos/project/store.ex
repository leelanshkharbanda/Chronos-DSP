defmodule Chronos.Project.Store do
  @moduledoc """
  Private, local project storage. Only a trusted local adapter chooses the root.
  Portable project validation and simulation replay remain in Chronos.Project.

  A draft is immutable: pass the returned draft forward after each edit or
  successful write. A stale draft cannot replace a newer disk generation.
  """

  alias Chronos.Project
  alias Chronos.Project.{Error, StoreDisk}

  defmodule Draft do
    @moduledoc "An editable snapshot, owned by the local project adapter."
    @enforce_keys [:id, :snapshot]
    defstruct @enforce_keys ++
                [
                  revision: 1,
                  generation: 0,
                  owner: nil,
                  saved: nil,
                  saved_revision: nil,
                  autosaved_revision: nil,
                  pending_recovery: false
                ]
  end

  @enforce_keys [:root, :before_write]
  defstruct @enforce_keys

  @doc "Opens a dedicated private store; its parent directory must already exist."
  def open(root) when is_binary(root) do
    with {:ok, root} <- StoreDisk.open(root) do
      {:ok, %__MODULE__{root: root, before_write: fn _stage -> :ok end}}
    end
  end

  @doc "Starts an unsaved project with an opaque ID and local name and notes."
  def new(%Project{} = project, name, notes \\ "") do
    with {:ok, snapshot} <- snapshot(project, name, notes) do
      {:ok, %Draft{id: StoreDisk.id(), snapshot: snapshot}}
    end
  end

  @doc "Returns whether the entire draft differs from its last manual save."
  def dirty?(%Draft{} = draft), do: draft.snapshot !== draft.saved

  @doc "Replaces selected draft fields if the event is for the current in-memory revision."
  def edit(%Draft{} = draft, expected_revision, attrs) when is_map(attrs) do
    with :ok <- same(draft.revision, expected_revision),
         true <- Map.keys(attrs) -- [:project, :name, :notes] == [],
         %{project: project, name: name, notes: notes} <- Map.merge(draft.snapshot, attrs),
         {:ok, updated} <- snapshot(project, name, notes) do
      revision = if updated === draft.snapshot, do: draft.revision, else: draft.revision + 1
      {:ok, %{draft | snapshot: updated, revision: revision}}
    else
      false -> error(:invalid_input, "project", "Edit project, name or notes.")
      {:error, _} = failure -> failure
    end
  end

  @doc "Validates a portable project first, then saves it under a new local ID."
  def import(%__MODULE__{} = store, bytes, name, notes \\ "") do
    with {:ok, project} <- Project.decode(bytes),
         {:ok, draft} <- new(project, name, notes),
         do: save(store, draft)
  end

  @doc "Exports a draft to the portable format used by the offline CLI (without local notes)."
  def portable(%Draft{snapshot: %{project: project}}), do: Project.encode(project)

  @doc """
  Lists local names and revision numbers without parsing full checkpoints.
  An autosave revision is a candidate; recover_as/4 validates the actual contents.
  """
  def list(%__MODULE__{} = store), do: StoreDisk.list(store.root)

  @doc "Opens only the manually saved copy, without applying other files."
  def open_project(%__MODULE__{} = store, id) do
    StoreDisk.read(store.root, id, fn dir, generation, state ->
      with {:ok, snapshot} <- StoreDisk.load(dir, state.saved) do
        {:ok,
         %Draft{
           id: id,
           snapshot: snapshot,
           saved: snapshot,
           saved_revision: state.saved.revision,
           revision: state.revision,
           generation: generation,
           owner: store.root,
           pending_recovery: state.autosave != nil
         }}
      end
    end)
  end

  @doc "Reads the exact saved portable bytes and their verified SHA from one CAS generation."
  def saved_source(%__MODULE__{} = store, id) do
    StoreDisk.read(store.root, id, fn dir, generation, state ->
      with {:ok, snapshot, bytes, sha256} <- StoreDisk.load_with_bytes(dir, state.saved) do
        {:ok,
         %{
           project_id: id,
           revision: state.saved.revision,
           generation: generation,
           snapshot_sha256: sha256,
           bytes: bytes,
           project: snapshot.project,
           name: snapshot.name
         }}
      end
    end)
  end

  @doc "Reads the saved and recovery copies of a project from the same committed generation."
  def versions(%__MODULE__{} = store, id) do
    StoreDisk.read(store.root, id, fn dir, _generation, state ->
      with {:ok, saved} <- version(dir, state.saved),
           {:ok, autosave} <- version(dir, state.autosave),
           {:ok, backup} <- version(dir, state.backup) do
        {:ok, %{saved: saved, autosave: autosave, backup: backup}}
      end
    end)
  end

  defp version(_dir, nil), do: {:ok, nil}

  defp version(dir, ref) do
    case StoreDisk.load(dir, ref) do
      {:ok, snapshot} -> {:ok, %{revision: ref.revision, snapshot: snapshot}}
      # A missing blob can be caused by a concurrent publication. Let
      # StoreDisk retry that generation before the adapter offers recovery.
      {:error, %Error{code: :not_found}} = failure -> failure
      {:error, error} -> {:ok, %{revision: ref.revision, error: error}}
    end
  end

  @doc "Saves to a new local ID, leaving the source and its backup untouched."
  def save_as(%__MODULE__{} = store, %Draft{snapshot: snapshot}, name) do
    with {:ok, copy} <- new(snapshot.project, name, snapshot.notes),
         do: save(store, copy)
  end

  @doc "Saves a valid new revision, retaining the previous valid manual save as a backup."
  def save(%__MODULE__{} = store, %Draft{} = draft), do: persist(store, draft, :saved)

  @doc "Protects a committed edit locally without marking the draft manually saved."
  def autosave(%__MODULE__{} = store, %Draft{} = draft), do: persist(store, draft, :autosave)

  @doc "Validates the offered autosave revision and saves it with a fresh ID."
  def recover_as(%__MODULE__{} = store, id, revision, name) do
    copy_as(store, id, revision, name, :autosave)
  end

  @doc "Validates the offered backup revision and saves it with a fresh ID."
  def backup_as(%__MODULE__{} = store, id, revision, name) do
    copy_as(store, id, revision, name, :backup)
  end

  defp copy_as(store, id, revision, name, role) do
    with {:ok, snapshot} <-
           StoreDisk.read(store.root, id, fn dir, _generation, state ->
             with {:ok, ref} <- expect_revision(Map.fetch!(state, role), revision),
                  do: StoreDisk.load(dir, ref)
           end),
         {:ok, copy} <- new(snapshot.project, name, snapshot.notes),
         do: save(store, copy)
  end

  defp expect_revision(nil, _revision),
    do: error(:not_found, "revision", "This recovery copy is no longer available.")

  defp expect_revision(ref, revision) do
    with :ok <- same(ref.revision, revision), do: {:ok, ref}
  end

  defp persist(_store, %Draft{pending_recovery: true}, _role) do
    error(
      :recovery_pending,
      "revision",
      "A newer autosave exists. Recover it as a copy, or use Save As to keep editing the saved version."
    )
  end

  defp persist(store, draft, role) do
    with :ok <- owned_by(draft, store.root) do
      StoreDisk.update(store.root, draft.id, draft.generation, fn dir, generation, state ->
        persist_current(store, draft, dir, generation, state, role)
      end)
    end
  end

  defp persist_current(store, draft, dir, generation, state, :saved) do
    with :ok <- previous_valid(dir, state.saved) do
      cond do
        dirty?(draft) ->
          with {:ok, bytes} <- portable(draft),
               {:ok, next} <-
                 StoreDisk.publish(
                   dir,
                   generation,
                   state,
                   draft.snapshot,
                   bytes,
                   draft.revision,
                   fn state, ref ->
                     %{state | saved: ref, backup: state.saved, autosave: nil}
                   end,
                   store.before_write
                 ) do
            {:ok,
             %{
               draft
               | generation: next,
                 owner: store.root,
                 saved: draft.snapshot,
                 saved_revision: draft.revision,
                 autosaved_revision: nil
             }}
          end

        state.autosave != nil ->
          clear_autosave(store, draft, dir, generation, state)

        true ->
          {:ok, draft}
      end
    end
  end

  defp persist_current(store, draft, dir, generation, state, :autosave) do
    cond do
      not dirty?(draft) and state.autosave != nil ->
        clear_autosave(store, draft, dir, generation, state)

      not dirty?(draft) or draft.autosaved_revision == draft.revision ->
        {:ok, draft}

      true ->
        with {:ok, bytes} <- portable(draft),
             {:ok, next} <-
               StoreDisk.publish(
                 dir,
                 generation,
                 state,
                 draft.snapshot,
                 bytes,
                 draft.revision,
                 fn state, ref -> %{state | autosave: ref} end,
                 store.before_write
               ) do
          {:ok,
           %{draft | generation: next, owner: store.root, autosaved_revision: draft.revision}}
        end
    end
  end

  defp clear_autosave(store, draft, dir, generation, state) do
    with {:ok, next} <-
           StoreDisk.publish_state(
             dir,
             generation,
             state,
             %{state | autosave: nil, revision: draft.revision},
             store.before_write
           ) do
      # Nothing differs from the manual save. Keep the draft's in-memory
      # sequence for rejecting queued edit events until the next reopen.
      {:ok, %{draft | generation: next, autosaved_revision: nil}}
    end
  end

  defp previous_valid(_dir, nil), do: :ok

  defp previous_valid(dir, ref) do
    with {:ok, _saved} <- StoreDisk.load(dir, ref), do: :ok
  end

  defp owned_by(%Draft{owner: nil}, _root), do: :ok
  defp owned_by(%Draft{owner: owner}, root), do: same(owner, root)

  defp same(left, right) when left === right, do: :ok

  defp same(_, _),
    do: error(:conflict, "revision", "Project changed. Reopen it before saving.")

  defp snapshot(%Project{} = project, name, notes) do
    with :ok <- StoreDisk.validate_metadata(name, notes) do
      {:ok, %{project: project, name: name, notes: notes}}
    end
  end

  defp snapshot(_project, _name, _notes),
    do: error(:invalid_input, "project", "Capture or import a portable project first.")

  defp error(code, field, message),
    do: {:error, %Error{code: code, field: field, message: message}}
end
