defmodule Chronos.LinkBudgetTest do
  @moduledoc """
  Friis link-budget terms behind the opt-in `:physical` mode (issue #63).

  The `:normalized` mode keeps the historical one-metre unit-gain
  amplitude `1 / d`; the simulator surfaces default to `:absolute`. The
  fixtures are the locked numbers from `docs/design/physics-depth.md` §3.
  """
  use ExUnit.Case, async: true

  alias Chronos.Channel
  alias Chronos.Channel.Physics
  alias Chronos.Scenario
  alias Chronos.SimFrame

  @base_opts [tick: 0, seed: 7, sample_rate: 48_000.0, noise_power: 0.01, tx_power: 10]

  defp amplitude_gain(dbi), do: :math.pow(10.0, dbi / 10.0)
  defp antenna_amplitude(gt, gr), do: :math.sqrt(amplitude_gain(gt) * amplitude_gain(gr))

  test "the absolute default is bit-identical to an explicit :absolute render" do
    world = Scenario.world("orbit")

    default = SimFrame.metrics(world, @base_opts)
    explicit = SimFrame.metrics(world, Keyword.put(@base_opts, :link_budget, :absolute))
    normalized = SimFrame.metrics(world, Keyword.put(@base_opts, :link_budget, :normalized))

    assert default == explicit
    assert default.link_budget_mode == "absolute"
    assert default.tx_gain_dbi == 0.0
    assert default.rx_gain_dbi == 0.0
    assert normalized.link_budget_mode == "normalized"
    refute Map.has_key?(normalized, :snr_db)

    assert SimFrame.metrics_and_dsp(world, @base_opts) ==
             SimFrame.metrics_and_dsp(world, Keyword.put(@base_opts, :link_budget, :absolute))
  end

  test "normalized free-space amplitude is exactly the pre-#63 1/d" do
    assert Physics.free_space_gain(4.0) == 0.25
    assert Physics.free_space_gain(4.0, []) == 0.25
    assert Physics.free_space_gain(4.0, link_budget: :normalized) == 0.25

    # Non-positive distances keep the historical unit gain in both modes.
    assert Physics.free_space_gain(0.0, link_budget: :normalized) == 1.0
    assert Physics.free_space_gain(0.0, link_budget: :physical) == 1.0

    # path_gain keeps the old composition exactly in the default mode.
    opts = [tx_power: 10]

    assert Physics.path_gain(2.0, 3.0, opts) ==
             1.0 / 2.0 * Physics.db_to_linear(-3.0) * Physics.tx_gain(opts) *
               Physics.global_gain(opts)

    # Fixed channel fixture (open field, 4 m LOS at tick 0): the pre-#63
    # normalized path is exactly 1/4 with zero Doppler.
    assert [%Chronos.Channel.Path{kind: :los, gain: 0.25, doppler_hz: doppler}] =
             Channel.paths_for_rx!(Scenario.world("open_field"), :rx1, [])

    assert doppler == 0.0
  end

  test "FSPL fixtures at 2.4 GHz: 40.0520 / 46.0726 / 60.0520 / 80.0520 dB" do
    for {distance, expected} <- [
          {1.0, 40.0520},
          {2.0, 46.0726},
          {10.0, 60.0520},
          {100.0, 80.0520}
        ] do
      assert_in_delta Physics.fspl_db(distance, []), expected, 5.0e-5
    end

    assert Physics.fspl_db(0.0, []) == 0.0
  end

  test "FSPL grows by 6.0206 dB per distance doubling" do
    for distance <- [0.5, 1.0, 2.0, 10.0, 100.0] do
      delta = Physics.fspl_db(2.0 * distance, []) - Physics.fspl_db(distance, [])
      assert_in_delta delta, 6.0206, 5.0e-5
    end
  end

  test "FSPL depends only on distance and frequency, not on the link-budget mode or gains" do
    assert Physics.fspl_db(10.0, link_budget: :physical, tx_gain_dbi: 6.0, rx_gain_dbi: -3.0) ==
             Physics.fspl_db(10.0, [])

    assert_in_delta Physics.fspl_db(10.0, carrier_freq_hz: 4.8e9),
                    Physics.fspl_db(10.0, []) + 6.0206,
                    5.0e-5
  end

  test "Friis link example: Pt = 20 dBm, Gt = Gr = 0 dBi, d = 10 m => Pr = -40.0520 dBm" do
    pr_dbm =
      Physics.tx_power_dbm(tx_power: 20) - Physics.fspl_db(10.0, []) +
        Physics.tx_gain_dbi([]) + Physics.rx_gain_dbi([])

    assert_in_delta pr_dbm, -40.0520, 5.0e-5
  end

  test "physical mode replaces 1/d with (lambda / 4 pi d) * sqrt(Gt Gr)" do
    distance = 10.0
    lambda = Physics.wavelength([])
    normalized = Physics.free_space_gain(distance, link_budget: :normalized)

    for {gt, gr} <- [{0.0, 0.0}, {6.0, 0.0}, {0.0, -3.0}, {3.0, 3.0}] do
      opts = [link_budget: :physical, tx_gain_dbi: gt, rx_gain_dbi: gr]
      expected = lambda / (4.0 * :math.pi() * distance) * antenna_amplitude(gt, gr)

      assert_in_delta Physics.free_space_gain(distance, opts), expected, expected * 1.0e-12

      # The ratio to normalized is distance-independent: lambda/(4 pi) * sqrt(Gt Gr).
      assert_in_delta Physics.free_space_gain(distance, opts) / normalized,
                      lambda / (4.0 * :math.pi()) * antenna_amplitude(gt, gr),
                      1.0e-12
    end
  end

  test "antenna amplitude gain: +20 dB is 10x, -20 dB is 0.1x, pairs multiply" do
    assert Physics.antenna_gain([]) == 1.0
    assert_in_delta Physics.antenna_gain(tx_gain_dbi: 20.0), 10.0, 1.0e-12
    assert_in_delta Physics.antenna_gain(tx_gain_dbi: -20.0), 0.1, 1.0e-12
    assert_in_delta Physics.antenna_gain(tx_gain_dbi: 10.0, rx_gain_dbi: 10.0), 10.0, 1.0e-12
  end

  test "physical mode composes with the existing tx_power factor" do
    base = Physics.path_gain(10.0, 0.0, link_budget: :physical)
    boosted = Physics.path_gain(10.0, 0.0, link_budget: :physical, tx_power: 20)

    # +10 dBm is a sqrt(10) amplitude factor.
    assert_in_delta boosted / base, :math.pow(10.0, 0.5), 1.0e-12
  end

  test "physical mode flows through every channel path model" do
    world = Scenario.world("orbit")
    normalized = Channel.paths_for_rx!(world, :rx1, [])

    physical =
      Channel.paths_for_rx!(world, :rx1,
        link_budget: :physical,
        tx_gain_dbi: 3.0,
        rx_gain_dbi: 3.0
      )

    assert length(normalized) == length(physical)

    expected_ratio =
      Physics.wavelength([]) / (4.0 * :math.pi()) * antenna_amplitude(3.0, 3.0)

    for {n, p} <- Enum.zip(normalized, physical) do
      assert p.kind == n.kind
      assert_in_delta p.gain / n.gain, expected_ratio, 1.0e-12
    end
  end

  test "SimFrame reports the mode and antenna gains it was given" do
    world = Scenario.world("open_field")
    opts = Keyword.merge(@base_opts, link_budget: :physical, tx_gain_dbi: 6.0, rx_gain_dbi: -3.0)
    metrics = SimFrame.metrics(world, opts)

    assert metrics.link_budget_mode == "physical"
    assert metrics.tx_gain_dbi == 6.0
    assert metrics.rx_gain_dbi == -3.0

    # First TX-RX separation in open_field is 4 m at tick 0.
    assert_in_delta metrics.fspl_db, 52.0932, 5.0e-5
  end

  test "invalid link-budget options raise uniformly from Channel and SimFrame" do
    world = Scenario.world("open_field")

    for opts <- [
          [link_budget: :bogus],
          [link_budget: "physical"],
          [link_budget: nil],
          [tx_gain_dbi: "3"],
          [tx_gain_dbi: nil],
          [tx_gain_dbi: 1001.0],
          [rx_gain_dbi: -1001.0],
          [noise_figure_db: -1.0],
          [noise_figure_db: 101.0],
          [noise_figure_db: "5"],
          [noise_figure_db: nil],
          [bandwidth_hz: 0.0],
          [bandwidth_hz: -1.0],
          [bandwidth_hz: 1.0e13],
          [bandwidth_hz: "20e6"],
          [bandwidth_hz: nil],
          [cable_loss_db: -0.1],
          [cable_loss_db: 1000.1],
          [cable_loss_db: "2"],
          [cable_loss_db: nil]
        ] do
      assert_raise ArgumentError, fn -> Channel.paths_for_rx!(world, :rx1, opts) end
      assert_raise ArgumentError, fn -> SimFrame.metrics(world, [tick: 0] ++ opts) end
    end
  end

  test "absolute noise power: -174 + 10 log10(B) + NF" do
    # 20 MHz, NF 5 dB: -174 + 73.0103 + 5 = -95.9897 dBm (~ -96 dBm).
    assert_in_delta Physics.noise_power_dbm(bandwidth_hz: 20_000_000, noise_figure_db: 5.0),
                    -96.0,
                    0.02

    assert_in_delta Physics.noise_power_dbm(bandwidth_hz: 1_000_000, noise_figure_db: 0.0),
                    -174.0 + 60.0,
                    5.0e-5

    # The bandwidth defaults to the sample rate, and the noise figure to 5 dB.
    assert Physics.noise_power_dbm(sample_rate: 20_000_000) ==
             Physics.noise_power_dbm(bandwidth_hz: 20_000_000, noise_figure_db: 5.0)
  end

  test "absolute received power: Pt + Gt + Gr - FSPL - cable loss" do
    # The #63 link example: Pt = 20 dBm, Gt = Gr = 0 dBi, d = 10 m.
    assert_in_delta Physics.received_power_dbm(10.0, tx_power: 20, cable_loss_db: 0.0),
                    -40.0520,
                    5.0e-5

    # Cable loss is a loss, and antenna gains add.
    base = Physics.received_power_dbm(10.0, tx_power: 20, cable_loss_db: 0.0)

    assert_in_delta Physics.received_power_dbm(10.0, tx_power: 20, cable_loss_db: 2.0),
                    base - 2.0,
                    1.0e-12

    assert_in_delta Physics.received_power_dbm(10.0,
                      tx_power: 20,
                      cable_loss_db: 0.0,
                      tx_gain_dbi: 3.0,
                      rx_gain_dbi: -1.0
                    ),
                    base + 2.0,
                    1.0e-12

    # An extra path loss composes the same way.
    assert_in_delta Physics.received_power_dbm(10.0, 6.0, tx_power: 20, cable_loss_db: 0.0),
                    base - 6.0,
                    1.0e-12
  end

  test "aggregate power sums mW: two equal paths are 10 log10(2) = 3.0103 dB above one" do
    one = -40.0520
    two = Physics.aggregate_power_dbm([one, one])

    assert_in_delta two - one, 3.0103, 5.0e-5
    assert_in_delta two, one + 10.0 * :math.log10(2.0), 1.0e-12
    assert Physics.aggregate_power_dbm([]) == nil
    assert Physics.aggregate_power_dbm([nil, nil]) == nil
  end

  test "SNR is received power minus noise power" do
    opts = [bandwidth_hz: 20_000_000, noise_figure_db: 5.0]
    received = Physics.received_power_dbm(10.0, tx_power: 20, cable_loss_db: 0.0)
    noise = Physics.noise_power_dbm(opts)

    assert Physics.snr_db(received, opts) == received - noise
    assert Physics.snr_db(nil, opts) == nil
  end

  test "absolute mode implies the physical Friis spreading" do
    for {gt, gr} <- [{0.0, 0.0}, {6.0, -3.0}] do
      opts = [tx_gain_dbi: gt, rx_gain_dbi: gr]

      assert Physics.free_space_gain(10.0, [link_budget: :absolute] ++ opts) ==
               Physics.free_space_gain(10.0, [link_budget: :physical] ++ opts)
    end
  end

  test "SimFrame exposes the absolute readout only in absolute mode" do
    world = Scenario.world("open_field")

    absolute =
      SimFrame.metrics(
        world,
        Keyword.merge(@base_opts, link_budget: :absolute, sample_rate: 20_000_000)
      )

    assert absolute.link_budget_mode == "absolute"
    assert_in_delta absolute.noise_power_dbm, -95.9897, 5.0e-5

    # 4 m open-field LOS: FSPL(4 m) = 52.0932 dB, Pt = 10 dBm, cable 2 dB.
    assert_in_delta absolute.received_power_dbm, 10.0 - 52.0932 - 2.0, 5.0e-5

    assert_in_delta absolute.snr_db,
                    absolute.received_power_dbm - absolute.noise_power_dbm,
                    1.0e-12

    assert [path_power] = absolute.path_received_power_dbm
    assert_in_delta path_power, absolute.received_power_dbm, 1.0e-12
    assert [path_snr] = absolute.path_snr_db
    assert_in_delta path_snr, absolute.snr_db, 1.0e-12

    for mode <- [:normalized, :physical] do
      metrics = SimFrame.metrics(world, Keyword.put(@base_opts, :link_budget, mode))

      for key <- [:received_power_dbm, :noise_power_dbm, :snr_db] do
        refute Map.has_key?(metrics, key)
      end
    end
  end

  test "negative and zero antenna gains are valid" do
    world = Scenario.world("open_field")

    for opts <- [[tx_gain_dbi: -10.0], [rx_gain_dbi: -10.0], [tx_gain_dbi: 0, rx_gain_dbi: 0]] do
      assert is_list(Channel.paths_for_rx!(world, :rx1, opts))
    end
  end

  test "aggregate_power_dbm and path_power_dbm handle extreme underflow without ArithmeticError" do
    # -5000 dBm would underflow 10^(dbm/10) to 0.0 without log-sum-exp shifting.
    assert_in_delta Physics.aggregate_power_dbm([-5000.0, -5000.0]), -4996.9897, 5.0e-5
    # gain / global would underflow to 0.0 for 1e-250 / 1e100 without subtracting logs.
    power = Physics.path_power_dbm(1.0e-250, global_gain: 1.0e100, cable_loss_db: 0.0)
    assert_in_delta power, 10.0 + 20.0 * (-250.0 - 100.0), 1.0e-9
  end

  test "SimFrame absolute mode sums multipath power in mW on orbit" do
    world = Scenario.world("orbit")

    metrics =
      SimFrame.metrics(
        world,
        Keyword.merge(@base_opts, link_budget: :absolute, sample_rate: 48_000)
      )

    assert length(metrics.path_received_power_dbm) > 1

    assert_in_delta metrics.received_power_dbm,
                    Physics.aggregate_power_dbm(metrics.path_received_power_dbm),
                    1.0e-12

    assert_in_delta metrics.snr_db,
                    metrics.received_power_dbm - metrics.noise_power_dbm,
                    1.0e-12
  end
end
