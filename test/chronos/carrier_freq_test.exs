defmodule Chronos.CarrierFreqTest do
  use ExUnit.Case, async: true

  alias Chronos.Channel.Physics
  alias Chronos.Channel.Transmission
  alias Chronos.Material
  alias Chronos.RunState
  alias Chronos.SimServer
  alias Chronos.World
  alias ChronosWeb.ApiParams

  @reference_freq_hz 2_400_000_000
  @ghz 1_000_000_000

  # Catalogue (2.4 GHz) transmission losses, duplicated here so the
  # exactness checks below do not just echo the implementation's table.
  @catalogue_losses %{
    brick: 10.0,
    concrete: 18.0,
    drywall: 4.0,
    glass: 3.0,
    metal: 40.0,
    plaster: 8.0,
    plywood: 7.0,
    reinforced_concrete: 24.0,
    soil: 12.0,
    water: 20.0,
    wood: 6.0
  }

  # ITU-inspired slopes (dB per decade above 2.4 GHz) from Wave 4A.
  @slopes %{
    brick: 14.0,
    concrete: 18.0,
    drywall: 4.0,
    glass: 6.0,
    metal: 0.0,
    plaster: 9.0,
    plywood: 8.0,
    reinforced_concrete: 20.0,
    soil: 10.0,
    water: 10.0,
    wood: 6.0
  }

  defp wall(material) do
    %World.Wall{
      id: :"wall_#{material}",
      vertices: [{0.0, -2.0, -2.0}, {0.0, 2.0, -2.0}, {0.0, 2.0, 2.0}, {0.0, -2.0, 2.0}],
      normal: {1.0, 0.0, 0.0},
      material: material
    }
  end

  defp expected_loss(material, freq_hz) do
    base = Map.fetch!(@catalogue_losses, material)

    if material == :metal or freq_hz <= @reference_freq_hz do
      base
    else
      min(base + Map.fetch!(@slopes, material) * :math.log10(freq_hz / @reference_freq_hz), 80.0)
    end
  end

  describe "Material.transmission_loss_db/2 exactness at and below 2.4 GHz" do
    test "returns the catalogue loss unchanged at exactly 2.4 GHz" do
      for {material, loss} <- @catalogue_losses do
        assert Material.transmission_loss_db(wall(material), @reference_freq_hz) == loss
        assert Material.transmission_loss_db(wall(material)) == loss
      end
    end

    test "returns the catalogue loss unchanged below the reference (915 MHz)" do
      for {material, loss} <- @catalogue_losses do
        assert Material.transmission_loss_db(wall(material), 915_000_000) == loss
      end
    end

    test "returns the catalogue loss unchanged for nil and invalid frequencies" do
      for {material, loss} <- @catalogue_losses do
        for freq <- [nil, 0, -1, 0.0, -2.4e9, "28GHz", :high] do
          assert Material.transmission_loss_db(wall(material), freq) == loss
        end
      end
    end

    test "unknown materials fall back to concrete at every frequency" do
      unknown = %{material: :unobtanium}
      assert Material.transmission_loss_db(unknown, @reference_freq_hz) == 18.0
      assert Material.transmission_loss_db(unknown, nil) == 18.0

      assert_in_delta Material.transmission_loss_db(unknown, 28 * @ghz),
                      expected_loss(:concrete, 28 * @ghz),
                      1.0e-9
    end
  end

  describe "Material.transmission_loss_db/2 monotonic scaling above 2.4 GHz" do
    test "each material rises monotonically across 5.8 / 28 / 60 GHz" do
      freqs = [5_800_000_000, 28_000_000_000, 60_000_000_000]

      for {material, _loss} <- @catalogue_losses, material != :metal do
        losses = Enum.map(freqs, &Material.transmission_loss_db(wall(material), &1))

        assert Enum.all?(losses, &(&1 > @catalogue_losses[material])),
               "#{material} should exceed its 2.4 GHz loss above the reference"

        [first, second, third] = losses
        assert first < second and second < third, "#{material} should rise monotonically"
      end
    end

    test "matches the ITU-inspired slope formula at 5.8 / 28 / 60 GHz" do
      for freq <- [5_800_000_000, 28_000_000_000, 60_000_000_000],
          {material, _loss} <- @catalogue_losses do
        assert_in_delta Material.transmission_loss_db(wall(material), freq),
                        expected_loss(material, freq),
                        1.0e-9,
                        "#{material} at #{freq} Hz"
      end
    end

    test "concrete > brick > glass > drywall at 28 GHz and 60 GHz" do
      for freq <- [28_000_000_000, 60_000_000_000] do
        concrete = Material.transmission_loss_db(wall(:concrete), freq)
        brick = Material.transmission_loss_db(wall(:brick), freq)
        glass = Material.transmission_loss_db(wall(:glass), freq)
        drywall = Material.transmission_loss_db(wall(:drywall), freq)

        assert concrete > brick
        assert brick > glass
        assert glass > drywall
      end
    end

    test "metal stays flat at 40.0 dB at every frequency" do
      for freq <- [915_000_000, @reference_freq_hz, 5_800_000_000, 28_000_000_000, 60_000_000_000] do
        assert Material.transmission_loss_db(wall(:metal), freq) == 40.0
      end

      assert Material.transmission_loss_db(wall(:metal), nil) == 40.0
    end

    test "loss is capped at 80.0 dB" do
      # 300 GHz is still below the cap for every material (concrete and
      # reinforced concrete reach ~55.7 / ~65.9 dB there); the cap binds
      # only at far higher frequencies, so exercise it at 10 THz, where
      # concrete and reinforced concrete would otherwise exceed 80 dB.
      for material <- [:concrete, :reinforced_concrete] do
        assert Material.transmission_loss_db(wall(material), 300_000_000_000) < 80.0
        assert Material.transmission_loss_db(wall(material), 10_000_000_000_000) == 80.0
        assert Material.transmission_loss_db(wall(material), 100_000_000_000_000) == 80.0
      end

      # Lower-slope materials stay under the cap even at 100 THz.
      assert Material.transmission_loss_db(wall(:drywall), 100_000_000_000_000) < 80.0
      assert Material.transmission_loss_db(wall(:glass), 100_000_000_000_000) < 80.0
    end
  end

  describe "Transmission.paths/4 with carrier_freq_hz" do
    defp tx_rx do
      {
        %World.Node{id: :tx, type: :tx, pos: {-1.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}},
        %World.Node{id: :rx, type: :rx, pos: {1.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      }
    end

    test "a concrete wall attenuates more at 28 GHz than at 2.4 GHz" do
      {tx, rx} = tx_rx()
      concrete_wall = wall(:concrete)

      [path_24] =
        Transmission.paths(tx, rx, [concrete_wall],
          carrier_freq_hz: 2_400_000_000,
          link_budget: :normalized
        )

      [path_28] =
        Transmission.paths(tx, rx, [concrete_wall],
          carrier_freq_hz: 28_000_000_000,
          link_budget: :normalized
        )

      assert path_24.kind == :transmission
      assert path_28.kind == :transmission
      assert path_28.gain < path_24.gain

      # Normalized mode isolates the wall term: the 28 GHz gain is the
      # 2.4 GHz gain times the extra concrete loss of 18 dB/decade.
      extra_db = 18.0 * :math.log10(28_000_000_000 / @reference_freq_hz)
      assert_in_delta path_28.gain / path_24.gain, Physics.db_to_linear(-extra_db), 1.0e-9
    end

    test "omitting carrier_freq_hz matches the explicit 2.4 GHz result" do
      {tx, rx} = tx_rx()
      concrete_wall = wall(:concrete)

      [implicit] = Transmission.paths(tx, rx, [concrete_wall], link_budget: :normalized)

      [explicit] =
        Transmission.paths(tx, rx, [concrete_wall],
          carrier_freq_hz: 2_400_000_000,
          link_budget: :normalized
        )

      assert implicit.gain == explicit.gain
    end

    test "metal gain is unchanged by frequency (normalized mode)" do
      {tx, rx} = tx_rx()
      metal_wall = wall(:metal)

      [path_24] =
        Transmission.paths(tx, rx, [metal_wall],
          carrier_freq_hz: 2_400_000_000,
          link_budget: :normalized
        )

      [path_60] =
        Transmission.paths(tx, rx, [metal_wall],
          carrier_freq_hz: 60_000_000_000,
          link_budget: :normalized
        )

      assert path_60.gain == path_24.gain
    end
  end

  describe "Physics carrier-frequency presets" do
    test "carrier_freq_presets/0 lists the five multi-band presets" do
      assert Physics.carrier_freq_presets() == [
               915_000_000,
               2_400_000_000,
               5_800_000_000,
               28_000_000_000,
               60_000_000_000
             ]
    end

    test "default_carrier_freq_hz/0 is 2.4 GHz" do
      assert Physics.default_carrier_freq_hz() == 2_400_000_000
    end

    test "valid_carrier_freq_hz?/1 accepts only the presets" do
      for hz <- Physics.carrier_freq_presets() do
        assert Physics.valid_carrier_freq_hz?(hz)
      end

      for hz <- [
            0,
            -915_000_000,
            1_000_000_000,
            2_400_000_001,
            28_000_000_001,
            nil,
            "2400000000",
            2.4e9,
            :preset
          ] do
        refute Physics.valid_carrier_freq_hz?(hz)
      end
    end
  end

  describe "ApiParams.validate_carrier_freq/1" do
    test "accepts every preset and rejects everything else" do
      for hz <- Physics.carrier_freq_presets() do
        assert ApiParams.validate_carrier_freq(hz) == {:ok, hz}
      end

      for bad <- [0, -1, 1_000_000_000, 2_400_000_001, nil, "2400000000", 2.4e9, :high] do
        assert {:error, message} = ApiParams.validate_carrier_freq(bad)
        assert is_binary(message)
        assert message =~ "915 MHz"
      end
    end

    test "carrier_freq_presets/0 and default_carrier_freq/0 agree with Physics" do
      assert ApiParams.carrier_freq_presets() == Physics.carrier_freq_presets()
      assert ApiParams.default_carrier_freq() == Physics.default_carrier_freq_hz()
    end
  end

  describe "RunState carrier_freq_hz round-trip" do
    test "default 2.4 GHz is omitted from to_query and restored by from_query" do
      assert %RunState{carrier_freq_hz: 2_400_000_000} = RunState.new()
      assert RunState.to_query(%RunState{}) == %{}
      refute Map.has_key?(RunState.to_query(%RunState{}), "carrier_freq_hz")

      assert RunState.from_query(%{}) == {:ok, %RunState{}}
    end

    test "28 GHz is preserved through to_query/from_query (string and native)" do
      state = %RunState{carrier_freq_hz: 28_000_000_000}
      query = RunState.to_query(state)

      assert query == %{
               "carrier_freq_hz" => "28000000000",
               "model_version" => "chronos-propagation-2"
             }

      assert RunState.from_query(query) == {:ok, state}

      assert RunState.from_query(%{"carrier_freq_hz" => 28_000_000_000}) ==
               {:ok, %{state | model_version: "chronos-propagation-1"}}
    end

    test "every preset round-trips through the query map" do
      for hz <- Physics.carrier_freq_presets() do
        state = %RunState{carrier_freq_hz: hz}
        assert RunState.from_query(RunState.to_query(state)) == {:ok, state}
      end
    end

    test "28 GHz is preserved through to_text/from_text" do
      state = %RunState{carrier_freq_hz: 28_000_000_000}
      text = RunState.to_text(state)

      assert text =~ "carrier_freq_hz=28000000000\n"
      assert RunState.from_text(text) == {:ok, state}

      # An explicit 2.4 GHz line in text decodes back to the default.
      assert {:ok, %RunState{carrier_freq_hz: 2_400_000_000}} =
               RunState.from_text("carrier_freq_hz=2400000000\n")
    end

    test "non-preset carrier frequencies are rejected by from_query/from_text" do
      assert {:error, _reason} = RunState.from_query(%{"carrier_freq_hz" => "1000000000"})
      assert {:error, _reason} = RunState.from_query(%{"carrier_freq_hz" => 1_000_000_000})
      assert {:error, _reason} = RunState.from_text("carrier_freq_hz=1000000000\n")
    end
  end

  describe "SimServer.set_carrier_freq/2" do
    defp static_world do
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
    end

    defp metrics(pid) do
      {:ok, frame} = SimServer.next_frame(pid)
      frame.metrics
    end

    test "updates metrics.carrier_freq_hz and raises fspl_db by ~21.34 dB at 28 GHz" do
      {:ok, pid} = SimServer.start_link(world: static_world(), seed: 7, noise_power: 0.0)

      base = metrics(pid)
      assert base.carrier_freq_hz == 2_400_000_000

      assert :ok = SimServer.set_carrier_freq(pid, 28_000_000_000)
      shifted = metrics(pid)

      assert shifted.carrier_freq_hz == 28_000_000_000
      # FSPL scales as 20 log10(f), so 2.4 -> 28 GHz adds 20 log10(28/2.4).
      assert_in_delta shifted.fspl_db - base.fspl_db, 21.3389, 1.0e-3

      assert_in_delta shifted.fspl_db - base.fspl_db,
                      20.0 * :math.log10(28_000_000_000 / 2_400_000_000),
                      1.0e-9
    end

    test "rejects non-preset values without touching the session" do
      {:ok, pid} = SimServer.start_link(world: static_world(), seed: 7, noise_power: 0.0)
      before = metrics(pid)

      for value <- [0, -915_000_000, 1_000_000_000, 2_400_000_001, nil, "28000000000", 28.0e9] do
        assert {:error, :invalid_value} = SimServer.set_carrier_freq(pid, value)
      end

      # reset rewinds the tick counter deterministically, so the frame
      # after the rejected calls must match the frame before them.
      assert :ok = SimServer.reset(pid)
      assert metrics(pid) == before
    end

    test "survives reset (a render option, not geometry)" do
      {:ok, pid} = SimServer.start_link(world: static_world(), seed: 7, noise_power: 0.0)

      assert :ok = SimServer.set_carrier_freq(pid, 28_000_000_000)
      base = metrics(pid).fspl_db

      assert :ok = SimServer.reset(pid)
      after_reset = metrics(pid)

      assert after_reset.carrier_freq_hz == 28_000_000_000
      assert after_reset.fspl_db == base
    end

    test "accepts every preset and an explicit start option is honoured" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_world(),
          seed: 7,
          noise_power: 0.0,
          carrier_freq_hz: 60_000_000_000
        )

      assert metrics(pid).carrier_freq_hz == 60_000_000_000

      for hz <- Physics.carrier_freq_presets() do
        assert :ok = SimServer.set_carrier_freq(pid, hz)
        assert metrics(pid).carrier_freq_hz == hz
      end
    end

    test "an invalid start option falls back to 2.4 GHz" do
      {:ok, pid} =
        SimServer.start_link(
          world: static_world(),
          seed: 7,
          noise_power: 0.0,
          carrier_freq_hz: 1_000_000_000
        )

      assert metrics(pid).carrier_freq_hz == 2_400_000_000
    end
  end
end
