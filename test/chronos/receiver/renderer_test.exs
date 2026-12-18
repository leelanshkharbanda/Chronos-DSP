defmodule Chronos.Receiver.RendererTest do
  use ExUnit.Case, async: true

  alias Chronos.{DSP, Packing}
  alias Chronos.DSP.{Native, Reference}
  alias Chronos.Receiver.{Packet, Report}

  @rates [48_000.0, 100_000_000.0]
  @symbols 128

  test "reference engine transceiver agrees with hand-set delays, phases, noise and nulls" do
    transceiver_matrix(&Reference.render_rx_block/5)
  end

  if DSP.nif_loaded?() do
    test "native engine transceiver agrees with hand-set delays and reference I/Q" do
      transceiver_matrix(&Native.render_rx_block/5)

      {_, packet} = Packet.encode(:qam16, @symbols, 216)

      for rate <- @rates do
        paths = Packing.pack_paths([path(rate, 2.25, 0.9, 1.3), path(rate, 6.5, 0.2, -0.8)])
        reference = unpack(Reference.render_rx_block(packet, paths, rate, 0.01, 216))
        native = unpack(Native.render_rx_block(packet, paths, rate, 0.01, 216))

        assert Enum.all?(Enum.zip(reference, native), fn {{ar, ai}, {br, bi}} ->
                 abs(ar - br) < 3.0e-7 and abs(ai - bi) < 3.0e-7
               end)
      end
    end
  else
    @tag :skip
    test "native engine transceiver requires a real NIF artifact", do: :ok
  end

  test "reference: seeded QPSK BER follows the coherent textbook curve" do
    awgn_curve(&Reference.render_rx_block/5, :reference)
  end

  if DSP.nif_loaded?() do
    test "native: seeded QPSK BER follows the coherent textbook curve" do
      awgn_curve(&Native.render_rx_block/5, :native)
    end
  else
    @tag :skip
    test "native BER requires a real NIF artifact", do: :ok
  end

  defp awgn_curve(renderer, engine) do
    rate = 48_000.0
    paths = Packing.pack_paths([path(rate, 3.0, 1.0, 1.2)])
    symbols = 384

    summaries =
      for db <- [0, 4, 8] do
        es_n0 = :math.pow(10.0, db / 10.0)
        noise = 1.0 / es_n0

        trials =
          for i <- 0..31 do
            effective_seed = 1_000_003 + i * 65_537
            {truth, tx} = Packet.encode(:qpsk, symbols, effective_seed)
            samples = unpack(renderer.(tx, paths, rate, noise, effective_seed))
            Report.aligned(samples, :qpsk, truth, effective_seed)
          end

        summary = Report.independent_trials(trials)
        textbook = :math.erfc(:math.sqrt(es_n0 / 2.0)) / 2.0

        assert summary.trials == 32
        assert summary.failed_trials == 0
        assert summary.bits_evaluated == 24_576
        assert summary.symbols_discarded == 0
        assert summary.uncertainty.status == "estimated"
        # Tight empirical proximity is separate from the intentionally
        # conservative block-based uncertainty interval in the report.
        assert_in_delta summary.ber, textbook, 0.013

        if System.get_env("CHRONOS_RECEIVER_EVIDENCE") do
          IO.puts(
            "#{engine}, #{db} dB: #{summary.bit_errors}/#{summary.bits_evaluated}; BER=#{summary.ber}; textbook=#{textbook}; trials=#{summary.trials}; locks=#{summary.evaluated_trials}; 95% bound=#{inspect(summary.uncertainty.interval_95)}"
          )
        end

        summary.ber
      end

    assert [low, medium, high] = summaries
    assert low > medium and medium > high and high > 0.0
  end

  defp transceiver_matrix(renderer) do
    for rate <- @rates do
      {bits, tx} = Packet.encode(:qpsk, @symbols, 203)

      for {lag, phase} <- [{2.0, 1.4}, {5.25, -1.1}, {9.75, 0.5}] do
        samples =
          renderer.(tx, Packing.pack_paths([path(rate, lag, 0.85, phase)]), rate, 0.0, 203)
          |> unpack()

        report = Report.aligned(samples, :qpsk, bits, 203)
        assert report.sync_status == "acquired"
        assert report.bits_evaluated == 256
        assert report.bit_errors == 0
        assert_in_delta report.fractional_delay_samples, lag, 2.0e-6
        assert_in_delta report.phase_rad, phase, 2.0e-7
      end

      paths = Packing.pack_paths([path(rate, 1.25, 1.0, -0.9), path(rate, 7.0, 0.2, 1.8)])
      received = renderer.(tx, paths, rate, 0.002, 203) |> unpack()

      assert %{
               sync_status: "acquired",
               bit_errors: 0,
               fractional_delay_samples: nil,
               significant_taps: 3
             } =
               Report.aligned(received, :qpsk, bits, 203)

      for scheme <- [:bpsk, :qam16, :qam64] do
        {truth, packet} = Packet.encode(scheme, @symbols, 323)

        rotated =
          renderer.(packet, Packing.pack_paths([path(rate, 6.25, 0.5, 2.1)]), rate, 0.0, 323)
          |> unpack()

        assert %{sync_status: "acquired", bit_errors: 0} =
                 Report.aligned(rotated, scheme, truth, 323)
      end

      null = Packing.pack_paths([path(rate, 1.4, 0.8, 0.0), path(rate, 1.4, 0.8, :math.pi())])

      for noise <- [0.0, 0.01] do
        cancelled = renderer.(tx, null, rate, noise, 203) |> unpack()

        assert %{sync_status: "failed", ber: nil, symbols_discarded: @symbols} =
                 Report.aligned(cancelled, :qpsk, bits, 203)
      end
    end
  end

  defp path(rate, samples, gain, phase),
    do: %{delay_s: samples / rate, gain: gain, phase: phase, doppler_hz: 0.0}

  defp unpack(bytes), do: Packing.unpack_complex!(bytes)
end
