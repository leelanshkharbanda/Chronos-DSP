defmodule Chronos.LinkMeasurementTest do
  use ExUnit.Case, async: false

  alias Chronos.{LinkMeasurement, Metrics, Modem, Packing, SimFrame, World}
  alias Chronos.DSP.{Native, Reference}

  @sample_rate 48_000.0
  @relative [sample_rate: @sample_rate, link_budget: :normalized, noise_power: 0.001]

  setup do
    previous = Application.fetch_env(:chronos, :nif_loaded_override)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chronos, :nif_loaded_override, value)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)
  end

  test "10 m Friis and thermal references: calibrated Auto switches from 64-QAM to 16-QAM" do
    # Independent Friis and thermal reference, no calls into Channel.Physics.
    delay_samples = 10.0 * @sample_rate / 299_792_458.0
    friis_dbm = 20.0 * :math.log10(299_792_458.0 / (4.0 * :math.pi() * 10.0 * 2.4e9))
    noise_dbm = -174.0 + 10.0 * :math.log10(20.0e6) + 5.0
    # n=0 is outside the block. Each arrived sample is a weighted sum of two
    # independent unit-energy symbols; their squared weights add.
    finite_block_factor = 127.0 / 128.0 * ((1.0 - delay_samples) ** 2 + delay_samples ** 2)
    finite_block_db = 10.0 * :math.log10(finite_block_factor)

    for {loss, scheme} <- [{0.0, "qam64"}, {15.0, "qam16"}] do
      opts = [
        tick: 0,
        seed: 1,
        sample_rate: @sample_rate,
        carrier_freq_hz: 2_400_000_000,
        tx_power: 0,
        link_budget: :absolute,
        tx_gain_dbi: 0.0,
        rx_gain_dbi: 0.0,
        bandwidth_hz: 20_000_000.0,
        noise_figure_db: 5.0,
        cable_loss_db: loss,
        modulation: :auto,
        noise_power: 1.0
      ]

      for engine <- available_engines() do
        Application.put_env(:chronos, :nif_loaded_override, engine == :native)
        metrics = SimFrame.metrics(two_nodes(10.0), opts)
        radio = metrics.radio

        assert metrics.modulation == scheme
        assert metrics.path_count == 1
        assert metrics.rx_id == "rx"
        assert radio.engine == to_string(engine)
        assert radio.noise_seed == 1
        assert radio.power_unit == "dBm"
        assert radio.noise_model == "thermal_290k_plus_noise_figure"
        assert radio.requested_modulation == "auto"
        assert radio.channel_model == %{name: "geometric"}
        assert radio.estimator == "finite_block_iid_v1"
        assert radio.sample_count == 128
        assert radio.sample_rate_hz == @sample_rate
        assert radio.interval_s == 128 / @sample_rate

        assert_in_delta metrics.received_power_dbm, friis_dbm - loss, 1.0e-9
        assert_in_delta metrics.noise_power_dbm, noise_dbm, 1.0e-9
        assert_in_delta metrics.snr_db, friis_dbm - loss - noise_dbm, 1.0e-9
        assert_in_delta radio.path_power_sum, friis_dbm - loss, 1.0e-9
        assert_in_delta radio.expected_noise_power, noise_dbm, 1.0e-9

        assert_in_delta radio.expected_clean_signal_power,
                        friis_dbm - loss + finite_block_db,
                        1.0e-9

        assert_in_delta radio.selection_snr_db,
                        friis_dbm - loss + finite_block_db - noise_dbm,
                        1.0e-9

        assert radio.estimated_snr_db == radio.selection_snr_db

        assert_in_delta radio.observed_block_power,
                        10.0 + 10.0 * :math.log10(metrics.received_power),
                        1.0e-9

        reseeded = SimFrame.metrics(two_nodes(10.0), Keyword.put(opts, :seed, 13)).radio
        assert reseeded.selection_snr_db == radio.selection_snr_db
        refute reseeded.observed_block_power == radio.observed_block_power
      end
    end
  end

  test "equal path-power sums can produce reinforcement or cancellation from explicit phases" do
    # Same delays and gains; phase is the *only* changed input. Frequency and
    # path delay alone would incorrectly give the same prediction in both cases.
    for {phase, expected_power, selection} <- [
          {0.0, 1.0, :qam64},
          {:math.pi(), 0.0, :bpsk}
        ] do
      paths = [path(0, 0.5, 0.0), path(0, 0.5, phase)]
      estimate = LinkMeasurement.estimate(paths, 8, @relative)
      assert estimate.path_sum == 0.5
      assert estimate.clean == expected_power
      assert LinkMeasurement.select(estimate) == selection
      assert_clean_renderers_match(paths, 8, expected_power)
    end
  end

  test "echo startup/window, interpolation, and Doppler have independent expected values" do
    # Different delay indices: first two output samples see one tap, six see
    # two distinct input symbols. For a constant tone the overlapping portion
    # instead cancels; here the quantity is expected over independent symbols.
    for {paths, count, expected} <- [
          {[path(0, 0.5, 0.0), path(2, 0.5, :math.pi())], 8, (2 * 0.25 + 6 * 0.5) / 8},
          # A fractional echo: n=0 is zero, then y=.5x[n]+.5x[n-1].
          {[path(0.5, 1.0, 0.0)], 8, 7 * 0.5 / 8},
          # Quarter cycle per sample: |.5 + .5 exp(j θ)|² cycles as 1,.5,0,.5.
          {[path(0, 0.5, 0.0), path(0, 0.5, 0.0, @sample_rate / 4)], 8, 0.5},
          # A late path still has standalone path power but never contributes.
          {[path(8, 1.0, 0.0)], 8, 0.0}
        ] do
      assert_in_delta LinkMeasurement.estimate(paths, count, @relative).clean, expected, 1.0e-12
      assert_clean_renderers_match(paths, count, expected)
    end
  end

  test "selection boundaries are inclusive, independent of the payload and noise draw" do
    for {threshold, lower, upper} <- [
          {10.0, :bpsk, :qpsk},
          {16.5, :qpsk, :qam16},
          {22.5, :qam16, :qam64}
        ] do
      assert Modem.select_amc(threshold) == upper

      for {offset, scheme} <- [{-0.001, lower}, {0.0, upper}, {0.001, upper}] do
        snr = threshold + offset
        noise = :math.pow(10, -snr / 10.0)
        opts = Keyword.put(@relative, :noise_power, noise)
        estimate = LinkMeasurement.estimate([path(0, 1.0, 0.0)], 128, opts)
        assert_in_delta estimate.snr_db, snr, 1.0e-12
        assert LinkMeasurement.select(estimate) == scheme
      end
    end
  end

  test "noise-only, noise-free, no-receiver, and fixed-mode output distinguish state without NaN" do
    no_tx =
      World.new()
      |> World.add_node(%World.Node{
        id: :rx,
        type: :rx,
        pos: {0.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    opts = [tick: 3, seed: 1, modulation: :auto] ++ @relative

    for engine <- available_engines() do
      Application.put_env(:chronos, :nif_loaded_override, engine == :native)
      only_noise = SimFrame.metrics(no_tx, opts)
      assert only_noise.modulation == "bpsk"
      assert only_noise.radio.power_unit == "relative_linear"
      assert only_noise.radio.expected_clean_signal_power == 0.0
      assert only_noise.radio.path_power_sum == 0.0
      assert only_noise.radio.snr_state == "no_signal"
      assert only_noise.radio.selection_snr_db == nil
      assert only_noise.radio.expected_noise_power == 0.001
      assert only_noise.radio.noise_seed == 4
      assert only_noise.radio.engine == to_string(engine)
      # Mean squared complex AWGN over 128 samples has std ≈ P/sqrt(128).
      assert_in_delta only_noise.radio.observed_block_power, 0.001, 0.00036
      refute Map.has_key?(only_noise, :noise_power_dbm)
      refute Map.has_key?(only_noise, :received_power_dbm)

      quiet_opts = Keyword.put(opts, :noise_power, 0.0)
      quiet = SimFrame.metrics(no_tx, quiet_opts)
      assert quiet.modulation == "bpsk"
      assert quiet.radio.observed_block_power == 0.0
      assert quiet.radio.snr_state == "no_signal"
      assert quiet.radio.selection_snr_db == nil

      clean = SimFrame.metrics(two_nodes(1.0), quiet_opts)
      assert clean.modulation == "qam64"
      assert clean.radio.snr_state == "noise_free"
      assert clean.radio.selection_snr_db == nil
      assert clean.radio.expected_noise_power == 0.0
      assert clean.radio.expected_clean_signal_power > 0.0
      assert clean.radio.observed_block_power > 0.0
      assert {:ok, _} = Jason.encode(clean)

      no_receiver = SimFrame.metrics(World.new(), quiet_opts).radio
      assert no_receiver.snr_state == "no_receiver"
      assert no_receiver.engine == nil
      assert no_receiver.sample_count == 0
      assert no_receiver.observed_block_power == nil

      fixed_opts = opts |> Keyword.put(:link_budget, :physical) |> Keyword.put(:modulation, :qpsk)
      fixed = SimFrame.metrics(two_nodes(1.0), fixed_opts)
      assert fixed.radio.power_unit == "relative_linear"
      assert fixed.radio.requested_modulation == "qpsk"
      assert fixed.radio.estimated_snr_db != nil
      assert fixed.radio.selection_snr_db == nil
      refute Map.has_key?(fixed, :noise_power_dbm)
      refute Map.has_key?(fixed, :received_power_dbm)
    end
  end

  # The canonical unit impulses give each column of the linear filter for
  # *either* renderer. Summing column energies gives E[|output|²] for unit
  # input covariance without using the estimator's grouping/interpolation code.
  defp assert_clean_renderers_match(paths, count, expected) do
    paths_bin = Packing.pack_paths(paths)

    for engine <- available_engines() do
      render =
        case engine do
          :native -> &Native.render_rx_block/5
          :reference -> &Reference.render_rx_block/5
        end

      observed =
        Enum.sum(
          for pos <- 0..(count - 1) do
            tx =
              Enum.map(0..(count - 1), fn i -> {if(i == pos, do: 1.0, else: 0.0), 0.0} end)

            tx
            |> Packing.pack_complex()
            |> render.(paths_bin, @sample_rate, 0.0, 1)
            |> Packing.unpack_complex!()
            |> Metrics.received_power()
          end
        )

      assert_in_delta observed, expected, 1.0e-6
    end
  end

  defp available_engines do
    if Native.nif_loaded() do
      [:reference, :native]
    else
      refute System.get_env("CHRONOS_REQUIRE_NATIVE_TEST") == "1", "native NIF must actually load"
      [:reference]
    end
  catch
    :error, :nif_not_loaded ->
      refute System.get_env("CHRONOS_REQUIRE_NATIVE_TEST") == "1", "native NIF must actually load"
      [:reference]
  end

  defp path(delay_samples, gain, phase, doppler \\ 0.0) do
    %{delay_s: delay_samples / @sample_rate, gain: gain, phase: phase, doppler_hz: doppler}
  end

  defp two_nodes(distance) do
    World.new()
    |> World.add_node(%World.Node{
      id: :tx,
      type: :tx,
      pos: {-distance / 2.0, 0.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
    |> World.add_node(%World.Node{
      id: :rx,
      type: :rx,
      pos: {distance / 2.0, 0.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
  end
end
