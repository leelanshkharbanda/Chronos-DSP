defmodule Chronos.TimestepTest do
  use ExUnit.Case, async: true

  alias Chronos.Timestep

  test "the timestep is one fixed value: 0.1 s of simulation time per 100 ms" do
    assert Timestep.dt_seconds() == 0.1
    assert Timestep.tick_ms() == 100
    assert Timestep.dt_seconds() == Timestep.tick_ms() / 1_000
  end

  test "readout renders tick and simulated time" do
    assert Timestep.readout(0) == "tick 0 · t = 0.00 s"
    assert Timestep.readout(1) == "tick 1 · t = 0.10 s"
    assert Timestep.readout(25) == "tick 25 · t = 2.50 s"
  end
end
