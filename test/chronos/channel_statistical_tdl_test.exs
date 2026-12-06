defmodule Chronos.Channel.StatisticalTDLTest do
  use ExUnit.Case, async: true

  alias Chronos.Channel
  alias Chronos.Channel.Path
  alias Chronos.Channel.Physics
  alias Chronos.Channel.StatisticalTDL
  alias Chronos.DSP
  alias Chronos.DSP.Reference
  alias Chronos.Geometry
  alias Chronos.Packing
  alias Chronos.SampleRate
  alias Chronos.World

  @pi :math.pi()

  defp world do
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
      pos: {10.0, 0.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
  end

  defp blocked_world do
    world()
    |> World.add_wall(%World.Wall{
      id: :blocker,
      vertices: [
        {5.0, -2.0, -2.0},
        {5.0, 2.0, -2.0},
        {5.0, 2.0, 2.0},
        {5.0, -2.0, 2.0}
      ],
      normal: {1.0, 0.0, 0.0},
      attenuation_db: 10.0
    })
  end

  describe "ITU-R M.1225 profile tables" do
    test "all four profiles are exposed" do
      assert StatisticalTDL.profiles() == [:indoor_a, :indoor_b, :pedestrian_a, :vehicular_a]
    end

    test "Indoor A taps are the M.1225 values" do
      assert StatisticalTDL.taps(:indoor_a) == [
               {0.0, 0.0},
               {50.0, -3.0},
               {110.0, -10.0},
               {170.0, -18.0},
               {290.0, -26.0},
               {310.0, -32.0}
             ]
    end

    test "Indoor B taps are the M.1225 values" do
      assert StatisticalTDL.taps(:indoor_b) == [
               {0.0, 0.0},
               {100.0, -3.6},
               {200.0, -7.2},
               {300.0, -10.8},
               {500.0, -18.0},
               {700.0, -25.2}
             ]
    end

    test "Pedestrian A taps are the M.1225 values" do
      assert StatisticalTDL.taps(:pedestrian_a) == [
               {0.0, 0.0},
               {110.0, -9.7},
               {190.0, -19.2},
               {410.0, -22.8}
             ]
    end

    test "Vehicular A taps are the M.1225 values" do
      assert StatisticalTDL.taps(:vehicular_a) == [
               {0.0, 0.0},
               {310.0, -1.0},
               {710.0, -9.0},
               {1090.0, -10.0},
               {1730.0, -15.0},
               {2510.0, -20.0}
             ]
    end

    test "the strongest tap is 0 dB in every profile" do
      for profile <- StatisticalTDL.profiles() do
        assert [{delay_ns, power_db} | _] = StatisticalTDL.taps(profile)
        assert delay_ns == 0.0
        assert power_db == 0.0
      end
    end

    test "Doppler spectrum and ITU test speed per profile" do
      assert StatisticalTDL.doppler_spectrum(:indoor_a) == :flat
      assert StatisticalTDL.doppler_spectrum(:indoor_b) == :flat
      assert StatisticalTDL.doppler_spectrum(:pedestrian_a) == :classical
      assert StatisticalTDL.doppler_spectrum(:vehicular_a) == :classical

      assert StatisticalTDL.speed_kmh(:indoor_a) == 3.0
      assert StatisticalTDL.speed_kmh(:indoor_b) == 3.0
      assert StatisticalTDL.speed_kmh(:pedestrian_a) == 3.0
      assert StatisticalTDL.speed_kmh(:vehicular_a) == 70.0
    end

    test "unknown profiles raise" do
      assert_raise ArgumentError, fn -> StatisticalTDL.profile(:bogus) end
      assert_raise ArgumentError, fn -> StatisticalTDL.taps("indoor_a") end
    end
  end

  describe "rms delay spread fixtures" do
    test "matches the locked values" do
      fixtures = [
        indoor_a: 37.03,
        indoor_b: 99.25,
        pedestrian_a: 45.99,
        vehicular_a: 370.39
      ]

      for {profile, expected_ns} <- fixtures do
        assert_in_delta StatisticalTDL.rms_delay_spread_ns(profile), expected_ns, 0.05
      end
    end
  end

  describe "channel_model option" do
    test "defaults to :geometric and parses statistical profiles" do
      assert StatisticalTDL.channel_model([]) == :geometric
      assert StatisticalTDL.channel_model(channel_model: :geometric) == :geometric

      assert StatisticalTDL.channel_model(channel_model: {:statistical, :indoor_a}) ==
               {:statistical, :indoor_a}

      assert StatisticalTDL.delay_scale([]) == 1.0
      assert StatisticalTDL.seed([]) == 1
    end

    test "the default :geometric output is unchanged" do
      world = blocked_world()

      {:ok, default} = Channel.paths_for_rx(world, :rx1, speed_of_light: 1.0)

      {:ok, explicit} =
        Channel.paths_for_rx(world, :rx1, speed_of_light: 1.0, channel_model: :geometric)

      assert default == explicit
      assert Enum.any?(default, &(&1.kind in [:los, :reflection, :transmission, :diffraction]))
    end

    test "invalid channel_model and delay_scale values raise" do
      invalid = [
        [channel_model: :bogus],
        [channel_model: {:statistical, :bogus}],
        [channel_model: {:statistical}],
        [channel_model: "statistical"],
        [channel_model: nil],
        [delay_scale: 0.0],
        [delay_scale: -1.0],
        [delay_scale: 0.05],
        [delay_scale: 1000.1],
        [delay_scale: "1.0"],
        [delay_scale: nil],
        [channel_model: {:statistical, :indoor_a}, seed: -1],
        [channel_model: {:statistical, :indoor_a}, seed: 1.5],
        [channel_model: {:statistical, :indoor_a}, seed: "1"]
      ]

      for opts <- invalid do
        assert_raise ArgumentError, fn -> Channel.paths_for_rx(world(), :rx1, opts) end
      end
    end

    test "a finite positive delay_scale is accepted" do
      assert StatisticalTDL.default_delay_scale() == 1.0
      assert StatisticalTDL.delay_scale_range() == {0.1, 1000.0}

      for scale <- [0.1, 0.5, 1.0, 4.0, 1000.0] do
        assert StatisticalTDL.valid_delay_scale?(scale)

        assert {:ok, paths} =
                 Channel.paths_for_rx(world(), :rx1,
                   channel_model: {:statistical, :indoor_a},
                   delay_scale: scale
                 )

        assert paths != []
      end

      for scale <- [0.0, -1.0, 0.099, 1000.001, "1.0", nil] do
        refute StatisticalTDL.valid_delay_scale?(scale)
      end
    end

    test "the statistical builder rejects the geometric mode" do
      world = world()
      tx = World.node(world, :tx1)
      rx = World.node(world, :rx1)

      assert_raise ArgumentError, fn ->
        StatisticalTDL.paths([tx], rx, channel_model: :geometric)
      end
    end

    test "a zero seed still produces taps" do
      paths =
        Channel.paths_for_rx!(world(), :rx1,
          channel_model: {:statistical, :indoor_a},
          seed: 0
        )

      assert length(paths) == length(StatisticalTDL.taps(:indoor_a))
    end
  end

  describe "tap composition" do
    test "taps are built from the geometric reference distance and delay" do
      world = world()
      tx = World.node(world, :tx1)
      rx = World.node(world, :rx1)

      opts = [channel_model: {:statistical, :indoor_b}, seed: 3, delay_scale: 2.0]
      {:ok, paths} = Channel.paths_for_rx(world, :rx1, opts)

      distance = Geometry.distance(tx.pos, rx.pos)
      reference_delay = distance / Physics.speed_of_light(opts)
      reference_gain = Physics.path_gain(distance, 0.0, opts)

      assert length(paths) == length(StatisticalTDL.taps(:indoor_b))

      for {{delay_ns, power_db}, path} <- Enum.zip(StatisticalTDL.taps(:indoor_b), paths) do
        assert_in_delta path.delay_s, reference_delay + delay_ns * 1.0e-9 * 2.0, 1.0e-18
        assert_in_delta path.gain, reference_gain * Physics.db_to_linear(power_db), 1.0e-12
        assert_in_delta path.phase, Physics.path_phase(path.delay_s, opts), 1.0e-12
        assert path.phase >= -@pi and path.phase <= @pi
      end
    end

    test "the strongest tap keeps the reference gain at the reference delay" do
      world = world()
      tx = World.node(world, :tx1)
      rx = World.node(world, :rx1)
      opts = [channel_model: {:statistical, :vehicular_a}]

      {:ok, [strongest | _]} = Channel.paths_for_rx(world, :rx1, opts)

      distance = Geometry.distance(tx.pos, rx.pos)
      assert strongest.delay_s == distance / Physics.speed_of_light(opts)
      assert strongest.gain == Physics.path_gain(distance, 0.0, opts)
    end

    test "the default delay scale is exactly 1.0" do
      world = world()
      opts = [channel_model: {:statistical, :pedestrian_a}, seed: 5]

      assert Channel.paths_for_rx!(world, :rx1, opts) ==
               Channel.paths_for_rx!(world, :rx1, Keyword.put(opts, :delay_scale, 1.0))
    end

    test "delay_scale stretches only the excess delays" do
      world = world()
      opts = [channel_model: {:statistical, :pedestrian_a}, seed: 5]

      plain = Channel.paths_for_rx!(world, :rx1, opts)
      scaled = Channel.paths_for_rx!(world, :rx1, Keyword.put(opts, :delay_scale, 4.0))

      for {a, b} <- Enum.zip(plain, scaled) do
        assert_in_delta b.delay_s - a.delay_s,
                        3.0 * (a.delay_s - 10.0 / Physics.speed_of_light(opts)),
                        1.0e-18

        assert a.gain == b.gain
        assert a.doppler_hz == b.doppler_hz
      end
    end

    test "the path cap keeps the strongest tap" do
      {:ok, [path]} =
        Channel.paths_for_rx(world(), :rx1,
          channel_model: {:statistical, :indoor_a},
          max_paths: 1
        )

      [reference_path | _] =
        Channel.paths_for_rx!(world(), :rx1, channel_model: {:statistical, :indoor_a})

      assert path == reference_path
    end

    test "every TX-RX pair gets the profile taps, walls or not" do
      opts = [channel_model: {:statistical, :pedestrian_a}, max_paths: 64]

      {:ok, open_paths} = Channel.paths_for_rx(world(), :rx1, opts)
      {:ok, blocked_paths} = Channel.paths_for_rx(blocked_world(), :rx1, opts)

      assert length(open_paths) == 4
      assert blocked_paths == open_paths
      assert Enum.all?(blocked_paths, &(&1.kind == :statistical))
    end

    test "multiple transmitters each contribute a full tap set" do
      world =
        world()
        |> World.add_node(%World.Node{
          id: :tx2,
          type: :tx,
          pos: {0.0, 3.0, 0.0},
          vel: {0.0, 0.0, 0.0}
        })

      {:ok, paths} =
        Channel.paths_for_rx(world, :rx1,
          channel_model: {:statistical, :indoor_a},
          max_paths: 64
        )

      assert length(paths) == 2 * length(StatisticalTDL.taps(:indoor_a))
    end
  end

  describe "seeded Doppler draws" do
    test "same seed gives identical taps; different seeds change Doppler draws" do
      opts = [channel_model: {:statistical, :vehicular_a}, seed: 7]
      world = world()

      {:ok, first} = Channel.paths_for_rx(world, :rx1, opts)
      {:ok, second} = Channel.paths_for_rx(world, :rx1, opts)
      {:ok, other_seed} = Channel.paths_for_rx(world, :rx1, Keyword.put(opts, :seed, 8))

      assert first == second

      refute Enum.map(first, & &1.doppler_hz) == Enum.map(other_seed, & &1.doppler_hz)

      assert Enum.map(first, &{&1.delay_s, &1.gain}) ==
               Enum.map(other_seed, &{&1.delay_s, &1.gain})
    end

    test "repeated direct calls are deterministic" do
      world = world()
      tx = World.node(world, :tx1)
      rx = World.node(world, :rx1)
      opts = [channel_model: {:statistical, :indoor_b}, seed: 11]

      assert StatisticalTDL.paths([tx], rx, opts) == StatisticalTDL.paths([tx], rx, opts)
    end

    test "the stream advances across TX-RX pairs" do
      world = world()
      tx = World.node(world, :tx1)
      rx = World.node(world, :rx1)
      opts = [channel_model: {:statistical, :pedestrian_a}, seed: 2]

      paths = StatisticalTDL.paths([tx, tx], rx, opts)
      {first_set, second_set} = Enum.split(paths, 4)

      assert length(paths) == 8
      refute Enum.map(first_set, & &1.doppler_hz) == Enum.map(second_set, & &1.doppler_hz)
    end

    test "Flat and Classical map the same uniform draw per the locked formulas" do
      world = world()
      tx = World.node(world, :tx1)
      rx = World.node(world, :rx1)
      opts = [seed: 123]
      max_doppler = 3.0 / 3.6 / Physics.wavelength(opts)

      flat = StatisticalTDL.paths([tx], rx, [channel_model: {:statistical, :indoor_a}] ++ opts)

      classical =
        StatisticalTDL.paths([tx], rx, [channel_model: {:statistical, :pedestrian_a}] ++ opts)

      for {flat_path, classical_path} <- Enum.zip(Enum.take(flat, 4), classical) do
        u = (flat_path.doppler_hz / max_doppler + 1.0) / 2.0
        expected = max_doppler * :math.sin(@pi * (u - 0.5))
        assert_in_delta classical_path.doppler_hz, expected, 1.0e-9
      end
    end

    test "Doppler draws stay inside the profile maximum" do
      for profile <- StatisticalTDL.profiles() do
        opts = [channel_model: {:statistical, profile}, seed: 42]
        paths = Channel.paths_for_rx!(world(), :rx1, opts)
        max_doppler = StatisticalTDL.speed_kmh(profile) / 3.6 / Physics.wavelength(opts)

        assert Enum.all?(paths, &(abs(&1.doppler_hz) <= max_doppler + 1.0e-9))
      end
    end
  end

  describe "packing and DSP" do
    test "statistical paths pack as 24-byte records with phase and render" do
      {:ok, paths} = Channel.paths_for_rx(world(), :rx1, channel_model: {:statistical, :indoor_a})

      for path <- paths do
        assert %Path{kind: :statistical, bounces: 0, interactions: []} = path
        assert path.delay_s > 0.0
        assert path.gain > 0.0
      end

      bin = paths |> Enum.map(&Map.from_struct/1) |> Packing.pack_paths()
      assert byte_size(bin) == 24 * length(paths)

      assert {:ok, unpacked} = Packing.unpack_paths(bin)
      assert Enum.map(unpacked, & &1.phase) == Enum.map(paths, & &1.phase)

      # The last f64 of the first record is the static carrier phase.
      <<_::binary-size(16), first_phase::float-64-little, _::binary>> = bin
      assert first_phase == hd(paths).phase

      tx_bin = Packing.pack_complex(List.duplicate({1.0, 0.0}, 16))
      reference = Reference.render_rx_block(tx_bin, bin, 48_000.0, 0.0, 9)
      public = DSP.render_rx_block(tx_bin, bin, 48_000.0, 0.0, 9)

      assert byte_size(reference) == 16 * 8
      assert byte_size(public) == byte_size(reference)
      assert public == DSP.render_rx_block(tx_bin, bin, 48_000.0, 0.0, 9)
      assert reference == Reference.render_rx_block(tx_bin, bin, 48_000.0, 0.0, 9)
    end

    test "statistical paths render through Sim with the DSP noise stream intact" do
      world = world()
      tx_bin = Packing.pack_complex(List.duplicate({1.0, 0.0}, 32))

      opts = [
        channel_model: {:statistical, :pedestrian_a},
        sample_rate: 48_000.0,
        noise_power: 0.01
      ]

      first = Chronos.Sim.render(world, tx_bin, Keyword.put(opts, :seed, 5))
      second = Chronos.Sim.render(world, tx_bin, Keyword.put(opts, :seed, 5))

      other =
        Chronos.Sim.render(
          world,
          tx_bin,
          Keyword.put(opts, :seed, 5) |> Keyword.put(:channel_model, :geometric)
        )

      assert first == second
      refute first == other
    end
  end

  describe "bounds, seed diffusion, and physical link-budget composition" do
    test "extreme delay_scale above the bound raises ArgumentError instead of ArithmeticError" do
      assert_raise ArgumentError, ~r/delay_scale/, fn ->
        Channel.paths_for_rx!(world(), :rx1,
          channel_model: {:statistical, :vehicular_a},
          delay_scale: 1.0e304
        )
      end
    end

    test "small consecutive seeds do not correlate linearly and seed 0 differs from mix constant" do
      [p0 | _] =
        Channel.paths_for_rx!(world(), :rx1, channel_model: {:statistical, :indoor_a}, seed: 0)

      [pmix | _] =
        Channel.paths_for_rx!(world(), :rx1,
          channel_model: {:statistical, :indoor_a},
          seed: 0x9E3779B97F4A7C15
        )

      refute p0.doppler_hz == pmix.doppler_hz

      [p1 | _] =
        Channel.paths_for_rx!(world(), :rx1, channel_model: {:statistical, :indoor_a}, seed: 1)

      [p2 | _] =
        Channel.paths_for_rx!(world(), :rx1, channel_model: {:statistical, :indoor_a}, seed: 2)

      [p3 | _] =
        Channel.paths_for_rx!(world(), :rx1, channel_model: {:statistical, :indoor_a}, seed: 3)

      refute_in_delta p2.doppler_hz - p1.doppler_hz, p3.doppler_hz - p2.doppler_hz, 1.0e-3
    end

    test "physical link budget and tx_power compose uniformly across statistical taps" do
      opts = [
        channel_model: {:statistical, :indoor_a},
        link_budget: :physical,
        tx_power: 20,
        tx_gain_dbi: 6.0,
        rx_gain_dbi: 3.0,
        seed: 7
      ]

      paths = Channel.paths_for_rx!(world(), :rx1, opts)
      ref_gain = Physics.path_gain(10.0, 0.0, opts)
      assert length(paths) == 6
      assert_in_delta Enum.max_by(paths, & &1.gain).gain, ref_gain, 1.0e-15
    end
  end

  describe "sample-rate tap binning (#68)" do
    test "Indoor A at 100 MHz resolves to the locked bin indices" do
      sample_rate = 100_000_000.0
      indices = StatisticalTDL.tap_sample_indices(:indoor_a, sample_rate)

      # Derived from the tap table and the sample period (10 ns), not a list
      # copied from the ticket: round(delay_ns / 10).
      derived =
        Enum.map(StatisticalTDL.taps(:indoor_a), fn {delay_ns, _power_db} ->
          round(delay_ns * 1.0e-9 * sample_rate)
        end)

      assert indices == derived
      assert indices == [0, 5, 11, 17, 29, 31]
    end

    test "at 48 kHz every M.1225 tap collapses to index 0" do
      for profile <- StatisticalTDL.profiles() do
        assert StatisticalTDL.tap_sample_indices(profile, 48_000.0) |> Enum.uniq() == [0]
      end
    end

    test "invalid sample rates raise like every other render entry point" do
      for value <- [0, -1, 999.9, 100_000_001, "48000"] do
        assert_raise ArgumentError, fn ->
          StatisticalTDL.tap_sample_indices(:indoor_a, value)
        end
      end
    end

    test "the same seed and world resolve distinct taps at 100 MHz and collapse at 48 kHz" do
      opts = [channel_model: {:statistical, :indoor_a}, seed: 7]
      paths = Channel.paths_for_rx!(world(), :rx1, opts)
      reference_delay = paths |> Enum.map(& &1.delay_s) |> Enum.min()

      indices_at = fn sample_rate ->
        paths
        |> Enum.map(&SampleRate.nearest_sample_index(&1.delay_s - reference_delay, sample_rate))
        |> Enum.uniq()
        |> Enum.sort()
      end

      assert indices_at.(100_000_000.0) == [0, 5, 11, 17, 29, 31]
      assert indices_at.(48_000.0) == [0]
    end
  end
end
