defmodule Chronos.ChannelPhaseTest do
  use ExUnit.Case, async: true

  alias Chronos.Channel
  alias Chronos.Channel.Diffraction
  alias Chronos.Channel.MultiBounce
  alias Chronos.Channel.Path
  alias Chronos.Channel.Physics
  alias Chronos.Channel.Transmission
  alias Chronos.DSP.Reference
  alias Chronos.Packing
  alias Chronos.World

  @carrier 2.4e9
  @pi :math.pi()

  describe "wrap_phase/1" do
    test "keeps angles already in -pi..pi" do
      for phase <- [0.0, 0.5, -0.5, @pi, -@pi] do
        assert Physics.wrap_phase(phase) == phase
      end
    end

    test "wraps beyond one turn into -pi..pi" do
      assert_in_delta Physics.wrap_phase(3.0 * @pi / 2.0), -@pi / 2.0, 1.0e-12
      assert_in_delta Physics.wrap_phase(-3.0 * @pi / 2.0), @pi / 2.0, 1.0e-12
      assert_in_delta Physics.wrap_phase(2.0 * @pi + 0.25), 0.25, 1.0e-12
      assert_in_delta Physics.wrap_phase(-2.0 * @pi - 0.25), -0.25, 1.0e-12
    end

    test "always lands in the closed interval for large angles" do
      for phase <- [1.0e3, -1.0e3, 1.0e12, -1.0e12] do
        wrapped = Physics.wrap_phase(phase)
        assert wrapped >= -@pi and wrapped <= @pi
      end
    end
  end

  describe "path_phase/2 and reflection_phase/1" do
    test "phase is -2*pi*f_c*delay wrapped" do
      delay = 1.0 / (2.0 * @carrier)
      phase = Physics.path_phase(delay, carrier_freq_hz: @carrier)

      # Half a wavelength of delay is half a turn: +-pi.
      assert_in_delta abs(phase), @pi, 1.0e-9
      assert Physics.path_phase(0.0, carrier_freq_hz: @carrier) == 0.0
    end

    test "phase is additive modulo 2*pi over delays" do
      opts = [carrier_freq_hz: @carrier]
      d1 = 1.0e-9
      d2 = 2.5e-9

      assert_phase_equal(
        Physics.path_phase(d1 + d2, opts),
        Physics.path_phase(d1, opts) + Physics.path_phase(d2, opts)
      )
    end

    test "reflection phase is pi per bounce, wrapped" do
      assert Physics.reflection_phase(0) == 0.0
      assert Physics.reflection_phase(1) == @pi
      assert Physics.reflection_phase(2) == 0.0
      assert Physics.reflection_phase(3) == @pi
    end
  end

  describe "builders set phase explicitly" do
    test "line of sight carries its delay phase" do
      tx = %World.Node{id: :tx, type: :tx, pos: {0.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      rx = %World.Node{id: :rx, type: :rx, pos: {0.0, 3.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      opts = [speed_of_light: 1.0, carrier_freq_hz: @carrier]

      path = Channel.los_path(tx, rx, [], opts)

      assert_phase_equal(path.phase, Physics.path_phase(path.delay_s, opts))
      assert_phase_in_range(path)
    end

    test "single reflection adds pi to its delay phase" do
      wall = wall(:w1, {0.0, 0.0, 0.0}, {1.0, 0.0, 0.0})
      tx = %World.Node{id: :tx, type: :tx, pos: {-1.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      rx = %World.Node{id: :rx, type: :rx, pos: {-2.0, 1.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      opts = [speed_of_light: 1.0, carrier_freq_hz: @carrier]

      [path] = MultiBounce.paths(tx, rx, [wall], [max_bounces: 1] ++ opts)

      assert path.bounces == 1
      assert_phase_equal(path.phase, Physics.path_phase(path.delay_s, opts) + @pi)
      assert_phase_in_range(path)
    end

    test "multi-bounce adds pi per reflection" do
      world = corner_world()
      tx = World.node(world, :tx1)
      rx = World.node(world, :rx1)
      walls = world.walls |> Map.values() |> Enum.sort_by(&to_string(&1.id))
      opts = [speed_of_light: 1.0, carrier_freq_hz: @carrier, max_bounces: 2]

      paths = MultiBounce.paths(tx, rx, walls, opts)
      [second_order] = Enum.filter(paths, &(&1.bounces == 2))

      # Two reflections contribute 2*pi, which wraps to zero.
      assert_phase_equal(second_order.phase, Physics.path_phase(second_order.delay_s, opts))
      assert_phase_in_range(second_order)
    end

    test "transmission adds no phase beyond the delay phase" do
      wall = wall(:w1, {0.0, 0.0, 0.0}, {1.0, 0.0, 0.0})
      tx = %World.Node{id: :tx, type: :tx, pos: {-1.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      rx = %World.Node{id: :rx, type: :rx, pos: {1.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      opts = [speed_of_light: 1.0, carrier_freq_hz: @carrier]

      [path] = Transmission.paths(tx, rx, [wall], opts)

      assert_phase_equal(path.phase, Physics.path_phase(path.delay_s, opts))
      assert_phase_in_range(path)
    end

    test "diffraction adds no phase beyond the delay phase" do
      wall = wall(:w1, {0.0, 0.0, 0.0}, {1.0, 0.0, 0.0})
      tx = %World.Node{id: :tx, type: :tx, pos: {-1.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      rx = %World.Node{id: :rx, type: :rx, pos: {1.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
      opts = [speed_of_light: 1.0, carrier_freq_hz: @carrier]

      [path] = Diffraction.paths(tx, rx, [wall], opts)

      assert_phase_equal(path.phase, Physics.path_phase(path.delay_s, opts))
      assert_phase_in_range(path)
    end
  end

  describe "frequency selectivity at DC" do
    # Two equal-gain paths whose path lengths differ by lambda/2 at 2.4 GHz:
    # delta_tau = 1 / (2 f_c) = 0.20833 ns. Their static phases differ by pi,
    # so they cancel at DC; with the static phase left at zero they add.
    @sample_rate 48_000.0
    @delta_tau 1.0 / (2.0 * 2.4e9)

    test "equal-gain paths half a wavelength apart cancel through the renderer" do
      tx = List.duplicate({1.0, 0.0}, 8)
      tx_bin = Packing.pack_complex(tx)

      cancelling = [
        %{
          delay_s: 0.0,
          gain: 1.0,
          doppler_hz: 0.0,
          phase: Physics.path_phase(0.0, carrier_freq_hz: @carrier)
        },
        %{
          delay_s: @delta_tau,
          gain: 1.0,
          doppler_hz: 0.0,
          phase: Physics.path_phase(@delta_tau, carrier_freq_hz: @carrier)
        }
      ]

      rx =
        tx_bin
        |> Reference.render_rx_block(Packing.pack_paths(cancelling), @sample_rate, 0.0, 7)
        |> Packing.unpack_complex!()

      # From n >= 1 both paths see the constant sample, so the pi phase
      # difference cancels them. At n = 0 the delayed path is still outside
      # the block, so only the zero-delay path contributes.
      [first | tail] = rx
      assert_in_delta elem(first, 0), 1.0, 1.0e-6
      assert_in_delta elem(first, 1), 0.0, 1.0e-6

      for {re, im} <- tail do
        assert_in_delta re, 0.0, 1.0e-6
        assert_in_delta im, 0.0, 1.0e-6
      end

      dsp_rx =
        tx_bin
        |> Chronos.DSP.render_rx_block(Packing.pack_paths(cancelling), @sample_rate, 0.0, 7)
        |> Packing.unpack_complex!()

      for {re, im} <- Enum.drop(dsp_rx, 1) do
        assert_in_delta re, 0.0, 1.0e-6
        assert_in_delta im, 0.0, 1.0e-6
      end
    end

    test "path_phase handles extreme delay_s without float overflow" do
      phase = Physics.path_phase(1.0e295, carrier_freq_hz: 1.0e15)
      assert is_float(phase) and phase >= -@pi and phase <= @pi
    end

    test "the same paths add when the static phase is not applied" do
      tx = List.duplicate({1.0, 0.0}, 8)
      tx_bin = Packing.pack_complex(tx)

      in_phase = [
        %{delay_s: 0.0, gain: 1.0, doppler_hz: 0.0, phase: 0.0},
        %{delay_s: @delta_tau, gain: 1.0, doppler_hz: 0.0, phase: 0.0}
      ]

      rx =
        tx_bin
        |> Reference.render_rx_block(Packing.pack_paths(in_phase), @sample_rate, 0.0, 7)
        |> Packing.unpack_complex!()

      for {re, _im} <- Enum.drop(rx, 1) do
        assert_in_delta re, 2.0, 1.0e-6
      end
    end
  end

  defp assert_phase_equal(actual, expected) do
    assert_in_delta Physics.wrap_phase(actual - expected), 0.0, 1.0e-9
  end

  defp assert_phase_in_range(%Path{phase: phase}) do
    assert phase >= -@pi and phase <= @pi
  end

  defp wall(id, {x, y, z}, {nx, ny, nz}) do
    %World.Wall{
      id: id,
      vertices: [
        {x, y - 2.0, z - 2.0},
        {x, y + 2.0, z - 2.0},
        {x, y + 2.0, z + 2.0},
        {x, y - 2.0, z + 2.0}
      ],
      normal: {nx, ny, nz},
      attenuation_db: 3.0
    }
  end

  defp corner_world do
    wall_x = %World.Wall{
      id: :wall_x,
      vertices: [{0.0, -2.0, -2.0}, {0.0, 2.0, -2.0}, {0.0, 2.0, 2.0}, {0.0, -2.0, 2.0}],
      normal: {1.0, 0.0, 0.0},
      attenuation_db: 3.0
    }

    wall_y = %World.Wall{
      id: :wall_y,
      vertices: [{-2.0, 0.0, -2.0}, {2.0, 0.0, -2.0}, {2.0, 0.0, 2.0}, {-2.0, 0.0, 2.0}],
      normal: {0.0, 1.0, 0.0},
      attenuation_db: 6.0
    }

    World.new()
    |> World.add_node(%World.Node{
      id: :tx1,
      type: :tx,
      pos: {1.0, 1.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
    |> World.add_node(%World.Node{
      id: :rx1,
      type: :rx,
      pos: {2.0, 1.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
    |> World.add_wall(wall_x)
    |> World.add_wall(wall_y)
  end
end
