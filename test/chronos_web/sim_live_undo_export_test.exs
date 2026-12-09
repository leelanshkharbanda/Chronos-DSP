defmodule ChronosWeb.SimLiveUndoExportTest do
  # The endpoint and the global SimSupervisor are shared state. v0.5 (E2c):
  # the scene store, dirty dot and export menu are gone; `scene_dirty`
  # tracks the session-local baseline that `import_config` (or reset /
  # scenario switch) re-establishes, and the old "Revert to saved" button
  # now reads "Revert" while dirty.
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  alias Chronos.RunState

  describe "undo (#37)" do
    test "renders a disabled Undo button that enables after an edit", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      assert view |> has_element?("button[phx-click='undo'][disabled]", "Undo")

      pause_reset_drain(view)
      drag_tx1(view, [1.5, -0.5])

      refute view |> has_element?("button[phx-click='undo'][disabled]")
      assert view |> has_element?("button[phx-click='undo']", "Undo")
      assert length(assigns(view).undo_stack) == 1
    end

    test "undo restores the pre-drag world and the dirty state", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      drag_tx1(view, [1.5, -0.5])
      assert assigns(view).scene_dirty == true

      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [0.0, 0.0, 0.0]
      # Back to the baseline geometry: clean again, stack emptied.
      assert assigns(view).undo_stack == []
      assert assigns(view).scene_dirty == false
      assert view |> has_element?("button[phx-click='undo'][disabled]")
    end

    test "undo pops one entry at a time across mixed drag/panel edits", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      drag_tx1(view, [1.5, -0.5])
      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "metal"})
      assert_push_event(view, "sim_frame", %{walls: _})
      render_click(view, "add_wall")
      assert_push_event(view, "sim_frame", %{walls: _})
      assert length(assigns(view).undo_stack) == 3

      # Pop the add_wall: the metal wall and the dragged node remain.
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls, nodes: nodes})
      assert length(walls) == 2
      assert Enum.find(walls, &(&1.id == "wall_x")).material == "metal"
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.5, -0.5, 0.0]
      assert assigns(view).scene_dirty == true

      # Pop the material change: brick returns, the drag remains.
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls, nodes: nodes})
      assert Enum.find(walls, &(&1.id == "wall_x")).material == "brick"
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.5, -0.5, 0.0]
      assert assigns(view).scene_dirty == true

      # Pop the drag: fully clean again.
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [0.0, 0.0, 0.0]
      assert assigns(view).scene_dirty == false
      assert assigns(view).undo_stack == []
    end

    test "undo covers attenuation, z, wall z and remove_wall edits", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      # Park the receiver (a drag commit zeroes velocity, #34) and re-baseline
      # via import, so the edit/undo cycles below cannot drift away from the
      # baseline through custom stepping between renders.
      render_click(view, "commit_geometry", %{
        "kind" => "node",
        "id" => "rx1",
        "pos" => [3.0, 0.0]
      })

      assert_push_event(view, "sim_frame", %{nodes: _})
      rebaseline(view)
      assert assigns(view).scene_dirty == false

      render_change(view, "set_wall_attenuation", %{"id" => "wall_x", "value" => "25"})
      assert_push_event(view, "sim_frame", %{walls: _})
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert wall.attenuation_db == nil
      assert wall.loss_db == 4.0

      render_change(view, "set_node_z", %{"id" => "tx1", "value" => "2.5"})
      assert_push_event(view, "sim_frame", %{nodes: _})
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [0.0, 0.0, 0.0]

      render_change(view, "set_wall_z", %{"id" => "wall_x", "value" => "3"})
      assert_push_event(view, "sim_frame", %{walls: _})
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls})

      assert Enum.map(Enum.find(walls, &(&1.id == "wall_x")).vertices, &Enum.at(&1, 2)) ==
               [-1.0, -1.0, 1.0, 1.0]

      render_click(view, "remove_wall", %{"id" => "wall_y"})
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 1
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 2
      assert Enum.any?(walls, &(&1.id == "wall_y"))

      assert assigns(view).scene_dirty == false
      assert assigns(view).undo_stack == []
    end

    test "undo back to the baseline re-derives a clean panel state", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      # An imported baseline, then an edit away from it: dirty, Revert enabled.
      drag_tx1(view, [1.5, -0.5])
      rebaseline(view)
      assert assigns(view).scene_dirty == false
      assert view |> has_element?("button[phx-click='revert_to_saved'][disabled]", "Revert")

      drag_tx1(view, [2.5, 1.0])
      assert assigns(view).scene_dirty == true
      refute view |> has_element?("button[phx-click='revert_to_saved'][disabled]")
      assert view |> has_element?("button[phx-click='revert_to_saved']", "Revert")

      # Undo lands exactly on the baseline: clean, Revert disabled again.
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.5, -0.5, 0.0]
      assert assigns(view).scene_dirty == false
      assert view |> has_element?("button[phx-click='revert_to_saved'][disabled]", "Revert")
    end

    test "undo that leaves earlier edits re-derives a dirty panel state", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      # Two edits from the baseline: undoing one is still off the baseline.
      drag_tx1(view, [1.5, -0.5])
      drag_tx1(view, [2.5, 1.0])
      assert assigns(view).scene_dirty == true

      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.5, -0.5, 0.0]
      # Prior edit still differs from the baseline: stays dirty.
      assert assigns(view).scene_dirty == true
      refute view |> has_element?("button[phx-click='revert_to_saved'][disabled]")
      assert view |> has_element?("button[phx-click='revert_to_saved']", "Revert")

      # The last undo returns to the baseline and clears it again.
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [0.0, 0.0, 0.0]
      assert assigns(view).scene_dirty == false
    end

    test "the stack caps at 50 entries and drops the oldest beyond the cap", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      # 55 distinct drag commits: only the last 50 pre-edit worlds survive.
      for i <- 1..55 do
        render_click(view, "commit_geometry", %{
          "kind" => "node",
          "id" => "tx1",
          "pos" => [i / 100, 0.0]
        })
      end

      drain_frames(view)
      assert length(assigns(view).undo_stack) == 50

      # The newest entry is the pre-edit world of commit 55 (tx1 at 0.54).
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert_in_delta Enum.at(Enum.find(nodes, &(&1.id == "tx1")).pos, 0), 0.54, 1.0e-9

      # 49 more undos reach the oldest retained entry: pre-edit of commit 6
      # (tx1 at 0.05). Commits 1–5 fell off the cap and are unreachable.
      for _ <- 1..49, do: render_click(view, "undo")
      drain_frames(view)
      assert assigns(view).undo_stack == []

      render_click(view, "step")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert_in_delta Enum.at(Enum.find(nodes, &(&1.id == "tx1")).pos, 0), 0.05, 1.0e-9

      # Empty stack: further undos are no-ops.
      render_click(view, "undo")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end

    test "undo with an empty stack is a no-op", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      render_click(view, "undo")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
      assert view |> has_element?(".scene-panel .tick", "tick 0")
    end

    test "reset clears the undo stack and the dirty state", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      drag_tx1(view, [1.5, -0.5])
      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "metal"})
      assert_push_event(view, "sim_frame", %{walls: _})
      assert length(assigns(view).undo_stack) == 2
      assert assigns(view).scene_dirty == true

      render_click(view, "reset")
      assert_push_event(view, "sim_frame", %{tick: 0})
      assert assigns(view).undo_stack == []
      assert assigns(view).scene_dirty == false
      assert view |> has_element?("button[phx-click='undo'][disabled]")

      render_click(view, "undo")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end

    test "switching scenario clears the undo stack and the dirty state", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      drag_tx1(view, [1.5, -0.5])
      assert length(assigns(view).undo_stack) == 1
      assert assigns(view).scene_dirty == true

      render_click(view, "scenario", %{"id" => "open_field"})
      assert_push_event(view, "sim_frame", %{tick: 0})
      assert assigns(view).undo_stack == []
      assert assigns(view).scene_dirty == false
      assert view |> has_element?("button[phx-click='undo'][disabled]")
    end

    test "import clears the undo stack and re-baselines", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      drag_tx1(view, [1.5, -0.5])
      assert length(assigns(view).undo_stack) == 1
      assert assigns(view).scene_dirty == true

      baseline_text = bumped_seed_text(assigns(view).config_text)
      import_config(view, baseline_text)
      drain_frames(view)
      assert tx1_pos(view) == [1.5, -0.5, 0.0]
      assert assigns(view).undo_stack == []
      assert assigns(view).scene_dirty == false

      drag_tx1(view, [2.0, 2.0])
      assert length(assigns(view).undo_stack) == 1

      # Re-importing the earlier baseline restores it and clears the stack.
      import_config(view, baseline_text)
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.5, -0.5, 0.0]
      assert assigns(view).undo_stack == []

      render_click(view, "undo")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end

    test "Ctrl/Cmd+Z wiring: UndoKeys hook on the shell with input guards" do
      {:ok, view, html} = live(build_conn(), "/")
      assert view |> has_element?("#app-shell[phx-hook='UndoKeys']")
      assert html =~ "Ctrl/Cmd+Z"

      body = build_conn() |> get("/assets/app.js") |> response(200)
      assert body =~ "UndoKeys"
      assert body =~ "SimCanvas, ThreeScene, DspCharts, UndoKeys"
      assert body =~ "keydown"
      assert body =~ "ctrlKey"
      assert body =~ "metaKey"
      # Redo (Shift+Z) stays deferred; text inputs keep their native undo.
      assert body =~ "shiftKey"
      assert body =~ "TEXTAREA"
      assert body =~ "isContentEditable"
      assert body =~ ~s|this.pushEvent("undo", {})|
    end
  end

  describe "revert baseline (#37)" do
    test "renders a disabled Revert button that enables while dirty", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view |> has_element?("button[phx-click='revert_to_saved'][disabled]", "Revert")

      pause_reset_drain(view)
      drag_tx1(view, [1.5, -0.5])
      refute view |> has_element?("button[phx-click='revert_to_saved'][disabled]")
      assert view |> has_element?("button[phx-click='revert_to_saved']", "Revert")
    end

    test "revert restores the starting scenario world when nothing was imported", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      drag_tx1(view, [1.5, -0.5])
      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "metal"})
      assert_push_event(view, "sim_frame", %{walls: _})
      assert assigns(view).scene_dirty == true

      render_click(view, "revert_to_saved")
      assert_push_event(view, "sim_frame", %{nodes: nodes, walls: walls})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [0.0, 0.0, 0.0]
      assert Enum.find(walls, &(&1.id == "wall_x")).material == "brick"
      assert assigns(view).scene_dirty == false
      assert assigns(view).undo_stack == []
      assert view |> has_element?("button[phx-click='revert_to_saved'][disabled]", "Revert")
    end

    test "revert restores the imported baseline, not the scenario", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      drag_tx1(view, [1.5, -0.5])
      rebaseline(view)
      assert assigns(view).scene_dirty == false

      drag_tx1(view, [2.5, 1.0])
      render_click(view, "add_wall")
      assert_push_event(view, "sim_frame", %{walls: _})
      assert assigns(view).scene_dirty == true
      assert length(assigns(view).undo_stack) == 2

      render_click(view, "revert_to_saved")
      assert_push_event(view, "sim_frame", %{nodes: nodes, walls: walls})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.5, -0.5, 0.0]
      assert length(walls) == 2
      assert assigns(view).scene_dirty == false
      assert assigns(view).undo_stack == []
    end

    test "revert after import restores the imported world", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      # Import a config carrying the dragged world (with a changed scalar):
      # that import becomes the baseline revert returns to.
      drag_tx1(view, [2.0, 1.0])
      {:ok, state} = RunState.from_text(assigns(view).config_text)
      import_config(view, RunState.to_text(%{state | seed: 7}))
      drain_frames(view)
      assert tx1_pos(view) == [2.0, 1.0, 0.0]
      assert assigns(view).scene_dirty == false

      drag_tx1(view, [0.5, 0.5])
      assert assigns(view).scene_dirty == true

      render_click(view, "revert_to_saved")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [2.0, 1.0, 0.0]
      assert assigns(view).scene_dirty == false
      assert assigns(view).undo_stack == []
    end

    test "revert is a no-op while clean", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_reset_drain(view)

      render_click(view, "revert_to_saved")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
      assert assigns(view).undo_stack == []

      # Edit, undo back to clean: revert stays disabled and inert.
      drag_tx1(view, [1.5, -0.5])
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: _})
      assert assigns(view).scene_dirty == false
      assert view |> has_element?("button[phx-click='revert_to_saved'][disabled]", "Revert")

      render_click(view, "revert_to_saved")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end
  end

  describe "export API (v0.5)" do
    test "no export control in the UI; the metrics endpoint serves CSV v3", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      refute view |> has_element?(".export-control")
      refute view |> has_element?(".export-menu")
      refute view |> has_element?(".export-note")

      body =
        conn
        |> put_req_header("accept", "text/csv")
        |> get("/api/export/metrics")
        |> response(200)

      assert body =~ "rx_power_dbm,noise_power_dbm,snr_db"
    end
  end

  # -- Helpers ---------------------------------------------------------------

  defp drag_tx1(view, pos) do
    render_click(view, "commit_geometry", %{"kind" => "node", "id" => "tx1", "pos" => pos})
    assert_push_event(view, "sim_frame", %{nodes: _})
  end

  # Pause, then reset so the dirty baseline exactly matches the live world
  # (the first mount tick advances the orbit before the pause lands).
  defp pause_reset_drain(view) do
    render_click(view, "toggle")
    render_click(view, "reset")
    drain_frames(view)
  end

  defp import_config(view, config_text) do
    view
    |> form("form#config-import-form", %{"config" => config_text})
    |> render_submit()
  end

  defp tx1_pos(view) do
    {:ok, world, _bounds} = Chronos.SimServer.get_world(assigns(view).sim)
    Chronos.World.node(world, :tx1).pos |> Tuple.to_list()
  end

  # Re-baseline at the current live world by round-tripping its config text
  # through RunState and importing it back. An identical config imports as a
  # no-op, so bump the seed scalar to force the import to be processed; the
  # world itself is unchanged, and the import may not push a frame, so drain.
  defp rebaseline(view) do
    import_config(view, bumped_seed_text(assigns(view).config_text))
    drain_frames(view)
  end

  defp bumped_seed_text(config_text) do
    {:ok, state} = RunState.from_text(config_text)
    RunState.to_text(%{state | seed: state.seed + 1})
  end
end
