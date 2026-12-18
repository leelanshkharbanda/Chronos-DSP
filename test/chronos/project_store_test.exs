defmodule Chronos.ProjectStoreTest do
  use ExUnit.Case, async: true

  alias Chronos.{Project, SimServer, World}
  alias Chronos.Project.{Error, Store}

  @worker Path.expand("../support/project_store/worker.exs", __DIR__)
  @example Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "chronos-project-test-" <> Base.encode16(:crypto.strong_rand_bytes(8))
      )

    File.mkdir!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    root = Path.join(tmp, "projects")
    {:ok, store} = Store.open(root)
    bytes = File.read!(@example)
    {:ok, project} = Project.decode(bytes)
    %{store: store, root: root, tmp: tmp, project: project, bytes: bytes}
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

    malformed_v2 = bytes |> Jason.decode!() |> Map.put("version", 2) |> Jason.encode!()

    assert {:error, %Error{code: :invalid_input, field: "version"}} =
             Store.import(store, malformed_v2, "No RF case")

    for version <- [0, 3] do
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

  test "manual and autosaved copies stay independent after abrupt VM exit", context do
    %{root: root, store: store, bytes: bytes} = context
    assert {:ok, original} = Store.import(store, bytes, "Receiver study", "Saved")
    prior_files = files(root)
    assert {_, 37} = run_worker(["interrupt", root, original.id])

    assert {probe, 0} = run_worker(["probe", root, original.id])

    assert %{
             "saved_notes" => "Saved",
             "entry" => %{
               "name" => "Receiver study",
               "saved_revision" => 1,
               "autosave_revision" => 2
             }
           } = Jason.decode!(probe)

    assert {:ok, reopened} = Store.open(root)
    assert {:ok, saved} = Store.open_project(reopened, original.id)
    refute Store.dirty?(saved)
    assert saved.snapshot === original.snapshot
    assert {:error, %Error{code: :recovery_pending}} = Store.save(reopened, saved)

    assert {:error, %Error{code: :conflict}} =
             Store.recover_as(reopened, original.id, 1, "Outdated offer")

    source_files = files(Path.join(root, original.id), "*")
    failing = %{reopened | before_write: fn _ -> {:error, :enospc} end}

    assert {:error, %Error{code: :write_failed}} =
             Store.recover_as(failing, original.id, 2, "Interrupted copy")

    assert files(Path.join(root, original.id), "*") === source_files

    assert {:ok, copy} = Store.recover_as(reopened, original.id, 2, "Recovered")
    assert copy.id != original.id
    assert {:ok, reopened_copy} = Store.open_project(reopened, copy.id)
    assert reopened_copy.snapshot.name == "Recovered"
    assert reopened_copy.snapshot.notes == "Not published"
    assert reopened_copy.snapshot.project.active_variant == "concrete-wall"
    assert files(Path.join(root, original.id), "*") === source_files

    for {path, content} <- prior_files do
      assert File.read!(Path.join(root, path)) === content
    end
  end

  test "autosave protects a previously unnamed-on-disk draft; manual saves rotate one backup",
       %{root: root, store: store, project: project} do
    assert {:ok, draft} = Store.new(project, "New study")
    assert {:ok, autosaved} = Store.autosave(store, draft)
    assert Store.dirty?(autosaved)
    assert {:ok, ^autosaved} = Store.autosave(store, autosaved)

    assert {:ok, restarted} = Store.open(root)
    assert {:error, %Error{code: :not_found}} = Store.open_project(restarted, draft.id)

    assert {:ok, [%{status: :unsaved, saved_revision: nil, autosave_revision: 1}]} =
             Store.list(restarted)

    assert {:ok, saved} = Store.save(store, autosaved)
    refute Store.dirty?(saved)
    assert {:ok, edit} = Store.edit(saved, 1, %{notes: "Second"})
    assert {:ok, second} = Store.save(store, edit)
    assert {:ok, edit} = Store.edit(second, 2, %{notes: "Third"})
    assert {:ok, third} = Store.save(store, edit)
    assert {:ok, ^third} = Store.save(store, third)

    assert {:ok,
            [%{status: :saved, saved_revision: 3, autosave_revision: nil, backup_revision: 2}]} =
             Store.list(restarted)

    assert {:error, %Error{code: :conflict}} = Store.backup_as(store, draft.id, 1, "Old backup")
    assert {:ok, copy} = Store.backup_as(store, draft.id, 2, "Previous manual")
    assert copy.id != third.id
    assert {:ok, %{snapshot: %{notes: "Second"}}} = Store.open_project(store, copy.id)
    assert {:ok, %{snapshot: %{notes: "Third"}}} = Store.open_project(store, draft.id)
  end

  test "a revert to saved clears the obsolete draft, not the original",
       %{store: store, bytes: bytes} do
    assert {:ok, saved} = Store.import(store, bytes, "Study")
    assert {:ok, edit} = Store.edit(saved, 1, %{notes: "unsaved"})
    assert {:ok, auto} = Store.autosave(store, edit)
    assert {:ok, undo} = Store.edit(auto, 2, %{notes: ""})
    refute Store.dirty?(undo)
    assert {:ok, _undo} = Store.autosave(store, undo)
    assert {:ok, [%{saved_revision: 1, autosave_revision: nil}]} = Store.list(store)
    assert {:ok, %Store.Draft{revision: 3} = reopened} = Store.open_project(store, saved.id)
    assert reopened.snapshot === saved.snapshot

    assert {:ok, fresh} = Store.edit(reopened, 3, %{notes: "Different autosave"})
    assert {:ok, _auto} = Store.autosave(store, fresh)
    assert {:error, %Error{code: :conflict}} = Store.recover_as(store, saved.id, 2, "Old offer")
    assert {:ok, copy} = Store.recover_as(store, saved.id, 4, "New offer")
    assert copy.snapshot.notes == "Different autosave"
  end

  test "two independent VMs race publication for the same generation; exactly one wins",
       %{store: store, root: root, tmp: tmp, bytes: bytes} do
    assert {:ok, original} = Store.import(store, bytes, "One winner", "Original")
    release = Path.join(tmp, "release")
    ready = fn index -> Path.join(tmp, "ready-#{index}") end

    children =
      for index <- [1, 2] do
        Task.async(fn ->
          {reply, status} =
            run_worker(["race", root, original.id, "VM #{index}", ready.(index), release])

          {index, String.trim(reply), status}
        end)
      end

    assert await_files([ready.(1), ready.(2)])
    assert :ok = File.write(release, "go")
    results = Enum.map(children, &Task.await(&1, 10_000))

    assert [{winner, "saved", 0}] = Enum.filter(results, &match?({_, "saved", 0}, &1))
    assert [{_, "conflict", 0}] = Enum.filter(results, &match?({_, "conflict", 0}, &1))

    assert {:ok, %{revision: 2, snapshot: %{notes: notes}}} =
             Store.open_project(store, original.id)

    assert notes == "VM #{winner}"
    assert {:ok, backup} = Store.backup_as(store, original.id, 1, "Backup of winner")
    assert backup.snapshot.notes == "Original"
  end

  test "reopening a saved moving edit preserves the selected case and next ten full frames",
       %{store: store, root: root} do
    assert {:ok, source} = SimServer.start_link(scenario: "orbit", tick: 7)
    assert {:ok, baseline} = Project.capture(source, "baseline")
    assert {:ok, world, _bounds} = SimServer.get_world(source)
    assert {:ok, edited} = World.remove_wall(world, world.walls |> Map.keys() |> hd())
    assert :ok = SimServer.update_world(source, edited, keep_bounds: true)
    assert :ok = SimServer.set_tx_power(source, 22)
    assert {:ok, selected} = Project.capture(source, "moving-wall-edit")
    assert {:ok, project} = Project.new(baseline, [selected], selected.id)
    assert {:ok, draft} = Store.new(project, "Moving Orbit")
    assert {:ok, saved} = Store.save(store, draft)

    assert {:ok, restarted} = Store.open(root)
    assert {:ok, reopened} = Store.open_project(restarted, saved.id)
    assert {:ok, ^selected} = Project.case_for(reopened.snapshot.project, nil)
    assert {:ok, session} = Project.open_session(reopened.snapshot.project)

    for tick <- 7..17 do
      assert {:ok, observation} = Project.observe(source, tick)
      assert {:ok, ^observation} = Project.observe(session, tick)
      assert SimServer.get_world(source) === SimServer.get_world(session)
    end

    Project.close_session(source)
    Project.close_session(session)
  end

  test "an unknown local format cannot be replaced by a writer already holding a draft",
       %{store: store, root: root, bytes: bytes} do
    assert {:ok, saved} = Store.import(store, bytes, "From another Chronos")
    assert {:ok, edit} = Store.edit(saved, 1, %{notes: "Should not replace"})
    dir = Path.join(root, saved.id)
    future = Path.join(dir, "2.commit")
    File.write!(future, Jason.encode!(%{version: 2, new_field: "future"}))
    File.chmod!(future, 0o600)
    before = files(dir, "*")

    assert {:error, %Error{code: :incompatible_version, field: "local format"}} =
             Store.open_project(store, saved.id)

    assert {:error, %Error{code: :incompatible_version, field: "local format"}} =
             Store.save(store, edit)

    assert {:ok, [%{status: :unavailable, error: %Error{code: :incompatible_version}}]} =
             Store.list(store)

    assert files(dir, "*") === before
  end

  test "a reader in a fresh VM follows writes while snapshots are retired",
       %{store: store, root: root, tmp: tmp, bytes: bytes} do
    assert {:ok, original} = Store.import(store, bytes, "Reader's project", "1")
    ready = Path.join(tmp, "reader-ready")
    task = Task.async(fn -> run_worker(["read_loop", root, original.id, ready, "9"]) end)
    assert await_files([ready])

    Enum.reduce(2..9, original, fn revision, draft ->
      assert {:ok, edit} = Store.edit(draft, revision - 1, %{notes: Integer.to_string(revision)})
      assert {:ok, saved} = Store.save(store, edit)
      saved
    end)

    assert {"read final revision
", 0} = Task.await(task, 10_000)
  end

  test "saves and reopens a supported multi-megabyte study without any scene inputs",
       %{store: store, project: project, tmp: tmp} do
    [wall_case] = project.variants
    [wall] = Map.values(wall_case.checkpoint.world.walls)

    generated_walls =
      for w <- 1..16, into: %{wall.id => wall} do
        id = "synthetic-#{w}"

        vertices =
          for i <- 0..31 do
            angle = 2.0 * :math.pi() * i / 32.0
            {w + 20.0, :math.cos(angle), :math.sin(angle)}
          end

        {id, %{wall | id: id, vertices: vertices}}
      end

    wall_case = put_in(wall_case.checkpoint.world.walls, generated_walls)
    variants = for v <- 1..31, do: %{wall_case | id: "large-#{v}"}
    study = %{project | variants: variants, active_variant: "large-31"}
    assert {:ok, draft} = Store.new(study, "Dense study")
    assert {:ok, bytes} = Store.portable(draft)
    assert byte_size(bytes) > 2_000_000
    assert byte_size(bytes) < Project.max_bytes()

    assert {:ok, saved} = Store.save(store, draft)
    assert {:ok, reopened} = Store.open_project(store, saved.id)
    assert reopened.snapshot.project === study
    assert {:ok, ^bytes} = Store.portable(reopened)
    path = Path.join(tmp, "portable-export.chronos.json")
    File.write!(path, bytes)
    assert {:ok, ^study} = Project.read(path)
  end

  defp await_files(files) do
    Enum.any?(1..160, fn _ ->
      Process.sleep(25)
      Enum.all?(files, &File.exists?/1)
    end)
  end

  defp run_worker(args) do
    paths =
      for app <- [:chronos, :jason], do: Path.join(to_string(:code.lib_dir(app)), "ebin")

    path_args = Enum.flat_map(paths, &["-pa", &1])

    System.cmd(System.find_executable("elixir"), path_args ++ [@worker | args],
      env: [{"ERL_FLAGS", "+S 2:2"}],
      stderr_to_stdout: true
    )
  end

  defp files(root, pattern \\ "*/*") do
    for path <- Path.wildcard(Path.join(root, pattern)), File.regular?(path), into: %{} do
      {Path.relative_to(path, root), File.read!(path)}
    end
  end
end
