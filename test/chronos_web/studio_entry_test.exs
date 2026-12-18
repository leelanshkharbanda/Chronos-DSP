defmodule ChronosWeb.StudioEntryTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  test "opens the first-launch entry without mounting a simulation", %{conn: conn} do
    response = get(conn, "/studio")
    html = html_response(response, 200)

    assert Floki.find(
             Floki.parse_document!(html),
             "#start-wall-lab[href=\"/studio/labs/one-wall\"]"
           ) != []

    assert Floki.find(Floki.parse_document!(html), "#open-workbench[href=\"/\"]") != []
    refute html =~ "id=\"sim-canvas\""
  end

  test "the wall lab opens genuinely paused at tick 7 and uses the existing renderers", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")

    assert has_element?(view, "#wall-lab-title", "One wall, same tick")
    assert has_element?(view, "#sim-canvas[phx-hook=SimCanvas]")
    assert has_element?(view, "#sim-3d[phx-hook=ThreeScene]")
    assert assigns(view).scenario == "open_field"
    assert assigns(view).frame.tick == 7
    assert assigns(view).frame.effective_seed == 8
    assert assigns(view).frame.paths |> Enum.map(& &1.kind) == ["los"]
    refute assigns(view).running

    send(view.pid, :tick)
    assert assigns(view).frame.tick == 7

    render_click(view, "step")
    assert assigns(view).frame.tick == 8
  end

  test "legacy query links still open the same workbench with their selected settings", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/?scenario=open_field&settings_version=1&tick=12&seed=49")

    assert assigns(view).scenario == "open_field"
    assert assigns(view).frame.tick == 12
    assert assigns(view).frame.effective_seed == 61
    refute assigns(view).running
    refute has_element?(view, "#wall-lab-title")
  end
end
