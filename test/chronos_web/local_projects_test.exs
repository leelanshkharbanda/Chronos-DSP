defmodule ChronosWeb.LocalProjectsTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  alias Chronos.{Desktop, Project, SimServer}
  alias Chronos.Desktop.Session
  alias Chronos.Project.Store

  @port 41_763

  @tag :tmp_dir
  test "public workbench remains available but exposes no private project routes", %{tmp_dir: dir} do
    session = %{"desktop_instance" => "not-desktop", "project_root" => Path.join(dir, "projects")}
    assert html_response(get(build_conn(), "/"), 200) =~ "Chronos"
    refute File.exists?(session["project_root"])

    paths = [
      "/studio/projects",
      "/studio/projects/new",
      "/studio/projects/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "/studio/projects/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/bench",
      "/studio/projects/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/export?revision=1"
    ]

    for path <- paths do
      conn = Phoenix.ConnTest.init_test_session(build_conn(), session)
      assert response(get(conn, path), 404) == "Not found."
    end

    for path <- [
          "/studio/projects/import",
          "/studio/projects/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/recover"
        ] do
      conn = Phoenix.ConnTest.init_test_session(build_conn(), session)
      assert response(post(conn, path, %{}), 404) == "Not found."
    end
  end

  @tag :tmp_dir
  test "authorized desktop session imports and exports a portable copy, preserves unsupported work",
       %{tmp_dir: dir} do
    %{cookie: cookie, store: store} = launch(dir)
    assert response(get(local_conn(), "/studio/projects"), 403) =~ "Launch Chronos Studio"
    index = get(local_conn(cookie), "/studio/projects?project_root=#{dir}")
    assert html_response(index, 200) =~ "No local projects yet."
    assert get_resp_header(index, "cache-control") == ["no-store"]
    cookie = latest_cookie(index, cookie)
    project = project()
    file = Path.join(dir, "selected.json")
    {:ok, bytes} = Project.encode(project)
    File.write!(file, bytes)
    response = upload(cookie, index, file, "Bench study")
    location = redirected_to(response, 303)
    [_, _, _, id] = String.split(location, "/")
    assert id =~ ~r/\A[0-9a-f]{32}\z/
    cookie = latest_cookie(response, cookie)
    opened = get(local_conn(cookie), location)
    assert html_response(opened, 200) =~ "Bench study"

    assert {:ok, %{draft: %{saved_revision: 1}, case: item}} =
             ChronosWeb.LocalProjects.load(%{"project_id" => id}, %{
               Session.key() => Session.config().instance
             })

    assert item.id == project.active_variant
    assert item.settings.tick == 7

    exported = get(local_conn(cookie), location <> "/export?revision=1")
    assert {:ok, ^project} = Project.decode(response(exported, 200))
    assert [disposition] = get_resp_header(exported, "content-disposition")
    assert disposition =~ "attachment; filename=\"chronos-"
    assert disposition =~ id

    File.write!(file, bytes |> Jason.decode!() |> Map.put("version", 999) |> Jason.encode!())
    bad = upload(latest_cookie(opened, cookie), opened, file, "Unsupported draft")
    assert html_response(bad, 422) =~ "version"
    assert {:ok, [%{name: "Bench study", id: ^id, saved_revision: 1}]} = Store.list(store)
    assert {:ok, original} = Store.open_project(store, id)
    assert original.snapshot.project == project
  end

  @tag :tmp_dir
  test "all projects lists an unavailable entry without hiding a compatible project", %{
    tmp_dir: dir
  } do
    %{cookie: cookie, store: store} = launch(dir)
    assert {:ok, draft} = Store.new(project(), "Compatible study")
    assert {:ok, _} = Store.save(store, draft)

    id = String.duplicate("a", 32)
    unavailable = Path.join(store.root, id)
    File.mkdir!(unavailable)
    File.chmod!(unavailable, 0o700)
    manifest = Path.join(unavailable, "1.commit")
    File.write!(manifest, Jason.encode!(%{version: 2}))
    File.chmod!(manifest, 0o600)

    body = html_response(get(local_conn(cookie), "/studio/projects?view=all"), 200)
    assert body =~ "Unavailable project"
    assert body =~ "This local format is unsupported"
    assert body =~ ~s(aria-label="Open Compatible study")
    refute body =~ "/studio/projects/#{id}"
  end

  @tag :tmp_dir
  test "review compares autosaved and saved versions, then recovers an independent ID",
       %{tmp_dir: dir} do
    %{cookie: cookie, store: store} = launch(dir)
    assert {:ok, draft} = Store.new(project(), "Original study", "manual note")
    assert {:ok, original} = Store.save(store, draft)

    assert {:ok, dirty} =
             Store.edit(original, original.revision, %{notes: "unsubmitted autosave note"})

    assert {:ok, auto} = Store.autosave(store, dirty)

    for {filter, heading} <- [{"all", "All projects"}, {"recover", "Interrupted drafts"}] do
      ledger = get(local_conn(cookie), "/studio/projects?view=#{filter}")
      assert html_response(ledger, 200) =~ heading
      assert ledger.resp_body =~ "Original study"
    end

    location = "/studio/projects/#{original.id}"
    opened = get(local_conn(cookie), location)
    body = html_response(opened, 200)
    assert body =~ "Manual save · revision 1"
    assert body =~ "Newest autosave · revision 2"
    assert body =~ "manual note"
    assert body =~ "unsubmitted autosave note"
    assert body =~ "Recover as copy"
    assert body =~ "Only the project name or notes changed."
    cookie = latest_cookie(opened, cookie)

    assert response(get(local_conn(cookie), location <> "/export?revision=1"), 200) =~
             "\"baseline\""

    assert html_response(get(local_conn(cookie), location <> "/export?revision=2"), 409) =~
             "saved revision changed"

    params = %{"_csrf_token" => csrf(opened), "source" => "autosave", "name" => "Recovered study"}

    stale =
      cookie
      |> local_conn()
      |> put_req_header("origin", Desktop.origin(@port))
      |> post(location <> "/recover", Map.put(params, "revision", "1"))

    assert html_response(stale, 409) =~ "Project changed"

    copied =
      cookie
      |> local_conn()
      |> put_req_header("origin", Desktop.origin(@port))
      |> post(
        location <> "/recover",
        Map.put(params, "revision", Integer.to_string(auto.revision))
      )

    copied_path = redirected_to(copied, 303)
    copy_id = Path.basename(copied_path)
    refute copy_id == original.id
    assert {:ok, copy} = Store.open_project(store, copy_id)
    assert copy.snapshot.notes == "unsubmitted autosave note"
    assert copy.saved_revision == 1
    assert {:ok, still_original} = Store.open_project(store, original.id)
    assert still_original.snapshot.notes == "manual note"
    assert still_original.pending_recovery
  end

  @tag :tmp_dir
  test "recovery compares captured receiver coordinates and cable loss at the stored tick", %{
    tmp_dir: dir
  } do
    %{cookie: cookie, store: store} = launch(dir)
    original_project = project()
    assert {:ok, draft} = Store.new(original_project, "Two checkpoints")
    assert {:ok, saved} = Store.save(store, draft)
    {:ok, pid} = Project.open_session(original_project)
    {:ok, world, _bounds} = SimServer.get_world(pid)

    receiver =
      Enum.find_value(world.nodes, fn {_id, node} -> if to_string(node.id) == "rx1", do: node end)

    moved = Chronos.World.add_node(world, %{receiver | pos: {1.25, 2.5, 1.0}})
    assert :ok = SimServer.update_world(pid, moved)
    assert :ok = SimServer.set_cable_loss_db(pid, 3.5)
    assert {:ok, recent_case} = Project.capture(pid, "working")
    Project.close_session(pid)

    assert {:ok, edited_project} =
             Project.new(original_project.baseline, [recent_case], "working")

    assert {:ok, changed} = Store.edit(saved, saved.revision, %{project: edited_project})
    assert {:ok, _} = Store.autosave(store, changed)

    opened = get(local_conn(cookie), "/studio/projects/#{saved.id}")
    assert html_response(opened, 200) =~ "Changed inputs for the selected case"
    assert opened.resp_body =~ "RX rx1 position (x, y, z)"
    assert opened.resp_body =~ "(1.25, 2.5, 1.0) m"
    assert opened.resp_body =~ "Cable loss"
    assert opened.resp_body =~ "3.5 dB"
    refute opened.resp_body =~ "Only the project name or notes changed"
  end

  @tag :tmp_dir
  test "private typed v1 bench edits, undoes, saves and reopens an exact selected case", %{
    tmp_dir: dir
  } do
    %{cookie: cookie, store: store} = launch(dir)
    fixture = Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)
    assert {:ok, project} = Project.read(fixture)
    assert {:ok, expected} = Project.render(project, "concrete-wall")
    assert {:ok, draft} = Store.new(project, "Typed wall experiment")
    assert {:ok, saved} = Store.save(store, draft)
    path = "/studio/projects/#{saved.id}/bench"

    entry = get(local_conn(cookie), "/studio")
    assert html_response(entry, 200) =~ ~s(href="/studio/projects")
    cookie = latest_cookie(entry, cookie)

    {:ok, view, _html} =
      live(local_conn(cookie), path <> "?model_version=chronos-propagation-2&tick=42")

    assert has_element?(view, "#local-project .project-panel-head")
    refute has_element?(view, "#share-url")
    refute has_element?(view, ~s(button[phx-click="revert_to_saved"]))
    assert assigns(view).frame == expected.frame
    assert assigns(view).run_state.model_version == Chronos.Channel.Version.legacy()
    refute assigns(view).running

    render_click(view, "pin_baseline")
    render_click(view, "add_wall")
    assert length(assigns(view).frame.walls) == 2
    render_click(view, "bench_compare")
    assert has_element?(view, "#bench-comparison-title")
    refute has_element?(view, ~s(button[phx-click="bench_open_case"]))
    render_click(view, "bench_close_compare")
    assert length(assigns(view).frame.walls) == 2
    assert assigns(view).frame.model_version == Chronos.Channel.Version.legacy()
    render_click(view, "undo")
    assert assigns(view).frame == expected.frame

    assert {:ok, {settings, _checkpoint, _receiver, observed}} =
             SimServer.capture_project(assigns(view).sim, "rx1")

    assert settings.model_version == Chronos.Channel.Version.legacy()
    assert observed.samples == expected.samples

    render_change(view, "set_tx_power", %{"value" => "14"})
    assert assigns(view).run_state.model_version == Chronos.Channel.Version.legacy()
    render_change(view, "set_tx_power", %{"value" => "10"})
    assert assigns(view).frame == expected.frame

    render_submit(element(view, "#local-project form[phx-submit=save]"), %{
      name: "Typed wall experiment",
      notes: "v1 checked"
    })

    assert {:ok, persisted} = Store.open_project(store, saved.id)
    assert persisted.snapshot.notes == "v1 checked"
    assert {:ok, reopened} = Project.render(persisted.snapshot.project, "concrete-wall")
    assert reopened.samples == expected.samples

    assert Enum.map(reopened.frame.paths, & &1.doppler_hz) ==
             Enum.map(expected.frame.paths, & &1.doppler_hz)
  end

  @tag :tmp_dir
  test "an authored blank bench keeps valid edits, calibrated imagery and the next ten ticks", %{
    tmp_dir: dir
  } do
    %{cookie: cookie, store: store} = launch(dir)
    {:ok, view, _html} = live(local_conn(cookie), "/studio/projects/new?world=blank")
    initial = assigns(view).frame
    assert initial.tick == 0
    assert initial.nodes == []
    assert initial.walls == []
    refute assigns(view).running

    add_radio = fn type, x ->
      render_submit(element(view, "#world-add-radio"), %{
        "edit" => "add_radio",
        "type" => type,
        "x" => x,
        "y" => "0",
        "z" => "0"
      })
    end

    add_radio.("tx", "0")
    add_radio.("rx", "2")
    clear_path = assigns(view).frame
    assert clear_path.tick == 0
    assert Enum.map(clear_path.paths, & &1.kind) == ["los"]

    wall = %{
      "edit" => "add_wall",
      "ax" => "0.7",
      "ay" => "-0.5",
      "bx" => "0.7",
      "by" => "0.5",
      "bottom" => "-0.5",
      "top" => "0.5",
      "material" => "concrete"
    }

    render_submit(element(view, "#world-add-wall"), wall)
    obstructed = assigns(view).frame
    assert obstructed.tick == 0

    assert [%{vertices: [[0.7, -0.5, -0.5], [0.7, 0.5, -0.5], [0.7, 0.5, 0.5], [0.7, -0.5, 0.5]]}] =
             obstructed.walls

    refute Enum.any?(obstructed.paths, &(&1.kind == "los"))
    assert Enum.any?(obstructed.paths, &(&1.kind == "transmission"))

    render_submit(element(view, "#world-add-wall"), %{wall | "by" => "-0.5"})
    assert has_element?(view, "#world-edit-error", "0.25 m apart")
    assert assigns(view).frame === obstructed

    render_click(view, "undo")
    assert assigns(view).frame === clear_path
    render_click(view, "view_mode", %{"mode" => "top_down"})
    render_click(view, "redo")
    assert assigns(view).frame === obstructed
    assert assigns(view).view_mode == "top_down"

    render_change(element(view, "#world-edit-select"), %{"selection" => "radio:rx1"})
    bad = %{"edit" => "move_radio", "entity_id" => "rx1", "x" => "6", "y" => "0", "z" => "0"}
    render_submit(element(view, "#world-edit-node"), bad)
    assert assigns(view).frame === obstructed
    assert has_element?(view, "#world-edit-error", "between −5 and +5 m")

    png = calibration_png()
    render_hook(view, "floor_reference", png)
    assert has_element?(view, "#world-floor-active")
    assert assigns(view).floor_reference.bounds == %{min: {-1.0, -2.0}, max: {3.0, 0.0}}
    assert assigns(view).frame === obstructed

    for malformed <- [
          %{png | "pixel_b" => [0, 0]},
          %{png | "image" => "https://example.invalid/floor.png"},
          %{png | "mime" => "image/svg+xml"}
        ] do
      render_hook(view, "floor_reference", malformed)
      assert has_element?(view, "#world-floor-error")
      assert assigns(view).floor_reference.document === png
    end

    route_params = %{
      "edit" => "waypoints",
      "entity_id" => "rx1",
      "waypoints" => "10, 3, 0, 0\n20, 3, 1, 0"
    }

    render_submit(element(view, "#world-waypoints"), route_params)
    assert assigns(view).frame.tick == 0

    for _ <- 1..3, do: render_click(view, "step")
    pid = assigns(view).sim

    assert {:ok, {settings, checkpoint, receiver, observed}} =
             SimServer.capture_project(pid, "rx1")

    assert settings.tick == 3
    assert checkpoint.world.nodes["rx1"].pos == {2.3, 0.0, 0.0}
    assert checkpoint.world.nodes["rx1"].vel == {1.0, 0.0, 0.0}
    assert checkpoint.initial_world.nodes == %{}
    assert {:ok, copy} = SimServer.start_project(settings, checkpoint, receiver)
    on_exit(fn -> Project.close_session(copy) end)

    render_click(element(view, "#local-project button[phx-click=new_variant]"))

    render_submit(element(view, "#local-project form[phx-submit=save]"), %{
      name: "Authored from nothing",
      notes: "Concrete wall and measured floor"
    })

    assert {:ok, [%{id: id}]} = Store.list(store)
    assert {:ok, persisted} = Store.open_project(store, id)
    project = persisted.snapshot.project
    assert {:ok, item} = Project.case_for(project, nil)
    assert item.checkpoint === checkpoint
    assert {:ok, reopened_view, _html} = live(local_conn(cookie), "/studio/projects/#{id}/bench")
    assert assigns(reopened_view).floor_reference.document === png
    assert assigns(reopened_view).frame === observed.frame
    assert {:ok, replay} = Project.open_session(project)
    on_exit(fn -> Project.close_session(replay) end)

    for tick <- 3..13 do
      assert {:ok, original} = Project.observe(copy, tick)
      assert {:ok, ^original} = Project.observe(replay, tick)
      assert SimServer.get_world(copy) === SimServer.get_world(replay)
    end
  end

  defp calibration_png do
    chunk = fn type, value ->
      block = type <> value
      <<byte_size(value)::32, block::binary, :erlang.crc32(block)::32>>
    end

    png =
      <<137, 80, 78, 71, 13, 10, 26, 10>> <>
        chunk.("IHDR", <<2::32, 1::32, 8, 2, 0, 0, 0>>) <>
        chunk.("IDAT", :zlib.compress(<<0, 0, 0, 0, 255, 255, 255>>)) <> chunk.("IEND", <<>>)

    %{
      "mime" => "image/png",
      "image" => Base.encode64(png),
      "pixel_a" => [0, 0],
      "pixel_b" => [1, 0],
      "distance_m" => 2,
      "anchor_m" => [-1, 0]
    }
  end

  defp launch(dir) do
    root = Path.join(dir, "projects")
    instance = Session.nonce()
    secret = String.duplicate("private-test-launch-key", 4)
    previous = Application.get_env(:chronos, :desktop)

    Application.put_env(:chronos, :desktop, %{
      secret: secret,
      instance: instance,
      port: @port,
      project_root: root
    })

    on_exit(fn ->
      if previous,
        do: Application.put_env(:chronos, :desktop, previous),
        else: Application.delete_env(:chronos, :desktop)
    end)

    start_supervised!({Session, []})
    assert {:ok, store} = Store.open(root)

    headers =
      local_conn()
      |> put_req_header("origin", Desktop.origin(@port))
      |> put_req_header("content-type", "text/plain")

    grant = Session.issue(secret, instance)
    authorized = post(headers, "/desktop/session", grant)
    assert response(authorized, 204) == ""
    %{cookie: latest_cookie(authorized, nil), store: store}
  end

  defp local_conn(cookie \\ nil) do
    conn = %{build_conn() | host: "127.0.0.1", port: @port, remote_ip: {127, 0, 0, 1}}
    if cookie, do: put_req_header(conn, "cookie", cookie), else: conn
  end

  defp latest_cookie(conn, fallback) do
    case get_resp_header(conn, "set-cookie") do
      [cookie | _] -> cookie |> String.split(";", parts: 2) |> hd()
      [] -> fallback
    end
  end

  defp csrf(conn) do
    [token | _] =
      Floki.attribute(Floki.parse_document!(conn.resp_body), "meta[name=csrf-token]", "content")

    token
  end

  defp upload(cookie, index, path, name) do
    boundary = "chronos-fixture"
    fields = [{"_csrf_token", csrf(index)}, {"name", name}]

    parts =
      Enum.map(fields, fn {key, value} ->
        "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{key}\"\r\n\r\n#{value}\r\n"
      end)

    body =
      IO.iodata_to_binary([
        parts,
        "--#{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"selected.json\"\r\n",
        "Content-Type: application/json\r\n\r\n",
        File.read!(path),
        "\r\n--#{boundary}--\r\n"
      ])

    cookie
    |> local_conn()
    |> put_req_header("origin", Desktop.origin(@port))
    |> put_req_header("content-type", "multipart/form-data; boundary=#{boundary}")
    |> post("/studio/projects/import", body)
  end

  defp project do
    {:ok, pid} = SimServer.start_link(scenario: "open_field", seed: 1)
    assert {:ok, _observation} = Project.observe(pid, 7)
    assert {:ok, item} = Project.capture(pid, "baseline")
    Project.close_session(pid)
    assert {:ok, project} = Project.new(item, [%{item | id: "working"}], "working")
    project
  end
end
