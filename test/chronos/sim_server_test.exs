defmodule Chronos.SimServerTest do
  use ExUnit.Case, async: true

  alias Chronos.Scenario
  alias Chronos.Scene
  alias Chronos.SimServer
  alias Chronos.World

  test "emits frames with increasing tick" do
    {:ok, pid} = Chronos.SimServer.start_link(seed: 7, tick_ms: 10)
    {:ok, frame1} = Chronos.SimServer.next_frame(pid)
    {:ok, frame2} = Chronos.SimServer.next_frame(pid)
    assert frame1.tick == 0
    assert frame2.tick == 1
  end

  describe "update_world/2 (drag commits, #34)" do
    test "replaces the world, recomputes bounds and marks the session custom" do
      {:ok, pid} = SimServer.start_link(seed: 7, tick_ms: 10)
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
      {:ok, pid} = SimServer.start_link(seed: 7, tick_ms: 10)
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
      {:ok, pid} = SimServer.start_link(seed: 7, tick_ms: 10)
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
      {:ok, pid} = SimServer.start_link(seed: 7, tick_ms: 10)
      {:ok, before_world, before_bounds} = SimServer.get_world(pid)
      assert {:error, :invalid_world} = SimServer.update_world(pid, %{not: "a world"})
      assert {:ok, ^before_world, ^before_bounds} = SimServer.get_world(pid)
    end

    test "custom-start sessions keep their baseline across reset" do
      custom = Scenario.world("open_field")
      {:ok, pid} = SimServer.start_link(world: custom, seed: 7, tick_ms: 10)
      {:ok, edited} = World.move_node(custom, :tx1, {1.0, 1.0, 0.0}, {0.0, 0.0, 0.0})
      assert :ok = SimServer.update_world(pid, edited)
      assert :ok = SimServer.reset(pid)
      assert {:ok, ^custom, _bounds} = SimServer.get_world(pid)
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

    test "defaults to normalized and matches an explicit :normalized session" do
      {:ok, pid} = SimServer.start_link(world: static_link_world(), seed: 7, noise_power: 0.0)

      {:ok, explicit} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :normalized
        )

      assert frame_metrics(pid) == frame_metrics(explicit)
      assert frame_metrics(pid).link_budget_mode == "normalized"
    end

    test "switching to physical applies the Friis terms to the next frame" do
      {:ok, pid} = SimServer.start_link(world: static_link_world(), seed: 7, noise_power: 0.0)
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
      {:ok, pid} = SimServer.start_link(world: static_link_world(), seed: 7, noise_power: 0.0)
      before = frame_metrics(pid)

      for value <- [:bogus, "physical", nil] do
        assert {:error, :invalid_value} = SimServer.set_link_budget(pid, value)
      end

      assert frame_metrics(pid) == before
    end

    test "unknown start options fall back to normalized" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_link_world(),
          seed: 7,
          noise_power: 0.0,
          link_budget: :bogus
        )

      assert frame_metrics(pid).link_budget_mode == "normalized"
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
        Keyword.merge([world: static_world(), seed: 7, noise_power: 0.0], opts)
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
      {:ok, pid} = SimServer.start_link(world: static_link_world(), seed: 7, noise_power: 0.0)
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

      assert frame_metrics(pid) == before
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
