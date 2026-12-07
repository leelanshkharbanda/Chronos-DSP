defmodule Chronos.SimFrameTest do
  use ExUnit.Case, async: true

  test "frame includes nodes, walls, paths, and metrics" do
    world = Chronos.World.new()
    frame = Chronos.SimFrame.from_world(world, tick: 0)

    assert Map.has_key?(frame, :nodes)
    assert Map.has_key?(frame, :walls)
    assert Map.has_key?(frame, :paths)
    assert Map.has_key?(frame, :metrics)
  end

  test "frame includes dsp samples" do
    world = Chronos.World.new()
    frame = Chronos.SimFrame.from_world(world, tick: 0)

    assert Map.has_key?(frame, :dsp)
    assert Map.has_key?(frame.dsp, :constellation)
    assert Map.has_key?(frame.dsp, :spectrum)
    assert Map.has_key?(frame.dsp, :waveform)
  end

  test "metrics include the link-budget readout, defaulting to normalized" do
    world = Chronos.Scenario.world("open_field")
    metrics = Chronos.SimFrame.metrics(world, tick: 0)

    assert metrics.link_budget_mode == "normalized"
    assert metrics.tx_gain_dbi == 0.0
    assert metrics.rx_gain_dbi == 0.0
    # First TX-RX separation is 4 m: FSPL(4 m) = FSPL(1 m) + 20 log10(4).
    assert_in_delta metrics.fspl_db, 52.0932, 5.0e-5
  end

  test "metrics without a receiver keep the link-budget readout" do
    world = Chronos.World.new()

    metrics =
      Chronos.SimFrame.metrics(world,
        tick: 0,
        link_budget: :physical,
        tx_gain_dbi: 3.0,
        rx_gain_dbi: 3.0
      )

    assert metrics.link_budget_mode == "physical"
    assert metrics.fspl_db == 0.0
    assert metrics.tx_gain_dbi == 3.0
    assert metrics.rx_gain_dbi == 3.0
  end
end
