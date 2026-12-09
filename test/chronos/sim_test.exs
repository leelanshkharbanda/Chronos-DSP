defmodule Chronos.SimTest do
  use ExUnit.Case, async: true

  alias Chronos.Packing
  alias Chronos.SampleRate
  alias Chronos.Sim
  alias Chronos.World

  test "render produces delayed impulse for single rx" do
    world =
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
        pos: {1.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    tx = [{1.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}]
    tx_bin = Packing.pack_complex(tx)

    result =
      Sim.render(world, tx_bin,
        link_budget: :normalized,
        sample_rate: 1_000.0,
        speed_of_light: 1_000.0,
        # One carrier cycle per sample period keeps the static carrier phase a
        # multiple of 2*pi, so this test still isolates the delay shift.
        carrier_freq_hz: 1_000.0,
        noise_power: 0.0,
        seed: 1
      )

    rx_bin = Map.fetch!(result, :rx1)
    assert [{0.0, 0.0}, {1.0, 0.0}, {0.0, 0.0}] == Packing.unpack_complex!(rx_bin)
  end

  test "render defaults to the absolute link budget" do
    world = Chronos.Scenario.world("orbit")
    tx_bin = Packing.pack_complex([{1.0, 0.0}, {0.0, 1.0}])
    opts = [sample_rate: 48_000.0, noise_power: 0.01, seed: 3]

    assert Sim.render(world, tx_bin, opts) ==
             Sim.render(world, tx_bin, Keyword.put(opts, :link_budget, :absolute))
  end

  test "ber worsens as noise power increases" do
    world =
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

    bits = Enum.take(Stream.cycle([0, 0, 1, 1]), 4096)
    tx = Chronos.Modem.qpsk_modulate(bits)
    tx_bin = Packing.pack_complex(tx)

    ber = fn noise_power ->
      rx_bin =
        Sim.render(world, tx_bin,
          link_budget: :normalized,
          sample_rate: 48_000.0,
          speed_of_light: 299_792_458.0,
          noise_power: noise_power,
          seed: 7
        )
        |> Map.fetch!(:rx1)

      rx_bits = rx_bin |> Packing.unpack_complex!() |> Chronos.Modem.qpsk_demodulate()
      Chronos.Modem.ber(bits, rx_bits)
    end

    ber_low = ber.(0.0)
    ber_mid = ber.(0.1)
    ber_high = ber.(0.4)

    assert ber_low <= ber_mid
    assert ber_mid <= ber_high
  end

  test "invalid sample rates are rejected uniformly" do
    world =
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
        pos: {1.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    tx_bin = Packing.pack_complex([{1.0, 0.0}])

    for value <- [0, -1, 999.9, 100_000_001, "48000", nil] do
      assert_raise ArgumentError, ~r/:sample_rate/, fn ->
        Sim.render(world, tx_bin, sample_rate: value)
      end
    end
  end

  test "the same world resolves path delays at 100 MHz and collapses at 48 kHz" do
    world = Chronos.Scenario.world("orbit")
    rx = world |> World.nodes_by_type(:rx) |> hd()
    paths = Chronos.Channel.paths_for_rx!(world, rx.id, seed: 7)
    reference_delay = paths |> Enum.map(& &1.delay_s) |> Enum.min()

    distinct_taps = fn sample_rate ->
      paths
      |> Enum.map(&SampleRate.nearest_sample_index(&1.delay_s - reference_delay, sample_rate))
      |> Enum.uniq()
      |> length()
    end

    # T_s = 10 ns resolves the multipath excess delays into separate taps...
    assert distinct_taps.(100_000_000.0) > 1
    # ...while at 48 kHz every path rounds to the same sample.
    assert distinct_taps.(48_000.0) == 1
  end

  test "render/4 reuses supplied paths instead of recomputing them" do
    world = Chronos.Scenario.world("orbit")
    tx_bin = Packing.pack_complex([{1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}])

    world
    |> World.nodes_by_type(:rx)
    |> Enum.each(fn rx ->
      opts = [
        link_budget: :normalized,
        sample_rate: 48_000.0,
        noise_power: 0.01,
        seed: 3,
        max_paths: 64
      ]

      paths = Chronos.Channel.paths_for_rx!(world, rx.id, opts)

      assert Sim.render(world, tx_bin, opts, %{rx.id => paths}) ==
               Sim.render(world, tx_bin, opts)
    end)
  end
end
