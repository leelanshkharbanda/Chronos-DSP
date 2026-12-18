defmodule Chronos.PlaybackCadenceTest do
  use ExUnit.Case, async: true

  alias Chronos.{PlaybackCadence, Timestep}

  test "time spent rendering is included in the wall target, not added after it" do
    cadence = %PlaybackCadence{}
    assert {100, ^cadence} = PlaybackCadence.next(cadence, 0, 0, 32)
    assert {200, ^cadence} = PlaybackCadence.next(cadence, 100, 100, 181)
    assert Timestep.dt_seconds() == 0.1
  end

  test "slow renders and scheduler delay never cause catch-up bursts" do
    assert {136, %{slow?: true} = slow} = PlaybackCadence.next(%PlaybackCadence{}, 0, 0, 126)
    assert {500, %{slow?: true, on_time: 0}} = PlaybackCadence.next(slow, 136, 400, 407)
  end

  test "one immediately fast frame after a missed deadline does not hide overload" do
    assert {130, %{slow?: true} = slow} = PlaybackCadence.next(%PlaybackCadence{}, 0, 30, 34)

    assert {230, %{slow?: true, on_time: 1} = slow} =
             PlaybackCadence.next(slow, 130, 130, 137)

    assert {330, %{slow?: true, on_time: 2} = slow} =
             PlaybackCadence.next(slow, 230, 230, 235)

    assert {430, %PlaybackCadence{}} = PlaybackCadence.next(slow, 330, 330, 335)
  end
end
