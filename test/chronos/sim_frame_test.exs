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

  test "metrics include the link-budget readout, defaulting to absolute" do
    world = Chronos.Scenario.world("open_field")
    metrics = Chronos.SimFrame.metrics(world, tick: 0)

    assert metrics.link_budget_mode == "absolute"
    assert is_number(metrics.received_power_dbm)
    assert is_number(metrics.noise_power_dbm)
    assert is_number(metrics.snr_db)
    assert metrics.tx_gain_dbi == 0.0
    assert metrics.rx_gain_dbi == 0.0
    # First TX-RX separation is 4 m: FSPL(4 m) = FSPL(1 m) + 20 log10(4).
    assert_in_delta metrics.fspl_db, 52.0932, 5.0e-5
  end

  test "metrics expose tx power, carrier frequency, and cable loss" do
    world = Chronos.World.new()

    metrics =
      Chronos.SimFrame.metrics(world,
        tick: 0,
        link_budget: :physical,
        tx_power: 12,
        cable_loss_db: 3.5
      )

    assert metrics.tx_power_dbm == 12
    assert metrics.carrier_freq_hz == 2.4e9
    assert metrics.cable_loss_db == 3.5
  end

  test "walls expose transmission loss from the material catalogue" do
    world = Chronos.Scenario.world("orbit")
    frame = Chronos.SimFrame.from_world(world, tick: 0)

    walls_by_id = Map.new(frame.walls, fn wall -> {wall.id, wall} end)
    # Brick transmits with 10 dB loss, concrete with 18 dB (Chronos.Material).
    assert walls_by_id["wall_x"].transmission_loss_db == 10.0
    assert walls_by_id["wall_y"].transmission_loss_db == 18.0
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

  # Independent reference: the naive O(n^2) DFT the FFT replaced, normalized
  # by the sample count exactly as the display convention does.
  defp naive_dft(values, count) do
    for k <- 0..(count - 1) do
      {re, im} =
        values
        |> Enum.with_index()
        |> Enum.reduce({0.0, 0.0}, fn {x, n}, {acc_re, acc_im} ->
          angle = -2.0 * :math.pi() * k * n / count
          {acc_re + x * :math.cos(angle), acc_im + x * :math.sin(angle)}
        end)

      :math.sqrt(re * re + im * im) / count
    end
  end

  test "spectrum matches the naive DFT within 1e-9 on FFT and fallback lengths" do
    waveform = for i <- 0..127, do: :math.sin(i * 0.37) + 0.5 * :math.cos(i * 0.11)

    # Powers of two take the radix-2 FFT; 48/96 take the naive fallback. The
    # frame itself uses 64 (min(128 samples, 64 display points)).
    for count <- [1, 2, 4, 8, 16, 32, 48, 64, 96, 128] do
      actual = Chronos.SimFrame.spectrum(waveform, count)
      expected = naive_dft(Enum.take(waveform, count), count)

      assert length(actual) == count

      actual
      |> Enum.zip(expected)
      |> Enum.each(fn {a, e} -> assert_in_delta a, e, 1.0e-9 end)
    end
  end
end
