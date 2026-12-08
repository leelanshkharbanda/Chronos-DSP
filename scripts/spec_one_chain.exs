# Executable spec for the ONE signal chain (v0.5, unit A1).
#
# Run with: mix run scripts/spec_one_chain.exs
#
# WHAT IT PINS
#
# For one fixed world, one fixed seed and one tick, the spec measures the same
# quantities on the two chains Chronos currently runs in parallel and requires
# them to agree to 0.01 dB:
#
#   1. per-path amplitude - the amplitude each path contributes, measured from
#      the rendered samples vs the link-budget readout (`path_received_power_dbm`);
#   2. noise - the noise actually injected into the samples vs the thermal floor
#      plus receiver noise figure (`noise_power_dbm`);
#   3. SNR - the signal-to-noise ratio that follows from the two.
#
# WHY
#
# The DSP render and the link-budget readout are computed from different inputs:
# the renderer works in an unlabelled linear domain (`:noise_power` is a bare
# complex power, path gains are relative amplitudes), while the readout is in
# dBm (Friis spreading, 10 dBm transmit reference, cable loss, thermal noise
# floor, noise figure). The same frame therefore reports `received_power` and
# `snr_db` as numbers that do not mean the same thing. This spec is the
# executable statement of the invariant A2 will implement: one chain, where
# every number means what its label says.
#
# CONVENTIONS PINNED HERE (the definitions the spec asserts against)
#
#   * The dBm scale is the link budget's: a unit-amplitude symbol is the
#     10 dBm transmit reference (`Physics.path_power_dbm/2`'s calibration).
#     The sample chain is converted with 10 + 20 log10(amplitude) for an
#     amplitude and 10 + 10 log10(mean power) for a power.
#   * Cable loss is a receiver-chain loss: if the readout charges it, the
#     rendered signal must be attenuated by it too. A delta of exactly the
#     cable loss is the signature of one side applying it and the other not.
#   * The noise injected into the samples must be the thermal noise floor of
#     the configured bandwidth and noise figure, -174 dBm/Hz + 10 log10(B)
#     + NF, i.e. the readout's `noise_power_dbm`.
#   * SNR is asserted on the power-sum basis (sum of the per-path measured
#     powers over the measured noise), which isolates the calibration and
#     noise disagreements from the coherent-vs-incoherent aggregation one.
#     The aggregation question is printed as an INFO row: the samples add the
#     paths coherently (complex amplitudes), the readout sums their powers.
#
# MEASUREMENT
#
#   * Per-path amplitude: each path is rendered alone through a constant
#     unit-amplitude probe block. A constant block interpolates exactly at a
#     fractional delay, so the measurement is the chain's gain, not the
#     interpolator's error (one edge sample of N is the only bias, ~0.001 dB).
#   * Noise: a zero transmit block through the real paths injects only noise;
#     its mean power over 262144 samples estimates the injected noise power
#     with a standard deviation of ~0.002 dB, well inside the tolerance.
#
# DETERMINISM
#
# The world is built from literals (no randomness, no clock, no scenario
# stepping), the seed is fixed, the renderer is forced to the pure-Elixir
# reference so the numbers are identical with or without the native NIF, and
# every number is printed with a fixed number of decimals. Repeated runs print
# byte-identical tables.
#
# EXIT CODE
#
# 0 when every asserted term agrees within 0.01 dB (the post-A2 green state),
# 1 otherwise, with one line per disagreeing term naming both values and the
# delta. On current HEAD it exits 1.

