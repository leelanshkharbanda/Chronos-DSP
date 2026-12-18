defmodule Chronos.ProjectStoreTest do
  use ExUnit.Case, async: true

  alias Chronos.Project
  alias Chronos.Project.{Error, Store}

  @moduletag :tmp_dir
  @example Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)

  setup %{tmp_dir: tmp} do
    root = Path.join(tmp, "projects")
    {:ok, store} = Store.open(root)
    bytes = File.read!(@example)
    {:ok, project} = Project.decode(bytes)
    %{store: store, root: root, project: project, bytes: bytes}
  end

  test "manual save and Save As preserve notes and case; includes settings and geometry in dirty state",
       %{store: store, root: root, project: project} do
    assert {:ok, original} = Store.new(project, "Walls", "Run at tick 7.")
    assert Store.dirty?(original)
    assert {:ok, saved} = Store.save(store, original)
    refute Store.dirty?(saved)
    assert saved.revision == 1

    assert {:ok, reopened_store} = Store.open(root)
    assert {:ok, reopened} = Store.open_project(reopened_store, saved.id)
    assert reopened.snapshot.notes == "Run at tick 7."
    assert reopened.snapshot.project === project
    refute Store.dirty?(reopened)

    assert {:ok, unchanged} = Store.edit(reopened, 1, %{name: "Walls"})
    assert unchanged === reopened
    assert {:ok, ^unchanged} = Store.save(reopened_store, unchanged)

    settings = put_in(project.baseline.settings.tx_power, 21)
    assert {:ok, edited} = Store.edit(reopened, 1, %{project: settings})
    assert Store.dirty?(edited)
    assert edited.revision == 2
    assert {:error, %Error{code: :conflict}} = Store.edit(edited, 1, %{notes: "stale edit"})

    geometry =
      put_in(project.variants, [%{hd(project.variants) | checkpoint: project.baseline.checkpoint}])

    assert {:ok, edited_geometry} = Store.edit(reopened, 1, %{project: geometry})
    assert Store.dirty?(edited_geometry)

    assert {:ok, reverted} = Store.edit(edited, 2, %{project: project})
    assert reverted.revision == 3
    refute Store.dirty?(reverted)

    assert {:ok, copied} = Store.save_as(reopened_store, edited, "Power trial")
    refute Store.dirty?(copied)
    assert copied.id != saved.id
    assert copied.revision == 1

    assert {:ok, %{snapshot: %{name: "Power trial", project: ^settings}}} =
             Store.open_project(reopened_store, copied.id)

    assert {:ok, ^reopened} = Store.open_project(reopened_store, saved.id)
  end

  test "portable import rejects invalid, future and unsupported older versions without writes",
       %{store: store, root: root, bytes: bytes} do
    assert {:ok, original} = Store.import(store, bytes, "Receiver study", "private")
    before = files(root)
    assert {:error, %Error{code: :invalid_input}} = Store.import(store, "{bad", "Broken")

    for version <- [0, 2] do
      future = bytes |> Jason.decode!() |> Map.put("version", version) |> Jason.encode!()

      assert {:error, %Error{code: :incompatible_version, field: "version"}} =
               Store.import(store, future, "Unsupported")
    end

    assert files(root) === before
    assert {:ok, ^original} = Store.open_project(store, original.id)
  end

  test "write, manifest and publication failures leave the preceding committed files byte-for-byte",
       %{store: store, root: root, project: project} do
    assert {:ok, draft} = Store.new(project, "Last good copy")
    assert {:ok, saved} = Store.save(store, draft)
    assert {:ok, edited} = Store.edit(saved, 1, %{notes: "Uncommitted"})
    before = files(root)

    for stage <- [:snapshot, :manifest, :publish] do
      failing = %{
        store
        | before_write: fn phase -> if phase == stage, do: {:error, :enospc}, else: :ok end
      }

      assert {:error, %Error{code: :write_failed, message: message}} = Store.save(failing, edited)
      assert message =~ "Not enough disk space"
      assert {:ok, reopened} = Store.open(root)
      assert {:ok, ^saved} = Store.open_project(reopened, saved.id)
      assert files(root) === before
    end

    assert {:ok, newer} = Store.save(store, edited)
    assert {:ok, ^newer} = Store.open_project(store, saved.id)
    assert {:error, %Error{code: :conflict}} = Store.save(store, edited)
  end

  test "IDs are not paths and symlinks are not local projects", %{store: store, root: root} do
    assert {:error, %Error{code: :invalid_input}} = Store.open("relative/projects")
    assert {:error, %Error{code: :invalid_input}} = Store.open_project(store, "../../other")

    if match?({:unix, _}, :os.type()) do
      id = String.duplicate("b", 32)
      assert :ok = File.ln_s(root, Path.join(root, id))
      assert {:error, %Error{code: :invalid_input}} = Store.open_project(store, id)
      assert {:ok, %File.Stat{mode: mode}} = File.stat(root)
      assert Bitwise.band(mode, 0o777) == 0o700
    end
  end

  defp files(root) do
    for path <- Path.wildcard(Path.join(root, "*/*")), File.regular?(path), into: %{} do
      {Path.relative_to(path, root), File.read!(path)}
    end
  end
end
