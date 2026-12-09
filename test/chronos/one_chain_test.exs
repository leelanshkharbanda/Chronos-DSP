defmodule Chronos.OneChainTest do
  @moduledoc """
  The ONE signal chain (v0.5, unit A2): the amplitudes and noise the renderer
  injects are the same amplitudes and noise the absolute link-budget readout
  reports.

  For one fixed world, seed and tick, rendered samples are measured three ways
  and compared to `Chronos.SimFrame.metrics/2`'s absolute readout:

    * `received_power(samples)` -> dBm vs `received_power_dbm` / the per-path
      readout;
    * the injected noise (a zero-transmit render) vs `noise_power_dbm`;
    * the sample-derived power-sum SNR vs `snr_db`.

  The world has a single line-of-sight path on purpose: with one path the
  coherent complex sum the DSP adds is exactly that path's amplitude, so the
  sample power matches the readout's power sum to the edge/interpolation bias.
  Multipath coherent-vs-incoherent aggregation is the separate INFO row in
  `scripts/spec_one_chain.exs`, not part of this invariant.

  BER is derived from the same rendered QPSK samples (demodulate + compare to
  the transmitted bits), not from an analytic formula.
  """
  use ExUnit.Case, async: false

  alias Chronos.Channel
  alias Chronos.Metrics
  alias Chronos.Modem
  alias Chronos.Packing
  alias Chronos.Sim
  alias Chronos.SimFrame
  alias Chronos.World

  @sample_rate 48_000.0
  @noise_power 0.01
  @seed 7
  @tick 0
  @tx_power 10
  @tolerance_db 0.01
  # 8192 bits -> 4096 QPSK symbols: long enough that the one leading edge
  # sample of a sub-sample delay biases the mean power by ~0.001 dB.
  @data_bits 8192
  # Long zero block so the injected-noise mean is converged (seed 7's
  # realization is +0.0027 dB over 262144 samples).
  @noise_samples 262_144

  setup do
    # Pin the pure-Elixir reference so the asserted numbers are identical with
    # or without the native NIF; restore the prior override on exit.
    previous = Application.get_env(:chronos, :nif_loaded_override)
    Application.put_env(:chronos, :nif_loaded_override, false)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:chronos, :nif_loaded_override)
      else
        Application.put_env(:chronos, :nif_loaded_override, previous)
      end
    end)

    :ok
  end

  test "received power, sample SNR and the absolute readout agree to 0.01 dB; BER from the same samples" do
    world = fixed_world()

    opts = [
      tick: @tick,
      sample_rate: @sample_rate,
      noise_power: @noise_power,
      seed: @seed,
      tx_power: @tx_power,
      link_budget: :absolute
    ]

    paths = Channel.paths_for_rx!(world, :rx1, opts)
    assert length(paths) == 1

    # The absolute dBm readout (cable loss, Friis, thermal noise floor, NF).
    metrics = SimFrame.metrics(world, opts)
    [readout_path_dbm] = metrics.path_received_power_dbm
    readout_noise_dbm = metrics.noise_power_dbm
    readout_snr_db = metrics.snr_db
    readout_received_dbm = metrics.received_power_dbm

    # The render path does not need :tick; the seed is the render seed
    # (SimFrame uses seed + tick, which is 7 + 0 here).
    render_opts = [
      sample_rate: @sample_rate,
      noise_power: @noise_power,
      seed: @seed,
      tx_power: @tx_power,
      link_budget: :absolute
    ]

    # --- One QPSK data render: received power, SNR numerator and BER all
    #     come from these same samples. ---
    {tx_bits, tx_block} = SimFrame.default_tx_block(@data_bits)

    samples =
      world
      |> Sim.render(tx_block, render_opts, %{rx1: paths})
      |> Map.fetch!(:rx1)
      |> Packing.unpack_complex!()

    sample_power = Metrics.received_power(samples)
    sample_power_dbm = power_dbm(sample_power)

    assert_in_delta sample_power_dbm, readout_received_dbm, @tolerance_db
    assert_in_delta sample_power_dbm, readout_path_dbm, @tolerance_db

    # BER derives from the same rendered samples: demodulate and compare to the
    # transmitted bits.
    rx_bits = Modem.qpsk_demodulate(samples)
    ber = Modem.ber(tx_bits, rx_bits)

    assert ber == Modem.ber(tx_bits, Modem.qpsk_demodulate(samples))

    # The renderer zeroes the first output sample until the sub-sample delayed
    # signal arrives. That one edge symbol carries only noise and can decode
    # wrong -- the same single leading-edge bias the constant-probe amplitude
    # measurement averages over (~0.001 dB). Every arrived symbol after it is
    # error-free at the readout's ~80 dB SNR, so the raw BER is bounded by that
    # one edge symbol and the aligned arrived payload has zero errors.
    edge_bits = 2

    assert Modem.ber(Enum.drop(tx_bits, edge_bits), Enum.drop(rx_bits, edge_bits)) == 0.0
    assert ber <= edge_bits / @data_bits + 1.0e-12

    # --- A zero-transmit render measures the noise actually injected. ---
    zero_block = Packing.pack_complex(List.duplicate({0.0, 0.0}, @noise_samples))

    noise_samples =
      world
      |> Sim.render(zero_block, render_opts, %{rx1: paths})
      |> Map.fetch!(:rx1)
      |> Packing.unpack_complex!()

    measured_noise_power = Metrics.received_power(noise_samples)
    measured_noise_dbm = power_dbm(measured_noise_power)

    assert_in_delta measured_noise_dbm, readout_noise_dbm, @tolerance_db

    # Sample-derived power-sum SNR: signal power over measured noise power.
    signal_power = sample_power - measured_noise_power
    sample_snr_db = 10.0 * :math.log10(signal_power / measured_noise_power)

    assert_in_delta sample_snr_db, readout_snr_db, @tolerance_db
  end

  # Single line-of-sight path: tx at the origin, rx 3 m away at {2.4, 1.8, 0},
  # no walls. Every coordinate is a literal, so the geometry (and gain
  # 0.003313, phase -0.104 rad) is reproducible without a RNG or clock.
  defp fixed_world do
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
      pos: {2.4, 1.8, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
  end

  # The sample chain's dBm calibration: a unit-amplitude symbol is 10 dBm, so
  # a mean complex power P is 10 + 10 log10(P) dBm.
  defp power_dbm(power), do: 10.0 + 10.0 * :math.log10(power)
end
