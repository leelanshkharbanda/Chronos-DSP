defmodule ChronosWeb.SimLiveSurveyBoundsTest do
  use ChronosWeb.ConnCase, async: false
  import ChronosWeb.LiveViewHelpers

  test "opening the current link preserves the actual wall, tick, and coverage footprint", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/?seed=1")
    pause_and_drain(view)
    render_click(view, "scenario", %{"id" => "open_field"})
    render_click(view, "add_wall")
    selected = assigns(view).frame
    reopen_path = URI.parse(assigns(view).share_url) |> URI.to_string()
    {:ok, reopened, _html} = live(build_conn(), reopen_path)
    if assigns(reopened).running, do: pause_and_drain(reopened)
    reopened_frame = assigns(reopened).frame
    assert reopened_frame.tick == selected.tick
    assert reopened_frame.nodes == selected.nodes
    assert reopened_frame.walls == selected.walls
    assert reopened_frame.bounds == selected.bounds
    assert reopened_frame.dsp == selected.dsp

    {:ok, imported, _html} = live(build_conn(), "/")
    pause_and_drain(imported)
    render_click(imported, "import_config", %{"config" => assigns(view).config_text})
    assert assigns(imported).frame == reopened_frame
  end
end
