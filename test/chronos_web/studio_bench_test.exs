defmodule ChronosWeb.StudioBenchTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  test "the real guide pins, adds the intended wall and undoes without advancing", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")
    baseline = assigns(view).frame

    assert has_element?(view, "#bench-transport button[phx-click=step]")
    assert has_element?(view, "#bench-dock-splitter[role=separator][aria-controls=evidence-dock]")
    assert has_element?(view, "#evidence-dock #dsp-charts[phx-update=ignore]")

    render_click(element(view, "#wall-lab-pin"))
    assert assigns(view).baseline.frame == baseline

    render_click(element(view, "#wall-lab-add"))
    frame = assigns(view).frame
    assert frame.tick == 7
    assert frame.effective_seed == baseline.effective_seed
    assert frame.nodes == baseline.nodes
    assert [wall] = frame.walls
    assert wall.material == "concrete"

    assert Enum.all?(wall.vertices, fn [x, _, _] -> abs(x - 0.7) < 1.0e-12 end)
    assert Enum.sort(Enum.map(frame.paths, & &1.kind)) == ["diffraction", "transmission"]

    render_click(element(view, "#wall-lab-undo"))
    assert assigns(view).frame == baseline
  end

  test "guidance and projection preferences do not run physics or remount its hooks", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")
    frame = assigns(view).frame
    revision = assigns(view).frame_revision

    render_click(element(view, "#bench-guide-toggle"))
    assert has_element?(view, ~s(#wall-lab-guide[aria-hidden="true"]))
    render_click(element(view, "button[phx-click=view_mode][phx-value-mode=top_down]"))

    assert has_element?(view, "#sim-canvas[phx-hook=SimCanvas][phx-update=ignore]")
    assert has_element?(view, "#dsp-charts[phx-hook=DspCharts][phx-update=ignore]")
    assert assigns(view).frame == frame
    assert assigns(view).frame_revision == revision
  end
end
