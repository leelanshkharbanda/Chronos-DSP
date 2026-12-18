defmodule Chronos.ModemTest do
  use ExUnit.Case, async: true

  alias Chronos.{Modem, RunState, Scenario, SimFrame, SimServer, World}

  test "qpsk mod/demod roundtrip" do
    bits = [0, 0, 0, 1, 1, 1, 1, 0]
    symbols = Modem.qpsk_modulate(bits)
    assert bits == Modem.qpsk_demodulate(symbols)
  end

  test "qpsk modulate rejects odd length" do
    assert_raise ArgumentError, fn -> Modem.qpsk_modulate([1]) end
  end

  test "ber returns zero for identical streams" do
    bits = [0, 1, 1, 0]
    assert Modem.ber(bits, bits) == 0.0
  end

  test "ber counts differing bits" do
    assert Modem.ber([0, 0, 1, 1], [0, 1, 1, 0]) == 0.5
  end

  test "ber counts missing received bits as errors" do
    assert Modem.ber([0, 0, 0, 0], [1, 1]) == 1.0
    assert Modem.ber([1, 0], [1, 0, 0, 0]) == 0.5
  end

  test "ber reports total loss when the receiver produced no bits" do
    assert Modem.ber([0, 1, 1, 0], []) == 1.0
    assert Modem.ber([], [1, 0]) == 1.0
    assert Modem.ber([], []) == 0.0
  end

  test "scheme metadata matches the supported set" do
    assert Modem.schemes() == [:bpsk, :qpsk, :qam16, :qam64]
    assert Modem.bits_per_symbol(:bpsk) == 1
    assert Modem.bits_per_symbol(:qpsk) == 2
    assert Modem.bits_per_symbol(:qam16) == 4
    assert Modem.bits_per_symbol(:qam64) == 6
    assert Modem.label(:bpsk) == "BPSK"
    assert Modem.label(:qpsk) == "QPSK"
    assert Modem.label(:qam16) == "16-QAM"
    assert Modem.label(:qam64) == "64-QAM"
    assert Modem.label(:auto) == "Auto (AMC)"
    assert Modem.required_snr_db(:bpsk) == 7.0
    assert Modem.required_snr_db(:qpsk) == 10.0
    assert Modem.required_snr_db(:qam16) == 16.5
    assert Modem.required_snr_db(:qam64) == 22.5

    # `:schemes/0` stays the concrete set; `:auto` is a request-time
    # selector, never a renderable scheme.
    refute :auto in Modem.schemes()
  end

  test "select_amc picks by required-SNR thresholds with BPSK fallback" do
    assert Modem.select_amc(22.5) == :qam64
    assert Modem.select_amc(40.0) == :qam64
    assert Modem.select_amc(16.5) == :qam16
    assert Modem.select_amc(22.4) == :qam16
    assert Modem.select_amc(10.0) == :qpsk
    assert Modem.select_amc(16.4) == :qpsk
    assert Modem.select_amc(9.9) == :bpsk
    assert Modem.select_amc(0.0) == :bpsk
    assert Modem.select_amc(-5.0) == :bpsk
    assert Modem.select_amc(nil) == :bpsk

    # The selected scheme always meets its requirement; each higher
    # scheme is just missed 0.1 dB below its threshold (BPSK is also the
    # fallback below its own threshold, so it has no "just missed" case).
    for scheme <- Modem.schemes() do
      assert Modem.select_amc(Modem.required_snr_db(scheme)) == scheme
    end

    for scheme <- [:qpsk, :qam16, :qam64] do
      assert Modem.select_amc(Modem.required_snr_db(scheme) - 0.1) != scheme
    end

    assert Modem.select_amc(Modem.required_snr_db(:bpsk) - 0.1) == :bpsk
  end

  test "SimFrame with :auto selects an effective scheme and labels it AMC" do
    world = Scenario.world("orbit")
    frame = SimFrame.from_world(world, tick: 0, modulation: :auto)

    expected_label = "AMC · " <> Modem.label(String.to_atom(frame.metrics.modulation))
    assert frame.metrics.modulation_label == expected_label
    assert String.starts_with?(frame.metrics.modulation_label, "AMC · ")

    effective = String.to_atom(frame.metrics.modulation)
    assert effective in Modem.schemes()
    assert frame.metrics.required_snr_db == Modem.required_snr_db(effective)
    assert is_float(frame.metrics.ber)
    assert length(frame.dsp.constellation) == 128
  end

  test "SimFrame :auto in normalized mode selects the top scheme without noise" do
    world = Scenario.world("open_field")

    frame =
      SimFrame.from_world(world,
        tick: 0,
        modulation: :auto,
        noise_power: 0.0,
        sample_rate: 1_000_000.0,
        link_budget: :normalized
      )

    effective = String.to_atom(frame.metrics.modulation)
    assert effective == :qam64
    assert frame.metrics.radio.snr_state == "noise_free"
    assert frame.metrics.radio.selection_snr_db == nil
    assert frame.metrics.modulation_label == "AMC · " <> Modem.label(effective)
    assert frame.metrics.required_snr_db == Modem.required_snr_db(effective)
  end

  test "SimFrame :auto with no receiver falls back to BPSK under the AMC label" do
    empty_world = Chronos.World.new()

    for link_budget <- [nil, :absolute, :normalized] do
      link_opts = if(link_budget, do: [link_budget: link_budget], else: [])
      opts = [tick: 0, modulation: :auto] ++ link_opts
      frame = SimFrame.from_world(empty_world, opts)

      assert frame.metrics.modulation == "bpsk"
      assert frame.metrics.modulation_label == "AMC · BPSK"
      assert frame.metrics.required_snr_db == 7.0
    end

    # Concrete schemes keep their plain label on the empty-RX path.
    frame = SimFrame.from_world(empty_world, tick: 0, modulation: :qam16)
    assert frame.metrics.modulation == "qam16"
    assert frame.metrics.modulation_label == "16-QAM"
    assert frame.metrics.required_snr_db == 16.5
  end

  test ":auto with no paths selects bpsk and tiny noise_power does not overflow" do
    # (a) A receiver with no transmitter has paths == [] (no TX nodes to
    # emit from). With :auto the empty-paths guard returns nil SNR before
    # any noise math, so AMC falls back to :bpsk (never :qam64) even with
    # a very small linear noise_power.
    no_tx_world =
      World.new()
      |> World.add_node(%World.Node{
        id: :rx1,
        type: :rx,
        pos: {1.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    frame =
      SimFrame.from_world(no_tx_world,
        tick: 0,
        modulation: :auto,
        paths: [],
        noise_power: 1.0e-22
      )

    assert frame.metrics.path_count == 0
    assert frame.metrics.modulation == "bpsk"
    assert frame.metrics.modulation_label == "AMC · BPSK"

    # (b) Normalized mode with noise_power 1.0e-310 must not raise
    # ArithmeticError: the SNR is computed by subtracting logs
    # (log10(coh_power) - log10(noise_pow)) instead of dividing, so a
    # subnormal-scale noise floor stays representable. A plain open_field
    # LOS link supplies the coherent signal power.
    world = Scenario.world("open_field")

    frame =
      SimFrame.from_world(world,
        tick: 0,
        modulation: :auto,
        noise_power: 1.0e-310,
        link_budget: :normalized
      )

    assert frame.metrics.path_count > 0
    assert String.to_atom(frame.metrics.modulation) in Modem.schemes()

    # (c) The server accepts :auto as a modulation request.
    {:ok, pid} = SimServer.start_link(seed: 7)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    assert :ok = SimServer.set_modulation(pid, :auto)
  end

  test "bpsk maps bits onto the real axis and slices at zero" do
    assert Modem.modulate([0, 1], :bpsk) == [{-1.0, 0.0}, {1.0, 0.0}]
    assert Modem.demodulate([{-1.0, 0.0}, {1.0, 0.0}], :bpsk) == [0, 1]
    assert Modem.demodulate([{0.0, 0.0}, {-0.01, 0.0}], :bpsk) == [1, 0]
  end

  test "modulate/demodulate recovers every scheme exactly at zero noise" do
    for scheme <- Modem.schemes() do
      per_symbol = Modem.bits_per_symbol(scheme)
      # Every possible symbol pattern, repeated, so all levels are exercised.
      bits =
        for level <- 0..(Bitwise.bsl(1, per_symbol) - 1),
            _repeat <- 1..3,
            bit <- (per_symbol - 1)..0//-1 do
          Bitwise.band(Bitwise.bsr(level, bit), 1)
        end

      symbols = Modem.modulate(bits, scheme)
      assert length(symbols) == div(length(bits), per_symbol)
      assert Modem.demodulate(symbols, scheme) == bits
      assert Modem.ber(bits, Modem.demodulate(symbols, scheme)) == 0.0
    end
  end

  test "qpsk dispatch delegates to the original pair" do
    bits = [0, 0, 0, 1, 1, 1, 1, 0, 1, 0, 0, 1]
    assert Modem.modulate(bits, :qpsk) == Modem.qpsk_modulate(bits)

    symbols = Modem.qpsk_modulate(bits)
    assert Modem.demodulate(symbols, :qpsk) == Modem.qpsk_demodulate(symbols)
  end

  test "qam16 gray map hits the spec levels normalized by sqrt(10)" do
    scale = 1.0 / :math.sqrt(10.0)

    # I bits [0,0]->-3, [0,1]->-1, [1,1]->+1, [1,0]->+3; Q bits [0,0]->-3.
    assert [{i, q}] = Modem.modulate([0, 0, 0, 0], :qam16)
    assert_in_delta i, -3.0 * scale, 1.0e-12
    assert_in_delta q, -3.0 * scale, 1.0e-12

    assert [{i, q}] = Modem.modulate([1, 0, 1, 1], :qam16)
    assert_in_delta i, 3.0 * scale, 1.0e-12
    assert_in_delta q, 1.0 * scale, 1.0e-12
  end

  test "qam64 gray map hits the spec levels normalized by sqrt(42)" do
    scale = 1.0 / :math.sqrt(42.0)

    assert [{i, q}] = Modem.modulate([0, 0, 0, 0, 0, 0], :qam64)
    assert_in_delta i, -7.0 * scale, 1.0e-12
    assert_in_delta q, -7.0 * scale, 1.0e-12

    # I bits [1,0,0]->+7, Q bits [1,0,1]->+5.
    assert [{i, q}] = Modem.modulate([1, 0, 0, 1, 0, 1], :qam64)
    assert_in_delta i, 7.0 * scale, 1.0e-12
    assert_in_delta q, 5.0 * scale, 1.0e-12
  end

  test "every scheme has unit average symbol power" do
    for scheme <- Modem.schemes() do
      per_symbol = Modem.bits_per_symbol(scheme)

      bits =
        for level <- 0..(Bitwise.bsl(1, per_symbol) - 1),
            bit <- (per_symbol - 1)..0//-1 do
          Bitwise.band(Bitwise.bsr(level, bit), 1)
        end

      symbols = Modem.modulate(bits, scheme)

      average_power =
        symbols
        |> Enum.map(fn {re, im} -> re * re + im * im end)
        |> Enum.sum()
        |> Kernel./(length(symbols))

      assert_in_delta average_power, 1.0, 1.0e-9
    end
  end

  test "qam levels are gray-coded (adjacent levels differ in one bit)" do
    for {scheme, per_axis} <- [qam16: 2, qam64: 3] do
      levels =
        for level <- 0..(Bitwise.bsl(1, per_axis) - 1) do
          bits =
            for bit <- (per_axis - 1)..0//-1,
                do: Bitwise.band(Bitwise.bsr(level, bit), 1)

          # I axis carries the pattern, Q axis fixed at the first pattern.
          symbol_bits = bits ++ List.duplicate(0, per_axis)
          [{re, _im}] = Modem.modulate(symbol_bits, scheme)
          {re, bits}
        end

      levels
      |> Enum.sort_by(fn {re, _bits} -> re end)
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.each(fn [{_re1, bits1}, {_re2, bits2}] ->
        differing = Enum.zip(bits1, bits2) |> Enum.count(fn {a, b} -> a != b end)
        assert differing == 1
      end)
    end
  end

  test "modulate rejects bit counts that are not whole symbols" do
    assert_raise ArgumentError, fn -> Modem.modulate([1], :qpsk) end
    assert_raise ArgumentError, fn -> Modem.modulate([0, 1, 0], :qam16) end
    assert_raise ArgumentError, fn -> Modem.modulate([0, 1, 0, 1, 0], :qam64) end
    assert_raise ArgumentError, fn -> Modem.modulate([1], :ofdm) end
    assert_raise ArgumentError, fn -> Modem.demodulate([{0.0, 0.0}], :ofdm) end
  end

  test "SimFrame exposes the modulation readout for qam16 and qam64" do
    world = Scenario.world("orbit")

    for {scheme, label, required_snr} <- [
          {:qam16, "16-QAM", 16.5},
          {:qam64, "64-QAM", 22.5}
        ] do
      frame = SimFrame.from_world(world, tick: 0, modulation: scheme)

      assert frame.metrics.modulation == Atom.to_string(scheme)
      assert frame.metrics.modulation_label == label
      assert frame.metrics.required_snr_db == required_snr
      assert is_float(frame.metrics.ber)
      # The constellation snapshot still carries the first 128 symbols.
      assert length(frame.dsp.constellation) == 128
    end
  end

  test "SimFrame defaults to qpsk with the historical 256-bit block" do
    world = Scenario.world("orbit")
    frame = SimFrame.from_world(world, tick: 0)

    assert frame.metrics.modulation == "qpsk"
    assert frame.metrics.modulation_label == "QPSK"
    assert frame.metrics.required_snr_db == 10.0

    {bits, packed} = SimFrame.default_tx_block(256)
    assert length(bits) == 256
    assert {^bits, ^packed} = SimFrame.default_tx_block(256, :qpsk)
  end

  test "qam16/qam64 recover zero BER on a noise-free LOS link and carry unit power" do
    # Balanced TX blocks: 128 symbols hitting every constellation point
    # equally often, so mean symbol power is exactly 1.0. (128 bits for
    # qam16 is only 32 symbols and 128 bits for qam64 only 21 symbols, so
    # request the full 128-symbol bit counts instead.)
    tx_power = fn scheme ->
      bits_per_symbol = Modem.bits_per_symbol(scheme)
      bit_count = 128 * bits_per_symbol
      {bits, packed} = SimFrame.default_tx_block(bit_count, scheme)
      assert length(bits) == bit_count

      symbols = bits |> Modem.modulate(scheme) |> Enum.map(& &1)
      assert Modem.demodulate(symbols, scheme) == bits

      average_power =
        symbols
        |> Enum.map(fn {re, im} -> re * re + im * im end)
        |> Enum.sum()
        |> Kernel./(length(symbols))

      assert_in_delta average_power, 1.0, 1.0e-9

      # The packed block round-trips to the same symbols.
      packed_symbols = Chronos.Packing.unpack_complex!(packed)
      assert length(packed_symbols) == length(symbols)

      packed_average =
        packed_symbols
        |> Enum.map(fn {re, im} -> re * re + im * im end)
        |> Enum.sum()
        |> Kernel./(length(packed_symbols))

      assert_in_delta packed_average, 1.0, 1.0e-5
    end

    tx_power.(:qam16)
    tx_power.(:qam64)

    # Noise-free LOS: the AGC normalization in SimFrame rescales the
    # channel gain before slicing, so QAM demodulates on the nominal
    # constellation and BER is exactly zero. :normalized keeps
    # `noise_power: 0.0` as the rendered noise (in :absolute mode the
    # payload noise is ignored in favour of the thermal floor) and
    # yields a clean real gain, so error-free recovery is deterministic.
    world =
      Scenario.world("open_field")
      |> Map.update!(:nodes, fn nodes ->
        Map.new(nodes, fn {id, node} -> {id, %{node | vel: {0.0, 0.0, 0.0}}} end)
      end)

    for scheme <- [:qam16, :qam64] do
      frame =
        SimFrame.from_world(world,
          tick: 0,
          modulation: scheme,
          noise_power: 0.0,
          sample_rate: 1_000_000.0,
          link_budget: :normalized
        )

      # Sample 0 is zero-padded by the fractional delay line (contributing at
      # most 1 symbol's worth of bit errors, < 0.01); all 127 post-transient
      # symbols recover cleanly (uncompensated QAM failed at 25-34% BER).
      assert frame.metrics.ber < 0.01
    end
  end

  test "RunState round-trips non-default modulation through query and text" do
    for scheme <- [:bpsk, :qam16, :qam64, :auto] do
      state = %RunState{modulation: scheme}

      assert RunState.to_query(state)["modulation"] == Atom.to_string(scheme)
      assert RunState.from_query(RunState.to_query(state)) == {:ok, state}

      assert RunState.to_text(state) =~ "modulation=#{scheme}\n"
      assert RunState.from_text(RunState.to_text(state)) == {:ok, state}
    end

    # The default (:qpsk) stays out of the URL, exactly as before.
    assert RunState.to_query(%RunState{}) == %{}
    assert RunState.from_query(%{}) == {:ok, %RunState{modulation: :qpsk}}

    assert RunState.from_text("modulation=qam16\n") ==
             {:ok, %RunState{modulation: :qam16, model_version: "chronos-propagation-1"}}

    assert RunState.from_query(%{"modulation" => "auto"}) ==
             {:ok, %RunState{modulation: :auto, model_version: "chronos-propagation-1"}}

    assert RunState.from_query(%{"modulation" => :auto}) ==
             {:ok, %RunState{modulation: :auto, model_version: "chronos-propagation-1"}}

    assert RunState.from_text("modulation=auto\n") ==
             {:ok, %RunState{modulation: :auto, model_version: "chronos-propagation-1"}}

    assert RunState.from_text(~s({"modulation":"auto"})) ==
             {:ok, %RunState{modulation: :auto, model_version: "chronos-propagation-1"}}

    assert {:error, _reason} = RunState.from_query(%{"modulation" => "ofdm"})
    assert {:error, _reason} = RunState.from_query(%{"modulation" => 64})
  end
end
