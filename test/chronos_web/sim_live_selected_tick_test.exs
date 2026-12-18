defmodule ChronosWeb.SimLiveSelectedTickTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  alias Chronos.SimServer

  test "paused Open field wall trial changes only the wall at tick 7", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/?seed=1")
    pause_and_drain(view)
    render_click(view, "scenario", %{"id" => "open_field"})
    for _ <- 1..7, do: render_click(view, "step")

    baseline = assigns(view).frame
    {:ok, world, _bounds} = SimServer.get_world(assigns(view).sim)
    render_click(view, "pin_baseline")
    pinned = assigns(view).baseline

    render_click(view, "add_wall")
    with_wall = assigns(view).frame

    render_click(view, "undo")
    restored = assigns(view).frame

    assert Enum.map([baseline, with_wall, restored], & &1.tick) == [7, 7, 7]
    assert Enum.map([baseline, with_wall, restored], & &1.time_s) == [0.7, 0.7, 0.7]
    assert Enum.map([baseline, with_wall, restored], & &1.effective_seed) == [8, 8, 8]
    assert with_wall.nodes == baseline.nodes
    assert with_wall.bounds == baseline.bounds
    assert with_wall.metrics.noise_power_dbm == baseline.metrics.noise_power_dbm
    assert Enum.map(baseline.paths, & &1.kind) == ["los"]
    assert Enum.sort(Enum.map(with_wall.paths, & &1.kind)) == ["diffraction", "transmission"]
    assert [wall] = with_wall.walls
    assert wall.material == "concrete"

    assert Enum.sort(Enum.map(wall.vertices, fn [_x, y, z] -> [y, z] end)) ==
             [[-0.5, -0.5], [-0.5, 0.5], [0.5, -0.5], [0.5, 0.5]]

    assert Enum.all?(wall.vertices, fn [x, _y, _z] -> abs(x - 0.7) < 1.0e-12 end)

    assert with_wall.metrics.received_power_dbm < baseline.metrics.received_power_dbm
    assert with_wall.metrics.received_power < baseline.metrics.received_power
    assert with_wall.dsp.waveform != baseline.dsp.waveform
    assert restored == baseline
    refute assigns(view).scene_dirty
    assert pinned.frame == baseline
    assert pinned.world == world
    assert assigns(view).baseline == pinned

    render_click(view, "step")
    stepped = assigns(view).frame
    assert stepped.tick == 8
    assert_in_delta stepped.time_s, 0.8, 1.0e-12
    assert stepped.effective_seed == 9
    assert stepped.nodes != baseline.nodes
    assert assigns(view).baseline == pinned
  end

  test "Undo after stepping keeps the selected tick and its motion", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/?seed=1")
    pause_and_drain(view)
    render_click(view, "scenario", %{"id" => "open_field"})
    for _ <- 1..7, do: render_click(view, "step")
    render_click(view, "add_wall")
    for _ <- 1..2, do: render_click(view, "step")
    edited = assigns(view).frame

    render_click(view, "undo")
    restored = assigns(view).frame
    assert restored.tick == 9
    assert restored.time_s == edited.time_s
    assert restored.nodes == edited.nodes
    refute assigns(view).scene_dirty

    render_click(view, "reset")
    assert assigns(view).frame.tick == 0
    assert assigns(view).frame.time_s == 0.0
    for _ <- 1..9, do: render_click(view, "step")
    assert restored == assigns(view).frame
  end

  test "Revert restores an unedited world at the current tick", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/?seed=1")
    pause_and_drain(view)
    render_click(view, "scenario", %{"id" => "open_field"})
    for _ <- 1..7, do: render_click(view, "step")

    render_click(view, "add_wall")
    render_click(view, "step")
    with_wall = assigns(view).frame

    render_click(view, "revert_to_saved")
    reverted = assigns(view).frame
    assert reverted.tick == 8
    assert reverted.time_s == with_wall.time_s
    assert reverted.nodes == with_wall.nodes
    assert reverted.effective_seed == with_wall.effective_seed
    assert reverted.walls == []
    refute assigns(view).scene_dirty
  end

  test "paused edits and Revert do not replay the saved world's earlier ticks", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)
    render_click(view, "scenario", %{"id" => "open_field"})
    for _ <- 1..7, do: render_click(view, "step")

    pid = assigns(view).sim
    transition = {Chronos.Scenario, :advance_tick, 2}
    :erlang.trace_pattern(transition, true, [:local])
    :erlang.trace(pid, true, [:call])

    try do
      render_click(view, "add_wall")
      render_click(view, "add_wall")
      render_click(view, "undo")
      render_click(view, "revert_to_saved")

      ref = :erlang.trace_delivered(pid)
      assert_receive {:trace_delivered, ^pid, ^ref}
      refute_received {:trace, ^pid, :call, {Chronos.Scenario, :advance_tick, _args}}
      assert assigns(view).frame.tick == 7
      assert assigns(view).frame.walls == []
    after
      :erlang.trace(pid, false, [:call])
      :erlang.trace_pattern(transition, false, [:local])
    end
  end

  test "a paused radio change keeps the frame's tick, motion and seed", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/?seed=1")
    pause_and_drain(view)
    render_click(view, "scenario", %{"id" => "open_field"})
    for _ <- 1..7, do: render_click(view, "step")
    before = assigns(view).frame

    render_change(view, "set_tx_power", %{"value" => "15"})
    after_edit = assigns(view).frame
    assert after_edit.tick == 7
    assert after_edit.time_s == before.time_s
    assert after_edit.nodes == before.nodes
    assert after_edit.effective_seed == before.effective_seed
    assert after_edit.metrics.received_power != before.metrics.received_power

    render_change(view, "set_tx_power", %{"value" => "10"})
    assert assigns(view).frame == before
  end
end
