defmodule Chronos.PackingTest do
  use ExUnit.Case, async: true

  alias Chronos.Packing

  test "pack/unpack complex roundtrip" do
    samples = [{1.0, -1.0}, {0.25, 0.5}, {-0.5, 0.0}]
    bin = Packing.pack_complex(samples)
    assert {:ok, samples} == Packing.unpack_complex(bin)
    assert samples == Packing.unpack_complex!(bin)
  end

  test "pack/unpack paths roundtrip" do
    paths = [
      %{delay_s: 0.001, gain: 0.5, doppler_hz: 10.0, phase: 0.25},
      %{delay_s: 0.002, gain: 1.25, doppler_hz: -25.0, phase: -3.0}
    ]

    bin = Packing.pack_paths(paths)
    assert byte_size(bin) == 24 * length(paths)
    assert {:ok, paths} == Packing.unpack_paths(bin)
    assert paths == Packing.unpack_paths!(bin)
  end

  test "path records use the documented 24-byte layout" do
    path = %{delay_s: 0.5, gain: 0.25, doppler_hz: -2.0, phase: 1.5}

    expected =
      <<0.5::float-64-little, 0.25::float-32-little, -2.0::float-32-little, 1.5::float-64-little>>

    assert Packing.pack_paths([path]) == expected
    assert {:ok, [path]} == Packing.unpack_paths(expected)
  end

  test "unpack_paths rejects non-finite phase bit patterns" do
    for phase_bits <- [0x7FF8_0000_0000_0000, 0x7FF0_0000_0000_0000, 0xFFF0_0000_0000_0000] do
      bin =
        <<0.0::float-64-little, 1.0::float-32-little, 0.0::float-32-little,
          phase_bits::64-little>>

      assert {:error, :invalid_binary} = Packing.unpack_paths(bin)
      assert_raise ArgumentError, fn -> Packing.unpack_paths!(bin) end
    end
  end

  test "unpack_complex returns tagged error on malformed payload" do
    assert {:error, :invalid_binary} = Packing.unpack_complex(<<1, 2, 3>>)
    assert_raise ArgumentError, fn -> Packing.unpack_complex!(<<1, 2, 3>>) end
  end

  test "unpack_paths returns tagged error on malformed or 16-byte v1 payload" do
    assert {:error, :invalid_binary} = Packing.unpack_paths(<<1, 2, 3>>)
    assert_raise ArgumentError, fn -> Packing.unpack_paths!(<<1, 2, 3>>) end

    v1_path = <<0.0::float-64-little, 1.0::float-32-little, 0.0::float-32-little>>
    assert {:error, :invalid_binary} = Packing.unpack_paths(v1_path)
  end

  test "tap separation at 100 MHz survives the path roundtrip" do
    # delay_s is packed as f64, so 10 ns tap spacing (one sample at 100 MHz)
    # is preserved exactly enough to bin into distinct indices.
    paths =
      for delay_s <- [0.0, 10.0e-9, 130.0e-9] do
        %{delay_s: delay_s, gain: 1.0, doppler_hz: 0.0, phase: 0.0}
      end

    indices =
      paths
      |> Packing.pack_paths()
      |> Packing.unpack_paths!()
      |> Enum.map(&Chronos.SampleRate.nearest_sample_index(&1.delay_s, 100_000_000.0))

    assert indices == [0, 1, 13]
  end
end
