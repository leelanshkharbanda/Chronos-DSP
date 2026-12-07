defmodule Chronos.SampleRateTest do
  use ExUnit.Case, async: true

  alias Chronos.SampleRate

  test "the documented range and presets include 48 kHz and the high-rate mode" do
    assert SampleRate.default() == 48_000.0
    assert SampleRate.range() == {1_000.0, 100_000_000.0}
    assert SampleRate.presets() == [48_000.0, 10_000_000.0, 100_000_000.0]

    {minimum, maximum} = SampleRate.range()
    assert minimum <= SampleRate.default() and SampleRate.default() <= maximum
    assert Enum.all?(SampleRate.presets(), &SampleRate.valid?/1)
  end

  test "valid? accepts finite numbers in range and rejects everything else" do
    for value <- [1_000, 48_000, 10_000_000, 100_000_000, 99_999_999.5] do
      assert SampleRate.valid?(value)
    end

    for value <- [0, -1, 999.9, 100_000_001, 1.0e308, "48000", nil, :foo, true] do
      refute SampleRate.valid?(value)
    end
  end

  test "validate! returns a float or raises ArgumentError uniformly" do
    assert SampleRate.validate!(48_000) == 48_000.0
    assert SampleRate.validate!(100_000_000.0) == 100_000_000.0

    for value <- [0, -1, 999.9, 100_000_001, "48000", nil] do
      assert_raise ArgumentError, ~r/:sample_rate must be a finite number/, fn ->
        SampleRate.validate!(value)
      end
    end
  end

  test "sample period is the inverse of the rate" do
    assert SampleRate.sample_period_s(100_000_000.0) == 1.0e-8
    assert_in_delta SampleRate.sample_period_s(48_000.0), 20.833e-6, 1.0e-9
  end

  test "nearest_sample_index bins delays at the rate" do
    # 310 ns is 31 samples at 100 MHz (T_s = 10 ns) and 0 at 48 kHz.
    assert SampleRate.nearest_sample_index(310.0e-9, 100_000_000.0) == 31
    assert SampleRate.nearest_sample_index(310.0e-9, 48_000.0) == 0
    assert SampleRate.nearest_sample_index(0.0, 100_000_000.0) == 0
  end
end
