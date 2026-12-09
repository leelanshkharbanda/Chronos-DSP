defmodule ChronosWeb.SimLiveSceneTest do
  # The endpoint and the global SimSupervisor are shared state. C3 removed
  # the global scene-store UI (#36): scenes now travel as the `world` field
  # of the RunState share URL / plain-text config (F2/F3), and the dirty dot
  # survives only as the session-local redo baseline.
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  alias Chronos.RunState

  describe "dirty state (#36/#37, session-local after C3)" do
    test "panel edits set scene_dirty; reset and scenario switch clear it", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      assert assigns(view).scene_dirty == false

      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "glass"})
      assert_push_event(view, "sim_frame", %{walls: _})
      assert assigns(view).scene_dirty == true

      render_click(view, "reset")
      assert_push_event(view, "sim_frame", %{walls: _})
      assert assigns(view).scene_dirty == false
      assert assigns(view).undo_stack == []

      render_click(view, "commit_geometry", %{
        "kind" => "node",
        "id" => "tx1",
        "pos" => [1.5, -0.5]
      })

      assert_push_event(view, "sim_frame", %{nodes: _})
      assert assigns(view).scene_dirty == true

      render_click(view, "scenario", %{"id" => "open_field"})
      assert_push_event(view, "sim_frame", %{nodes: _})
      assert assigns(view).scene_dirty == false
    end

    test "simulation ticks alone never light the dirty state", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # The orbit scenario moves nodes every tick; that is motion, not edits.
      Process.sleep(350)
      drain_frames(view)

      assert assigns(view).scene_dirty == false
    end

    test "wall edits round-trip through the exported config world", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "glass"})
      assert_push_event(view, "sim_frame", %{walls: _})
      render_change(view, "set_wall_attenuation", %{"id" => "wall_x", "value" => "25"})
      assert_push_event(view, "sim_frame", %{walls: _})
      render_change(view, "set_wall_z", %{"id" => "wall_x", "value" => "2.0"})
      assert_push_event(view, "sim_frame", %{walls: _})
      assert assigns(view).scene_dirty == true

      # The edited world is carried by the config text now, not a named store.
      edited_text = assigns(view).config_text
      {:ok, decoded} = RunState.from_text(edited_text)
      wall = decoded.world.walls.wall_x
      assert wall.material == :glass
      assert wall.attenuation_db == 25.0

      # Reset rewinds to the scenario wall; re-importing restores the edits.
      render_click(view, "reset")
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert Enum.find(walls, &(&1.id == "wall_x")).material == "brick"
      assert assigns(view).scene_dirty == false

      html =
        view
        |> form("#config-import-form", %{"config" => edited_text})
        |> render_submit()

      assert html =~ "config-panel"
      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert wall.material == "glass"
      assert wall.attenuation_db == 25.0
      zs = Enum.map(wall.vertices, &Enum.at(&1, 2))
      assert_in_delta Enum.sum(zs) / length(zs), 2.0, 1.0e-9
      assert assigns(view).scene_dirty == false
    end
  end

  describe "config panel (F2/F3)" do
    test "renders the share/config panel and no global scene store UI (C3)", %{conn: conn} do
      {:ok, view, html} = live(conn, "/")

      assert view |> has_element?(".config-panel")
      assert view |> has_element?("button[phx-click='copy_share_url']", "Copy share URL")
      assert view |> has_element?("form#config-import-form[phx-submit='import_config']")
      assert html =~ "Share / Import Config"
      assert html =~ "seed="

      refute view |> has_element?(".scenes-panel")
      refute view |> has_element?("form#scene-save")
      refute html =~ "scene-save"
    end

    test "importing an invalid config errors without touching the world", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      html =
        view
        |> form("#config-import-form", %{"config" => "seed=not-a-number"})
        |> render_submit()

      assert html =~ "Invalid config"
      assert view |> has_element?(".banner-error[role='alert']")

      {:ok, world, _bounds} = Chronos.SimServer.get_world(assigns(view).sim)
      assert Chronos.World.node(world, :tx1).pos == {0.0, 0.0, 0.0}
    end

    test "copying the share URL pushes the clipboard event and patches the URL", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      html = render_click(view, "copy_share_url")
      assert html =~ "config-panel"
      assert_push_event(view, "copy_share_url", %{url: url})
      assert url == assigns(view).share_url
    end
  end
end
