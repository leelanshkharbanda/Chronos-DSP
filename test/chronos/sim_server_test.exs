defmodule Chronos.SimServerTest do
  use ExUnit.Case, async: true

  alias Chronos.Scenario
  alias Chronos.Scene
  alias Chronos.SimServer
  alias Chronos.World

  test "emits frames with increasing tick" do
    {:ok, pid} = Chronos.SimServer.start_link(seed: 7)
    {:ok, frame1} = Chronos.SimServer.next_frame(pid)
    {:ok, frame2} = Chronos.SimServer.next_frame(pid)
    assert frame1.tick == 0
    assert frame2.tick == 1
  end

  test "opening a built-in scenario at a selected tick matches stepping and the legacy stream" do
    opts = [scenario: "open_field", seed: 1]
    {:ok, studio} = SimServer.start_link(opts)
    {:ok, stream} = SimServer.start_link(opts)
    {:ok, selected} = SimServer.start_link([tick: 7] ++ opts)

    assert {:ok, %{tick: 0}} = SimServer.current_frame(studio)
    assert {:ok, %{tick: 0}} = SimServer.next_frame(stream)
    for _ <- 1..6, do: SimServer.step(studio)
    for _ <- 1..6, do: SimServer.next_frame(stream)

    assert {:ok, %{tick: 7, effective_seed: 8} = tick_seven} = SimServer.step(studio)
    assert {:ok, ^tick_seven} = SimServer.current_frame(selected)
    assert {:ok, ^tick_seven} = SimServer.current_frame(studio)
    assert {:ok, legacy} = SimServer.next_frame(stream)
    assert legacy == Map.delete(tick_seven, :effective_seed)

    assert :ok = SimServer.reset(selected)
    assert {:ok, %{tick: 0, effective_seed: 1}} = SimServer.current_frame(selected)
  end

  test "a held receiver keeps position and velocity through a later wall edit and Undo" do
    {:ok, pid} = SimServer.start_link(scenario: "open_field", seed: 1)
    {:ok, world, _bounds} = SimServer.get_world(pid)
    {:ok, held} = World.move_node(world, :rx1, {2.5, 2.5, 0.0}, {0.0, 0.0, 0.0})
    assert :ok = SimServer.update_world(pid, held)
    assert {:ok, %{world: saved_world, bounds: bounds} = snapshot} = SimServer.snapshot(pid)
    assert {:ok, walled} = Chronos.PanelEdit.add_wall(saved_world, bounds)
    assert :ok = SimServer.update_world(pid, walled)
    assert {:ok, %{tick: 1}} = SimServer.step(pid)
    assert {:ok, restored} = SimServer.restore_snapshot(pid, snapshot)
    assert restored.time_s == 0.1
    assert World.node(restored, :rx1) == World.node(held, :rx1)

    assert {:ok, %{tick: 2}} = SimServer.step(pid)
    assert {:ok, final, _bounds} = SimServer.get_world(pid)
    assert World.node(final, :rx1) == World.node(held, :rx1)
  end

  describe "update_world/2 (drag commits, #34)" do
    test "replaces the world, recomputes bounds and marks the session custom" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, original, _bounds} = SimServer.get_world(pid)

      edited =
        original
        |> World.move_node(:tx1, {1.0, 1.0, 0.0}, {0.0, 0.0, 0.0})
        |> elem(1)

      assert :ok = SimServer.update_world(pid, edited)
      assert {:ok, ^edited, bounds} = SimServer.get_world(pid)
      assert bounds == Scene.bounds(edited)

      {:ok, frame} = SimServer.next_frame(pid)
      assert frame.bounds == Scene.to_map(bounds)
      tx = Enum.find(frame.nodes, &(&1.id == "tx1"))
      assert tx.pos == [1.0, 1.0, 0.0]
    end

    test "edited worlds step by velocity, not scenario kinematics" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, world, _bounds} = SimServer.get_world(pid)
      # Park the receiver with zero velocity; the orbit must not reclaim it.
      {:ok, edited} = World.move_node(world, :rx1, {2.5, 2.5, 0.0}, {0.0, 0.0, 0.0})
      assert :ok = SimServer.update_world(pid, edited)

      {:ok, _frame} = SimServer.next_frame(pid)
      {:ok, frame} = SimServer.next_frame(pid)
      rx = Enum.find(frame.nodes, &(&1.id == "rx1"))
      assert rx.pos == [2.5, 2.5, 0.0]
    end

    test "reset restores the pre-edit baseline and the scenario stepping" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, baseline, _bounds} = SimServer.get_world(pid)
      {:ok, edited} = World.move_node(baseline, :tx1, {1.0, 1.0, 0.0}, {0.0, 0.0, 0.0})
      assert :ok = SimServer.update_world(pid, edited)
      {:ok, _frame} = SimServer.next_frame(pid)

      assert :ok = SimServer.reset(pid)
      assert {:ok, ^baseline, _bounds} = SimServer.get_world(pid)
      {:ok, frame} = SimServer.next_frame(pid)
      assert frame.tick == 0

      # Orbit kinematics resume after reset: the receiver moves again.
      {:ok, frame2} = SimServer.next_frame(pid)
      rx1 = Enum.find(frame.nodes, &(&1.id == "rx1"))
      rx2 = Enum.find(frame2.nodes, &(&1.id == "rx1"))
      assert rx1.pos != rx2.pos
    end

    test "rejects non-world values without touching the session" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, before_world, before_bounds} = SimServer.get_world(pid)
      assert {:error, :invalid_world} = SimServer.update_world(pid, %{not: "a world"})
      assert {:ok, ^before_world, ^before_bounds} = SimServer.get_world(pid)
    end

    test "custom-start sessions keep their baseline across reset" do
      custom = Scenario.world("open_field")
      {:ok, pid} = SimServer.start_link(world: custom, seed: 7)
      {:ok, edited} = World.move_node(custom, :tx1, {1.0, 1.0, 0.0}, {0.0, 0.0, 0.0})
      assert :ok = SimServer.update_world(pid, edited)
      assert :ok = SimServer.reset(pid)
      assert {:ok, ^custom, _bounds} = SimServer.get_world(pid)
    end

    test "dropped_node/2 identifies only a single zero-velocity node change" do
      world = Scenario.world("orbit")

      # A dropped (zeroed) node is pinned...
      {:ok, dropped} = World.move_node(world, :rx1, {2.5, 2.5, 0.0}, {0.0, 0.0, 0.0})
      assert SimServer.dropped_node(world, dropped) == :rx1

      # ...a moving one is not (an undo restoring its kinematics must resume)...
      {:ok, moving} = World.move_node(world, :rx1, {2.5, 2.5, 0.0}, {0.1, 0.2, 0.0})
      assert SimServer.dropped_node(world, moving) == nil

      # ...and neither is a wall edit, a no-op, or a multi-node replace.
      {:ok, wall} = World.set_wall_material(world, :wall_x, :metal)
      assert SimServer.dropped_node(world, wall) == nil
      assert SimServer.dropped_node(world, world) == nil

      {:ok, both} =
        with {:ok, one} <- World.move_node(world, :rx1, {1.0, 1.0, 0.0}, {0.0, 0.0, 0.0}),
             do: World.move_node(one, :tx1, {1.0, 1.0, 0.0}, {0.0, 0.0, 0.0})

      assert SimServer.dropped_node(world, both) == nil
    end
  end

  # The orbit scenario is the default: the receiver circles {2.4, 0.0} on an
  # ellipse with radii 1.6/1.8. Editing anything that is NOT the receiver must
  # leave that motion alone (#71).
  describe "edits keep non-dragged nodes on their scenario kinematics" do
    @orbit_center {2.4, 0.0}
    @orbit_rx 1.6
    @orbit_ry 1.8

    # Normalized ellipse radius: 1.0 exactly on the orbit at any angle.
    defp orbit_radius([x, y | _rest]) do
      dx = (x - elem(@orbit_center, 0)) / @orbit_rx
      dy = (y - elem(@orbit_center, 1)) / @orbit_ry
      :math.sqrt(dx * dx + dy * dy)
    end

    defp rx_pos(pid) do
      {:ok, world, _bounds} = SimServer.get_world(pid)
      World.node(world, :rx1).pos
    end

    defp tick(pid, count) do
      for _ <- 1..count//1 do
        {:ok, frame} = SimServer.next_frame(pid)
        Enum.find(frame.nodes, &(&1.id == "rx1")).pos
      end
    end

    # The orbit turns at 0.02 rad/s on a 0.1 s tick, so 200 ticks sweep 0.4 rad
    # and 50 ticks sweep 0.1 rad; the default requires 75% of that sweep rather
    # than a fixed angle, which kept its strength under the old 0.55 rad/s rate.
    defp assert_on_orbit(positions) do
      min_angle = 0.75 * length(positions) * 0.1 * 0.02
      # Inside the scenario viewport at every tick...
      bounds = Scenario.bounds("orbit")

      for pos <- positions do
        Chronos.TestHelpers.assert_position_in_bounds(pos, bounds)
      end

      # ...and on the orbit: the normalized radius stays 1 at every tick, which
      # linear velocity stepping cannot do (it walks a straight line, so the
      # radius drifts away from the ellipse).
      for radius <- Enum.map(positions, &orbit_radius/1) do
        assert_in_delta radius, 1.0, 1.0e-6
      end

      # The receiver advances along the orbit (one short, forward step per
      # tick), so its angle keeps increasing instead of stalling or reversing.
      deltas =
        positions
        |> Enum.map(&angle/1)
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.map(&wrap_delta/1)

      for delta <- deltas do
        assert delta > 0.0 and delta < :math.pi()
      end

      assert Enum.sum(deltas) > min_angle
    end

    defp angle([x, y | _rest]) do
      :math.atan2(y - elem(@orbit_center, 1), x - elem(@orbit_center, 0))
    end

    # Forward angular step, unwrapped into [0, 2pi).
    defp wrap_delta([from, to]) do
      delta = to - from
      delta = if delta < 0, do: delta + 2.0 * :math.pi(), else: delta
      if delta >= 2.0 * :math.pi(), do: delta - 2.0 * :math.pi(), else: delta
    end

    test "after a WALL material edit the receiver stays on its orbit" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, world, _bounds} = SimServer.get_world(pid)
      {:ok, edited} = World.set_wall_material(world, :wall_x, :metal)
      assert :ok = SimServer.update_world(pid, edited)

      assert_on_orbit(tick(pid, 200))
    end

    test "after a NODE edit of tx1 the receiver stays on its orbit" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, world, _bounds} = SimServer.get_world(pid)
      {:ok, edited} = World.move_node(world, :tx1, {0.5, 0.5, 0.0}, {0.0, 0.0, 0.0})
      assert :ok = SimServer.update_world(pid, edited)

      assert_on_orbit(tick(pid, 200))

      # The edited node itself is preserved, not reclaimed by a scenario step.
      {:ok, after_edit, _bounds} = SimServer.get_world(pid)
      assert World.node(after_edit, :tx1).pos == {0.5, 0.5, 0.0}
    end

    test "a DRAGGED receiver is still pinned where it was dropped" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, world, _bounds} = SimServer.get_world(pid)
      {:ok, edited} = World.move_node(world, :rx1, {2.5, 2.5, 0.0}, {0.0, 0.0, 0.0})
      assert :ok = SimServer.update_world(pid, edited)

      # Every later tick keeps the drop point (#34), while the orbit clock runs.
      for pos <- tick(pid, 20), do: assert(pos == [2.5, 2.5, 0.0])
    end

    test "reset after an edit resumes the orbit for every node" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, world, _bounds} = SimServer.get_world(pid)
      {:ok, edited} = World.move_node(world, :rx1, {2.5, 2.5, 0.0}, {0.0, 0.0, 0.0})
      assert :ok = SimServer.update_world(pid, edited)
      assert rx_pos(pid) == {2.5, 2.5, 0.0}

      assert :ok = SimServer.reset(pid)
      assert_on_orbit(tick(pid, 50))
    end

    test "orbit ticks preserve an edited receiver elevation (z)" do
      {:ok, pid} = SimServer.start_link(seed: 7)
      {:ok, world, _bounds} = SimServer.get_world(pid)

      # Raise the receiver without pinning it (keep the orbit velocity), so
      # the orbit keeps moving rx1 in x/y but must not snap z back to 0.0.
      {x, y, _z} = World.node(world, :rx1).pos
      rx_vel = World.node(world, :rx1).vel
      pos = {x, y, 2.5}
      {:ok, edited} = World.move_node(world, :rx1, pos, rx_vel)
      assert :ok = SimServer.update_world(pid, edited)
      assert rx_pos(pid) == pos

      for frame_pos <- tick(pid, 10) do
        assert List.last(frame_pos) == 2.5
      end

      {_wx, _wy, wz} = rx_pos(pid)
      assert wz == 2.5
    end
  end

  describe "set_link_budget/2 (#63)" do
    defp static_link_world do
      World.new()
      |> World.add_node(%World.Node{
        id: :tx1,
        type: :tx,
        pos: {0.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })
      |> World.add_node(%World.Node{
        id: :rx1,
        type: :rx,
        pos: {2.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })
    end

    defp frame_metrics(pid) do
      {:ok, frame} = SimServer.next_frame(pid)
      frame.metrics
    end

    test "defaults to absolute and matches an explicit :absolute session" do
      {:ok, pid} = SimServer.start_link(world: static_link_world(), seed: 7, noise_power: 0.0)

      {:ok, explicit} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :absolute
        )

      metrics = frame_metrics(pid)
      assert metrics == frame_metrics(explicit)
      assert metrics.link_budget_mode == "absolute"
    end

    test "switching to physical applies the Friis terms to the next frame" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :normalized
        )

      normalized = frame_metrics(pid)

      assert :ok = SimServer.set_link_budget(pid, :physical)
      physical = frame_metrics(pid)

      assert physical.link_budget_mode == "physical"
      assert physical.received_power < normalized.received_power
      # The physical/normalized amplitude ratio is lambda/(4 pi) at any
      # distance, so received power scales by its square.
      expected_ratio = :math.pow(Chronos.Channel.Physics.wavelength([]) / (4.0 * :math.pi()), 2)

      assert_in_delta physical.received_power / normalized.received_power,
                      expected_ratio,
                      expected_ratio * 1.0e-5
    end

    test "rejects unknown modes without touching the session" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :normalized
        )

      before = frame_metrics(pid)

      for value <- [:bogus, "physical", nil] do
        assert {:error, :invalid_value} = SimServer.set_link_budget(pid, value)
      end

      after_next_tick = frame_metrics(pid)
      assert after_next_tick.radio.noise_seed == before.radio.noise_seed + 1
      assert put_in(after_next_tick, [:radio, :noise_seed], before.radio.noise_seed) == before
    end

    test "unknown start options fall back to absolute" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :bogus
        )

      assert frame_metrics(pid).link_budget_mode == "absolute"
    end

    test "default orbit first paint BER is non-degenerate and stable over 20 ticks" do
      {:ok, pid} = SimServer.start_link(scenario: "orbit", seed: 1)

      frames =
        for _tick <- 1..20 do
          {:ok, frame} = SimServer.next_frame(pid)
          frame
        end

      bers = Enum.map(frames, & &1.metrics.ber)

      assert Enum.all?(frames, &(&1.metrics.link_budget_mode == "absolute"))
      assert Enum.all?(bers, &(&1 > 0.0 and &1 < 0.5))
      assert Enum.max(bers) - Enum.min(bers) < 0.05
      assert Enum.all?(frames, &(&1.metrics.snr_db > 0.0))

      # RF edits move the operating point: cutting TX power worsens BER and a
      # quiet receiver (low noise figure/bandwidth) cleans it up.
      {:ok, tx0} = SimServer.start_link(scenario: "orbit", seed: 1, tx_power: 0)
      {:ok, tx0_frame} = SimServer.next_frame(tx0)
      assert tx0_frame.metrics.ber > hd(bers)

      {:ok, quiet} =
        SimServer.start_link(
          scenario: "orbit",
          seed: 1,
          noise_figure_db: 5.0,
          bandwidth_hz: 48_000.0
        )

      {:ok, quiet_frame} = SimServer.next_frame(quiet)
      assert quiet_frame.metrics.ber < hd(bers)

      # Geometry edits move it too: removing the walls drops the reflections
      # and cleans the link up.
      {:ok, bare} = SimServer.start_link(scenario: "orbit", seed: 1)
      {:ok, bare_world, _bounds} = SimServer.get_world(bare)
      :ok = SimServer.update_world(bare, %{bare_world | walls: %{}})
      {:ok, bare_frame} = SimServer.next_frame(bare)
      assert bare_frame.metrics.ber < hd(bers)
    end

    test "survives reset and scenario switches (a render option, not geometry)" do
      {:ok, pid} = SimServer.start_link(seed: 7, noise_power: 0.0, link_budget: :physical)
      {:ok, frame} = SimServer.next_frame(pid)
      assert frame.metrics.link_budget_mode == "physical"

      assert :ok = SimServer.reset(pid)
      {:ok, frame} = SimServer.next_frame(pid)
      assert frame.metrics.link_budget_mode == "physical"

      assert :ok = SimServer.set_scenario(pid, "open_field")
      {:ok, frame} = SimServer.next_frame(pid)
      assert frame.metrics.link_budget_mode == "physical"
    end
  end

  describe "set_delay_scale/2 (#65)" do
    defp tdl_excess_delays(frame) do
      [reference | rest] = Enum.map(frame.paths, & &1.delay_s)
      Enum.map(rest, &(&1 - reference))
    end

    test "defaults to 1.0 and stretches the statistical tap delays" do
      {:ok, pid} = SimServer.start_link(scenario: "statistical_tdl", seed: 7, noise_power: 0.0)
      {:ok, frame} = SimServer.next_frame(pid)

      assert frame.metrics.path_count == 6
      assert Enum.all?(frame.paths, &(&1.kind == "statistical"))
      base = tdl_excess_delays(frame)

      assert :ok = SimServer.set_delay_scale(pid, 10.0)
      {:ok, frame} = SimServer.next_frame(pid)
      scaled = tdl_excess_delays(frame)

      for {plain, stretched} <- Enum.zip(base, scaled) do
        assert_in_delta stretched, plain * 10.0, 1.0e-15
      end
    end

    test "rejects out-of-range values without touching the session" do
      {:ok, pid} = SimServer.start_link(scenario: "statistical_tdl", seed: 7, noise_power: 0.0)
      {:ok, before} = SimServer.next_frame(pid)

      for value <- [0.0, 0.05, 1000.1, -1, "2.0", nil] do
        assert {:error, :invalid_value} = SimServer.set_delay_scale(pid, value)
      end

      assert :ok = SimServer.reset(pid)
      {:ok, after_invalid} = SimServer.next_frame(pid)
      assert after_invalid == before
    end

    test "same scenario, seed and delay scale render identical frames" do
      opts = [scenario: "statistical_tdl", seed: 7, noise_power: 0.0, delay_scale: 3.0]
      {:ok, first} = SimServer.start_link(opts)
      {:ok, second} = SimServer.start_link(opts)

      assert SimServer.next_frame(first) == SimServer.next_frame(second)
    end
  end

  describe "set_sample_rate/2 (#68)" do
    defp tdl_session(opts \\ []) do
      SimServer.start_link(
        Keyword.merge([scenario: "statistical_tdl", seed: 7, noise_power: 0.0], opts)
      )
    end

    test "the default is 48 kHz and a high rate changes the rendered frame" do
      {:ok, default} = tdl_session()
      {:ok, slow} = SimServer.next_frame(default)

      {:ok, pid} = tdl_session()
      assert :ok = SimServer.set_sample_rate(pid, 100_000_000.0)
      {:ok, fast} = SimServer.next_frame(pid)

      {:ok, explicit} = tdl_session(sample_rate: 100_000_000.0)
      {:ok, expected} = SimServer.next_frame(explicit)

      assert fast == expected
      refute fast.dsp == slow.dsp
      assert fast.metrics.path_count == slow.metrics.path_count
    end

    test "rejects invalid rates without touching the session" do
      {:ok, pid} = tdl_session()
      {:ok, before} = SimServer.next_frame(pid)

      for value <- [0, -1, 999.9, 100_000_001, "48000", nil] do
        assert {:error, :invalid_value} = SimServer.set_sample_rate(pid, value)
      end

      assert :ok = SimServer.reset(pid)
      {:ok, after_invalid} = SimServer.next_frame(pid)
      assert after_invalid == before
    end

    test "an invalid start option falls back to 48 kHz" do
      {:ok, fallback} = tdl_session(sample_rate: :bogus)
      {:ok, fallback_frame} = SimServer.next_frame(fallback)

      {:ok, default} = tdl_session()
      {:ok, default_frame} = SimServer.next_frame(default)

      assert fallback_frame == default_frame
    end

    test "survives reset and scenario switches (a render option, not geometry)" do
      {:ok, pid} = tdl_session(sample_rate: 100_000_000.0)
      {:ok, _frame} = SimServer.next_frame(pid)

      assert :ok = SimServer.reset(pid)
      {:ok, reset_frame} = SimServer.next_frame(pid)

      assert :ok = SimServer.set_scenario(pid, "orbit")
      {:ok, orbit_frame} = SimServer.next_frame(pid)

      {:ok, reference} =
        SimServer.start_link(
          scenario: "orbit",
          seed: 7,
          noise_power: 0.0,
          sample_rate: 100_000_000.0
        )

      {:ok, reference_frame} = SimServer.next_frame(reference)

      assert reset_frame.metrics.path_count == 6
      assert orbit_frame == reference_frame
    end
  end

  describe "set_tx_power/2 (panel slider, #35)" do
    # A static world (zero velocities) keeps received power comparable across
    # frames: only the tx_power render option changes.
    defp static_world do
      World.new()
      |> World.add_node(%World.Node{
        id: :tx1,
        type: :tx,
        pos: {0.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })
      |> World.add_node(%World.Node{
        id: :rx1,
        type: :rx,
        pos: {2.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })
    end

    defp static_sim(opts \\ []) do
      SimServer.start_link(
        Keyword.merge(
          [world: static_world(), seed: 7, noise_power: 0.0, link_budget: :normalized],
          opts
        )
      )
    end

    defp received_power(pid) do
      {:ok, frame} = SimServer.next_frame(pid)
      frame.metrics.received_power
    end

    test "defaults to 10 dBm, matching the pre-#35 render" do
      {:ok, pid} = static_sim()
      {:ok, explicit} = static_sim(tx_power: 10)
      assert received_power(pid) == received_power(explicit)
    end

    test "scales the rendered signal by 10 ** ((tx_power - 10) / 10)" do
      {:ok, pid} = static_sim()
      reference = received_power(pid)
      assert reference > 0.0

      for tx_power <- [0, 20, 30] do
        assert :ok = SimServer.set_tx_power(pid, tx_power)
        expected = reference * :math.pow(10.0, (tx_power - 10) / 10.0)
        assert_in_delta received_power(pid), expected, expected * 1.0e-5
      end
    end

    test "clamps out-of-range integers into 0..30" do
      {:ok, pid} = static_sim()
      assert :ok = SimServer.set_tx_power(pid, 99)
      high = received_power(pid)
      assert :ok = SimServer.set_tx_power(pid, 30)
      assert received_power(pid) == high

      assert :ok = SimServer.set_tx_power(pid, -5)
      low = received_power(pid)
      assert :ok = SimServer.set_tx_power(pid, 0)
      assert received_power(pid) == low
    end

    test "rejects non-integers without touching the session" do
      {:ok, pid} = static_sim()
      before = received_power(pid)

      for value <- [10.5, "10", :foo, nil] do
        assert {:error, :invalid_value} = SimServer.set_tx_power(pid, value)
      end

      assert received_power(pid) == before
    end

    test "survives reset and scenario switches (a render option, not geometry)" do
      {:ok, pid} = SimServer.start_link(seed: 7, noise_power: 0.0, tx_power: 20)
      {:ok, frame} = SimServer.next_frame(pid)
      boosted = frame.metrics.received_power

      assert :ok = SimServer.reset(pid)
      {:ok, frame} = SimServer.next_frame(pid)
      assert frame.metrics.received_power == boosted

      assert :ok = SimServer.set_scenario(pid, "open_field")
      {:ok, frame} = SimServer.next_frame(pid)

      # Same scenario/seed/tick with the same tx_power opt renders identically.
      {:ok, reference} =
        SimServer.start_link(scenario: "open_field", seed: 7, noise_power: 0.0, tx_power: 20)

      {:ok, ref_frame} = SimServer.next_frame(reference)
      assert frame.metrics.received_power == ref_frame.metrics.received_power
    end
  end

  describe "set antenna gains (#70)" do
    test "default to 0 dBi and only change physical-mode power" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :normalized
        )

      normalized = frame_metrics(pid)

      assert normalized.tx_gain_dbi == 0.0
      assert normalized.rx_gain_dbi == 0.0

      assert :ok = SimServer.set_tx_gain_dbi(pid, 10.0)
      assert :ok = SimServer.set_rx_gain_dbi(pid, 10.0)
      still_normalized = frame_metrics(pid)

      # The metrics report the options, but normalized spreading ignores them.
      assert still_normalized.tx_gain_dbi == 10.0
      assert still_normalized.rx_gain_dbi == 10.0
      assert still_normalized.received_power == normalized.received_power

      assert :ok = SimServer.set_link_budget(pid, :physical)
      boosted = frame_metrics(pid)

      assert :ok = SimServer.set_tx_gain_dbi(pid, 0.0)
      assert :ok = SimServer.set_rx_gain_dbi(pid, 0.0)
      plain = frame_metrics(pid)

      # +10 dBi at each end is +20 dB of antenna gain, i.e. 100x signal power.
      assert_in_delta boosted.received_power,
                      plain.received_power * 100.0,
                      plain.received_power * 1.0e-4
    end

    test "clamps out-of-range gains into the shared range" do
      {:ok, pid} =
        SimServer.start_link(world: static_link_world(), seed: 7, link_budget: :physical)

      assert :ok = SimServer.set_tx_gain_dbi(pid, 99)
      assert :ok = SimServer.set_rx_gain_dbi(pid, -99)

      metrics = frame_metrics(pid)
      assert metrics.tx_gain_dbi == 30.0
      assert metrics.rx_gain_dbi == -10.0
    end

    test "rejects non-numeric gains without touching the session" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :physical
        )

      before = frame_metrics(pid)

      for value <- ["10", nil, :foo] do
        assert {:error, :invalid_value} = SimServer.set_tx_gain_dbi(pid, value)
        assert {:error, :invalid_value} = SimServer.set_rx_gain_dbi(pid, value)
      end

      after_next_tick = frame_metrics(pid)
      assert after_next_tick.radio.noise_seed == before.radio.noise_seed + 1
      assert put_in(after_next_tick, [:radio, :noise_seed], before.radio.noise_seed) == before
    end

    test "invalid start options fall back to 0 dBi and valid ones clamp" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          tx_gain_dbi: :bogus,
          rx_gain_dbi: 99
        )

      metrics = frame_metrics(pid)
      assert metrics.tx_gain_dbi == 0.0
      assert metrics.rx_gain_dbi == 30.0
    end

    test "survives reset and scenario switches (a render option, not geometry)" do
      {:ok, pid} =
        SimServer.start_link(
          seed: 7,
          noise_power: 0.0,
          link_budget: :physical,
          tx_gain_dbi: 6.0,
          rx_gain_dbi: -3.0
        )

      {:ok, frame} = SimServer.next_frame(pid)
      assert frame.metrics.tx_gain_dbi == 6.0
      assert frame.metrics.rx_gain_dbi == -3.0

      assert :ok = SimServer.reset(pid)
      {:ok, reset_frame} = SimServer.next_frame(pid)
      assert reset_frame.metrics.tx_gain_dbi == 6.0
      assert reset_frame.metrics.rx_gain_dbi == -3.0

      assert :ok = SimServer.set_scenario(pid, "open_field")
      {:ok, switched} = SimServer.next_frame(pid)
      assert switched.metrics.tx_gain_dbi == 6.0
      assert switched.metrics.rx_gain_dbi == -3.0
    end
  end
end
