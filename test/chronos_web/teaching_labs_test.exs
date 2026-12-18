defmodule ChronosWeb.TeachingLabsTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  alias Chronos.TeachingLabs

  test "the Studio links to every real saved lab and preserves the original wall guide", %{
    conn: conn
  } do
    start = conn |> get("/studio") |> html_response(200)
    assert start =~ ~s(id="open-saved-labs")
    assert start =~ ~s(href="/studio/labs/one-wall")

    shelf = conn |> get("/studio/labs") |> html_response(200)

    for lab <- TeachingLabs.catalogue()["labs"] do
      assert shelf =~ ~s(href="/studio/labs/#{lab["id"]}")
      assert shelf =~ lab["title"]
      opened = conn |> get("/studio/labs/" <> lab["id"]) |> html_response(200)
      assert opened =~ ~s(id="teaching-lab-selection")
      assert opened =~ lab["title"]
    end

    {:ok, view, _} = live(conn, "/studio/labs/one-wall")
    assert has_element?(view, "#wall-lab-guide")
  end

  test "opens the exact geometry, changes named cases, and keeps source evidence separate", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/studio/labs/interference?view=center")
    assert has_element?(view, "#teaching-lab-selection", "receiver center")
    assert has_element?(view, "#teaching-lab-policy", "independent")
    assert has_element?(view, "#teaching-lab-policy", "raw geometry preview")
    assert has_element?(view, "#teaching-lab-readings", "SINR")
    assert has_element?(view, "#teaching-lab-readings li", "tx-west → center")

    assert has_element?(
             view,
             ~s(#teaching-lab-guide a[href="/studio/labs/interference?view=desk"])
           )

    assert assigns(view).frame.tick == 7
    assert assigns(view).frame.metrics.rx_id == "center"
    refute assigns(view).running

    {:ok, desk, _} = live(conn, "/studio/labs/interference?view=desk")
    assert has_element?(desk, "#teaching-lab-selection", "receiver desk")
    assert has_element?(desk, "#teaching-lab-policy", "independent")
    assert has_element?(desk, "#teaching-lab-offline code", "--receiver desk")
    assert assigns(desk).frame.metrics.rx_id == "desk"
    frame = assigns(desk).frame

    render_click(element(desk, "#teaching-guide-toggle"))
    assert has_element?(desk, "#teaching-lab-guide[hidden]")
    assert has_element?(desk, ".teaching-lab-preview", "Live raw preview")
    assert assigns(desk).frame == frame
    render_click(element(desk, "#teaching-guide-toggle"))
    assert has_element?(desk, "#teaching-lab-guide:not([hidden])")

    {:ok, late, _} = live(conn, "/studio/labs/timing?view=late")
    assert has_element?(late, "#teaching-lab-receiver-status", "No BER: no training energy")
    assert has_element?(late, "#teaching-lab-readings", "336")
  end

  test "downloads named immutable files, data and replay metadata even without a project session",
       %{conn: conn} do
    project = get(conn, "/studio/labs/files/cochannel")
    assert [_] = get_resp_header(project, "content-disposition")
    assert {:ok, %{bytes: bytes}} = TeachingLabs.asset("cochannel")
    assert response(project, 200) == bytes

    result = get(conn, "/studio/labs/interference/replay/desk/json")

    assert [%{"receiver_id" => "desk", "metrics" => %{"sinr_db" => sinr}}] =
             result |> response(200) |> Jason.decode!() |> Map.fetch!("observations")

    assert_in_delta sinr, 13.9795, 1.0e-4

    samples = get(conn, "/studio/labs/timing/replay/late/samples-csv")
    assert length(String.split(response(samples, 200), "\r\n", trim: true)) == 337

    manifest = get(conn, "/studio/labs/manifest")
    assert Jason.decode!(response(manifest, 200)) == TeachingLabs.catalogue()
    assert conn |> get("/studio/labs/files/mix.exs") |> response(404) =~ "No such lab input"

    assert conn |> get("/studio/labs/timing/replay/not-registered/json") |> response(404) =~
             "No such lab replay"
  end
end
