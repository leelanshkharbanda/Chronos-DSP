defmodule ChronosWeb.LocalProjectsTest do
  use ChronosWeb.ConnCase, async: false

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
  test "review compares autosaved and saved versions, then recovers an independent ID",
       %{tmp_dir: dir} do
    %{cookie: cookie, store: store} = launch(dir)
    assert {:ok, draft} = Store.new(project(), "Original study", "manual note")
    assert {:ok, original} = Store.save(store, draft)

    assert {:ok, dirty} =
             Store.edit(original, original.revision, %{notes: "unsubmitted autosave note"})

    assert {:ok, auto} = Store.autosave(store, dirty)

    location = "/studio/projects/#{original.id}"
    opened = get(local_conn(cookie), location)
    body = html_response(opened, 200)
    assert body =~ "Manual save · revision 1"
    assert body =~ "Newest autosave · revision 2"
    assert body =~ "manual note"
    assert body =~ "unsubmitted autosave note"
    assert body =~ "Recover as copy"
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
