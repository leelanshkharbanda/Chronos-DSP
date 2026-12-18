defmodule ChronosWeb.StudioPinTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  test "acknowledges the exact frame shown when a paused user pins it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")

    assert %{frame_revision: revision, frame: frame} = assigns(view)

    assert has_element?(
             view,
             ~s(button[phx-click=pin_baseline][phx-value-frame_revision="#{revision}"])
           )

    render_click(view, "pin_baseline", %{"frame_revision" => to_string(revision)})

    assert_push_event(view, "baseline_pinned", %{frame_revision: ^revision, tick: 7})
    assert assigns(view).baseline.frame == frame
    assert assigns(view).baseline.frame_revision == revision

    render_click(view, "clear_baseline")
    assert_push_event(view, "baseline_cleared", %{})
    refute assigns(view).baseline
  end

  test "rejects a pin if playback advanced after the available client frame", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")
    assert %{frame_revision: old_revision} = assigns(view)
    render_click(view, "toggle")
    render_click(view, "step")
    assert assigns(view).running
    refute assigns(view).frame_revision == old_revision

    render_click(view, "pin_baseline", %{"frame_revision" => to_string(old_revision)})

    assert_push_event(view, "baseline_pin_rejected", %{frame_revision: ^old_revision})
    refute assigns(view).baseline

    render_click(view, "toggle")
    assert %{running: false, frame: current, frame_revision: revision} = assigns(view)
    render_click(view, "pin_baseline", %{"frame_revision" => to_string(revision)})

    assert_push_event(view, "baseline_pinned", %{frame_revision: ^revision})
    assert assigns(view).baseline.frame == current
  end
end