defmodule OneChainSpec do
  @moduledoc false

  alias Chronos.Channel
  alias Chronos.Metrics
  alias Chronos.Packing
  alias Chronos.Sim
  alias Chronos.SimFrame
  alias Chronos.World

  # Agreement tolerance: the spec's pass threshold, in dB.
  @tolerance_db 0.01
  # The link budget's transmit reference: a unit-amplitude symbol is 10 dBm.
  @tx_reference_dbm 10.0
  @sample_rate 48_000.0
  @noise_power 0.01
  @seed 7
  @tick 0
  @tx_power 10
  # Constant-envelope probe for the per-path amplitude measurement.
  @probe_samples 4096
  # Long enough for the noise mean to converge well inside the tolerance.
  @noise_samples 262_144
  @term_width 26
  @num_width 16

  def main do
    Logger.configure(level: :warning)
    # Pin the renderer: the spec must not change with NIF availability.
    Application.put_env(:chronos, :nif_loaded_override, false)

    opts = [
      tick: @tick,
      sample_rate: @sample_rate,
      noise_power: @noise_power,
      seed: @seed,
      tx_power: @tx_power,
      link_budget: :absolute
    ]

    world = fixed_world()
    paths = Channel.paths_for_rx!(world, :rx1, opts)
    metrics = SimFrame.metrics(world, opts)

    unless length(metrics.path_received_power_dbm) == length(paths) do
      raise "readout and channel disagree on the path count: " <>
              "#{length(metrics.path_received_power_dbm)} vs #{length(paths)}"
    end

    sample_path_dbm = measure_path_amplitudes(world, paths)
    sample_noise_power = measure_noise_power(world, paths)
    sample_noise_dbm = power_dbm(sample_noise_power)

    sample_snr_db =
      10.0 * :math.log10(Enum.sum(path_powers(sample_path_dbm)) / sample_noise_power)

    sample_coherent_dbm = measure_coherent_power(world, paths)

    path_rows =
      paths
      |> Enum.with_index(1)
      |> Enum.map(fn {_path, index} ->
        {:assert, "path #{index} amplitude (dBm)", Enum.at(sample_path_dbm, index - 1),
         Enum.at(metrics.path_received_power_dbm, index - 1)}
      end)

    # SNR is asserted on the power-sum basis; the coherent aggregate is INFO
    # because the samples add path amplitudes while the readout adds powers.
    rows =
      path_rows ++
        [
          {:assert, "noise (dBm)", sample_noise_dbm, metrics.noise_power_dbm},
          {:assert, "SNR (dB)", sample_snr_db, metrics.snr_db},
          {:info, "aggregate power (dBm)", sample_coherent_dbm, metrics.received_power_dbm}
        ]

    print_header(paths, opts)
    print_table(rows)

    failures =
      for {:assert, name, s, lb} <- rows, disagree?({:assert, name, s, lb}), do: {name, s, lb}

    if failures == [] do
      IO.puts("\nGREEN: one chain - every asserted term agrees within #{fmt(@tolerance_db)} dB.")
    else
      IO.puts("\nRED: #{length(failures)} term(s) disagree beyond #{fmt(@tolerance_db)} dB:")
      Enum.each(failures, fn {name, s, lb} -> IO.puts("  " <> disagree_line(name, s, lb)) end)
      IO.puts("\nThe two chains compute these from different inputs; see the header.")
      System.halt(1)
    end
  end

  # Fixed world: one transmitter at the origin, one receiver, two walls. Every
  # coordinate is a literal, so the geometry (and so every path gain) is
  # reproducible without a RNG.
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
    |> World.add_wall(%World.Wall{
      id: :wall_x,
      vertices: [{-1.2, -2.6, -1.0}, {-1.2, 2.6, -1.0}, {-1.2, 2.6, 1.0}, {-1.2, -2.6, 1.0}],
      normal: {1.0, 0.0, 0.0},
      material: :brick
    })
    |> World.add_wall(%World.Wall{
      id: :wall_y,
      vertices: [{-2.6, -1.2, -1.0}, {1.0, -1.2, -1.0}, {1.0, -1.2, 1.0}, {-2.6, -1.2, 1.0}],
      normal: {0.0, 1.0, 0.0},
      material: :concrete
    })
  end

  defp render_opts(overrides) do
    Keyword.merge(
      [
        sample_rate: @sample_rate,
        noise_power: 0.0,
        seed: @seed,
        tx_power: @tx_power,
        link_budget: :absolute
      ],
      overrides
    )
  end

  defp render_rx(world, tx_block, opts, paths) do
    world
    |> Sim.render(tx_block, opts, %{rx1: paths})
    |> Map.fetch!(:rx1)
    |> Packing.unpack_complex!()
    |> Metrics.received_power()
  end

  # Each path rendered alone through the constant probe: the mean output power
  # is the path's squared amplitude (one edge sample of N aside).
  defp measure_path_amplitudes(world, paths) do
    probe = Packing.pack_complex(List.duplicate({1.0, 0.0}, @probe_samples))

    Enum.map(paths, fn path ->
      world
      |> render_rx(probe, render_opts([]), [path])
      |> power_dbm()
    end)
  end

  # A zero transmit block through the real paths leaves only the injected
  # complex noise.
  defp measure_noise_power(world, paths) do
    zero = Packing.pack_complex(List.duplicate({0.0, 0.0}, @noise_samples))
    render_rx(world, zero, render_opts(noise_power: @noise_power), paths)
  end

  # All paths together, no noise: the coherent sum the DSP actually produces.
  defp measure_coherent_power(world, paths) do
    {_bits, tx_block} = SimFrame.default_tx_block(@noise_samples)
    render_rx(world, tx_block, render_opts([]), paths) |> power_dbm()
  end

  defp path_powers(path_dbm),
    do: Enum.map(path_dbm, &:math.pow(10.0, (&1 - @tx_reference_dbm) / 10.0))

  defp power_dbm(power), do: @tx_reference_dbm + 10.0 * :math.log10(power)

  defp delta(samples, link_budget), do: samples - link_budget

  defp disagree?({:assert, _name, samples, link_budget}),
    do: abs(delta(samples, link_budget)) > @tolerance_db

  defp disagree_line(name, samples, link_budget) do
    "#{name}: samples=#{fmt(samples)} link_budget=#{fmt(link_budget)} " <>
      "delta=#{signed(fmt(delta(samples, link_budget)))} dB"
  end

  defp print_header(paths, opts) do
    IO.puts("Chronos-DSP one-chain spec")
    IO.puts("world:      fixed (tx1 @ origin, rx1 @ {2.4, 1.8, 0.0}, 2 walls: :brick, :concrete)")
    IO.puts("seed/tick:  #{@seed} / #{@tick}   sample_rate: #{fmt(@sample_rate)} Hz")
    IO.puts("noise_power: #{@noise_power}   tx_power: #{@tx_power} dBm   link_budget: :absolute")
    IO.puts("renderer:   #{renderer_label()}")

    IO.puts(
      "probes:     amplitude #{@probe_samples} samples (constant), noise #{@noise_samples} samples"
    )

    IO.puts("tolerance:  #{fmt(@tolerance_db)} dB")
    IO.puts("")
    IO.puts("pinned paths for this world (gain, delay_s, phase):")

    paths
    |> Enum.with_index(1)
    |> Enum.each(fn {path, index} ->
      IO.puts(
        "  path #{index}: #{path.kind} / #{path.bounces} bounce(s)  " <>
          "gain=#{fmt(path.gain)}  delay_s=#{fmt(path.delay_s)}  phase=#{fmt(path.phase)}"
      )
    end)

    IO.puts("")

    IO.puts(
      "readout opts: #{inspect(Keyword.take(opts, [:tick, :seed, :tx_power, :link_budget]))}"
    )

    IO.puts("")
  end

  defp renderer_label do
    if Chronos.DSP.nif_loaded?(), do: "native NIF", else: "Elixir reference"
  end

  defp print_table(rows) do
    IO.puts(
      pad("term", @term_width) <>
        pad("samples", @num_width) <>
        pad("link-budget", @num_width) <> pad("delta", @num_width) <> "status"
    )

    IO.puts(String.duplicate("-", @term_width + 3 * @num_width + 6))

    Enum.each(rows, fn {kind, name, samples, link_budget} ->
      off? = abs(delta(samples, link_budget)) > @tolerance_db

      status =
        case {kind, off?} do
          {:assert, true} -> "FAIL"
          {:assert, false} -> "ok"
          {:info, true} -> "INFO"
          {:info, false} -> "ok"
        end

      IO.puts(
        pad(name, @term_width) <>
          pad(fmt(samples), @num_width) <>
          pad(fmt(link_budget), @num_width) <>
          pad(signed(fmt(delta(samples, link_budget))), @num_width) <> status
      )
    end)
  end

  defp pad(text, width), do: String.pad_trailing(text, width)
  defp fmt(value), do: :erlang.float_to_binary(value * 1.0, decimals: 6)

  defp signed(text) do
    if String.starts_with?(text, "-"), do: text, else: "+" <> text
  end
end

OneChainSpec.main()
