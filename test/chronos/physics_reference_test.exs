defmodule Chronos.PhysicsReferenceTest do
  use ExUnit.Case, async: true

  alias Chronos.Channel
  alias Chronos.Channel.Diffraction
  alias Chronos.Channel.StatisticalTDL
  alias Chronos.DSP.Native
  alias Chronos.DSP.Reference
  alias Chronos.Packing
  alias Chronos.World

  @carrier 2_400_000_000
  @c 299_792_458.0
  @rate 48_000.0
  @constant List.duplicate({1.0, 0.0}, 8)

  # Expected values and error budgets: docs/physics-reference.md.
  test "free-space distance doubles delay, halves field and quarters raw power" do
    fixtures = [
      {2.0, 6.671281903963041e-9, 0.004970151207538482, 2.470240302579623e-5},
      {4.0, 1.3342563807926082e-8, 0.002485075603769241, 6.1756007564490575e-6}
    ]

    for {distance, delay, gain, raw_power} <- fixtures do
      [path] =
        world({0.0, 0.0, 0.0}, {distance, 0.0, 0.0})
        |> paths(link_budget: :physical)

      assert path.kind == :los
      assert_in_delta path.delay_s, delay, 1.0e-18
      assert_in_delta path.gain, gain, 1.0e-12
      assert_rendered_magnitude(path, gain)

      for {engine, [first | tail]} <- render(@constant, [path]) do
        assert first == {0.0, 0.0}, inspect(engine)
        assert_in_delta block_power(tail), raw_power, 1.0e-6 * raw_power, inspect(engine)
      end
    end
  end

  test "one wall and two successive wall penalties multiply in linear power" do
    open = world({-2.0, 0.0, 0.0}, {2.0, 0.0, 0.0})
    concrete = open |> World.add_wall(wall(:concrete, -1.0, {-1.0, 1.0}, 1.0, :concrete))
    drywall = wall(:drywall, 1.0, {-1.0, 1.0}, 1.0, :drywall)
    two_walls = World.add_wall(concrete, drywall)

    fixtures = [
      {concrete, [:concrete], 0.0, 0.12589254117941673, 0.01584893192461113},
      {two_walls, [:concrete, :drywall], 3.0, 0.05623413251903491, 0.0031622776601683794}
    ]

    for {scene, blockers, extra, field_ratio, raw_ratio} <- fixtures do
      [path] = paths(scene, diffraction: false, extra_transmission_loss_db: extra)

      assert path.kind == :transmission
      assert path.interactions == Enum.map(blockers, &{:transmission, &1})
      assert_in_delta path.delay_s, 1.3342563807926082e-8, 1.0e-18
      assert_in_delta path.gain, field_ratio / 4.0, 1.0e-12
      assert_phase(path, -0.13919227761468278)

      for {engine, [_first | tail]} <- render(@constant, [path]) do
        assert_in_delta block_power(tail) * 16.0, raw_ratio, 1.0e-6 * raw_ratio, inspect(engine)
      end
    end
  end

  test "the image line predicts a one-bounce reflection and its carrier phasor" do
    scene =
      world({1.0, 0.0, 0.0}, {2.0, 3.0, 0.0})
      |> World.add_wall(%{wall(:x, 0.0, {-4.0, 4.0}, 2.0) | attenuation_db: 6.0})

    [path] = Enum.filter(paths(scene), &(&1.kind == :reflection))
    assert path.bounces == 1
    assert_point(Enum.at(path.points, 1), {0.0, 1.0, 0.0})
    assert_in_delta path.delay_s, 1.4151926020498106e-8, 1.0e-18
    assert_in_delta path.gain, 0.11813096384732354, 1.0e-12
    assert_phase(path, -2.919308946170652)
    assert_rendered_phasor(path, 0.11813096384732354, -2.919308946170652)
  end

  test "two reflections unwind through the axes, but the path cap retains unobstructed LOS" do
    plane_y = %World.Wall{
      id: :y,
      vertices: [{-2.0, 0.0, -2.0}, {2.0, 0.0, -2.0}, {2.0, 0.0, 2.0}, {-2.0, 0.0, 2.0}],
      normal: {0.0, 1.0, 0.0},
      attenuation_db: 3.0
    }

    scene =
      world({1.0, 1.0, 0.0}, {2.0, 1.0, 0.0})
      |> World.add_wall(%{wall(:x, 0.0, {-2.0, 2.0}, 2.0) | attenuation_db: 6.0})
      |> World.add_wall(plane_y)

    [path] = Enum.filter(paths(scene), &(&1.bounces == 2))
    [_tx, first, second, _rx] = path.points
    assert_point(first, {0.0, 1.0 / 3.0, 0.0})
    assert_point(second, {0.5, 0.0, 0.0})
    assert_in_delta path.delay_s, 1.2026824488906885e-8, 1.0e-18
    assert_in_delta path.gain, 0.09840752831560146, 1.0e-12
    assert_phase(path, 0.8521332984622845)
    assert_rendered_phasor(path, 0.09840752831560146, 0.8521332984622845)

    assert [los] = paths(scene, max_paths: 1)
    assert los.kind == :los
    assert_rendered_magnitude(los, 1.0)
  end

  test "exact knife-edge integral agrees at grazing, around the series crossover and in the tail" do
    for {v, loss} <- [
          {-1.2, -1.366125320173795},
          {0.0, 6.020599913279624},
          {2.0, 19.090962378661366},
          {2.5, 20.964232607761886}
        ] do
      assert_in_delta Diffraction.knife_edge_loss_db(v), loss, 2.0e-6
    end

    assert_in_delta Diffraction.knife_edge_loss_db(20_000.0),
                    20.0 * :math.log10(20_000 * :math.pi() * :math.sqrt(2.0)),
                    1.0e-6
  end

  test "a grazing rectangular screen combines its four edges in power" do
    scene = world({-2.0, 0.0, 0.0}, {2.0, 0.0, 0.0})
    edge = wall(:grazing, 0.0, {0.0, 1.0}, 1.0)

    [path] = scene |> World.add_wall(edge) |> paths(transmission: false)

    assert path.kind == :diffraction
    assert [{:diffraction, :grazing, point}] = path.interactions
    assert_point(point, {0.0, 0.0, 0.0})
    assert_in_delta path.delay_s, 1.3342563807926082e-8, 1.0e-18
    assert_in_delta -20.0 * :math.log10(4.0 * path.gain), 5.840473314766, 2.0e-6
    assert_rendered_magnitude(path, 0.1276192955257054)
  end

  test "successive finite screens lose power in series and yield one ordered diffraction path" do
    scene =
      world({-3.0, 0.0, 0.0}, {3.0, 0.0, 0.0})
      |> World.add_wall(wall(:first, -1.0, {-1.5, 0.5}, 1.5))
      |> World.add_wall(wall(:second, 1.0, {-1.5, 0.75}, 1.5))

    [path] = paths(scene, transmission: false)

    assert path.kind == :diffraction
    assert [{:diffraction, :first, first}, {:diffraction, :second, second}] = path.interactions
    assert_point(first, {-1.0, 0.5, 0.0})
    assert_point(second, {1.0, 0.75, 0.0})
    assert_in_delta path.delay_s, 2.072473146143273e-8, 1.0e-18
    assert_in_delta -20.0 * :math.log10(6.213118186212851 * path.gain), 28.32432205432, 5.0e-6
    assert_rendered_magnitude(path, 0.006172687380597148)
  end

  test "the UTD straight-edge coefficient has the independently integrated complex field" do
    k = 2.0 * :math.pi() * @carrier / @c

    for {polarization, expected} <- [
          {:soft, {0.1310489943348, -0.0861926909432}},
          {:hard, {0.1554759864214, -0.1103759070717}},
          {:average, {0.1432624903781, -0.0982842990075}}
        ] do
      {re, im} =
        Diffraction.utd_relative_field(1.2, 1.5, 0.7, 4.2, k, {5.3, -0.075}, polarization)

      assert_complex({re, im}, expected, 1.0e-7)

      path = %{
        gain: magnitude({re, im}),
        phase: :math.atan2(im, re),
        delay_s: 0.0,
        doppler_hz: 0.0
      }

      for {_engine, [sample | _]} <- render(@constant, [path]) do
        assert_complex(sample, expected, 1.0e-7)
      end
    end
  end

  test "the four M.1225 profiles have the published moments and expected finite-block taps" do
    profiles = [
      {:indoor_a, 37.026394142,
       [{0, 0}, {50, -3}, {110, -10}, {170, -18}, {290, -26}, {310, -32}]},
      {:indoor_b, 99.246826207,
       [{0, 0}, {100, -3.6}, {200, -7.2}, {300, -10.8}, {500, -18}, {700, -25.2}]},
      {:pedestrian_a, 45.994429342, [{0, 0}, {110, -9.7}, {190, -19.2}, {410, -22.8}]},
      {:vehicular_a, 370.390123286,
       [{0, 0}, {310, -1}, {710, -9}, {1090, -10}, {1730, -15}, {2510, -20}]}
    ]

    distance = 3.747405725
    scene = world({0.0, 0.0, 0.0}, {distance, 0.0, 0.0})
    impulse = [{1.0, 0.0} | List.duplicate({0.0, 0.0}, 255)]

    for {profile, rms_ns, taps} <- profiles do
      assert_in_delta StatisticalTDL.rms_delay_spread_ns(profile), rms_ns, 1.0e-6
      paths = paths(scene, channel_model: {:statistical, profile}, seed: 7)

      assert length(paths) == length(taps)

      for {path, {excess_ns, gain_db}} <- Enum.zip(paths, taps) do
        assert path.kind == :statistical
        assert_in_delta path.delay_s, (12.5 + excess_ns) * 1.0e-9, 1.0e-18
        assert_in_delta path.gain, :math.pow(10.0, gain_db / 20.0) / distance, 1.0e-12
      end

      expected =
        Map.new(taps, fn {delay_ns, db} ->
          {2 + div(delay_ns, 10), 0.25 * :math.pow(10.0, db / 20.0) / distance}
        end)

      for {engine, samples} <- render(impulse, paths, 100_000_000.0),
          {sample, i} <- Enum.with_index(samples) do
        assert_in_delta magnitude(sample),
                        Map.get(expected, i, 0.0),
                        2.0e-8,
                        "#{engine} #{profile} sample #{i}"
      end
    end
  end

  test "half-cycle delay cancels the constant payload after startup but not the path power" do
    direct = %{delay_s: 0.0, gain: 1.0, phase: 0.0, doppler_hz: 0.0}
    delayed = %{direct | delay_s: 0.5 / @carrier, phase: -:math.pi()}

    for {phase, tail_sample, mean_power} <- [{-:math.pi(), 0.0, 0.125}, {0.0, 2.0, 3.625}],
        {engine, [first | tail] = samples} <-
          render(@constant, [direct, %{delayed | phase: phase}]) do
      assert_complex(first, {1.0, 0.0}, 1.0e-6)

      for sample <- tail do
        assert_complex(sample, {tail_sample, 0.0}, 1.0e-6)
      end

      assert_in_delta block_power(samples), mean_power, 1.0e-6, inspect(engine)
    end
  end

  test "geometric Doppler agrees with carrier phase at a moved snapshot in both DSP engines" do
    rate = 1_000.0
    dt = 1.0 / rate
    los = world({0.0, 0.0, 0.0}, {4.0, 0.0, 0.0})
    x = %{wall(:x, 0.0, {-4.0, 4.0}, 2.0) | attenuation_db: 6.0}

    y = %World.Wall{
      id: :y,
      vertices: [{-4.0, 0.0, -2.0}, {4.0, 0.0, -2.0}, {4.0, 0.0, 2.0}, {-4.0, 0.0, 2.0}],
      normal: {0.0, 1.0, 0.0},
      attenuation_db: 3.0
    }

    single = world({1.0, 0.0, 0.0}, {2.0, 3.0, 0.0}) |> World.add_wall(x)
    double = world({1.0, 1.0, 0.0}, {2.0, 1.0, 0.0}) |> World.add_wall(x) |> World.add_wall(y)
    diagonal = 3.0 / :math.sqrt(2.0)
    oblique = 3.0 / :math.sqrt(13.0)
    tangent_delta = -2.0 * :math.pi() * (:math.sqrt(16.0 + 0.003 ** 2) - 4.0) * @carrier / @c

    cases = [
      {los, 0, :rx, {3.0, 0.0, 0.0}, -24.01661485426695, -0.150900841580521},
      {los, 0, :rx, {-3.0, 0.0, 0.0}, 24.01661485426695, 0.150900841580521},
      {los, 0, :tx, {3.0, 0.0, 0.0}, 24.01661485426695, 0.150900841580521},
      {los, 0, :rx, {0.0, 3.0, 0.0}, 0.0, tangent_delta},
      {single, 1, :rx, {diagonal, diagonal, 0.0}, -24.01661485426695, -0.150900841580521},
      {double, 2, :rx, {-3.0 * oblique, -2.0 * oblique, 0.0}, 24.01661485426695,
       0.150900841580521}
    ]

    results =
      for {scene, bounces, id, velocity, expected_hz, snapshot_phase} <- cases do
        {:ok, moved} = World.move_node(scene, id, World.node(scene, id).pos, velocity)
        [initial] = Enum.filter(paths(moved), &(&1.bounces == bounces))
        [later] = moved |> World.step(dt) |> paths() |> Enum.filter(&(&1.bounces == bounces))
        old = render(@constant, [%{initial | doppler_hz: 0.0}], rate)
        next = render(@constant, [%{later | doppler_hz: 0.0}], rate)
        samples = render(@constant, [initial], rate)
        increment = 2.0 * :math.pi() * expected_hz / rate

        for {{engine, [_, one, two | _]},
             {{engine, [_, before | _]}, {engine, [_, after_step | _]}}} <-
              Enum.zip(samples, Enum.zip(old, next)) do
          %{
            ray: {bounces, id, velocity},
            engine: engine,
            expected_hz: expected_hz,
            actual_hz: initial.doppler_hz,
            expected_increment_rad: increment,
            actual_increment_rad: phase_difference(one, two),
            expected_snapshot_rad: snapshot_phase,
            actual_snapshot_rad: phase_difference(before, after_step)
          }
        end
      end

    failures =
      Enum.reject(List.flatten(results), fn row ->
        abs(row.expected_hz - row.actual_hz) <= 1.0e-8 and
          abs(row.expected_increment_rad - row.actual_increment_rad) <= 1.0e-6 and
          abs(row.expected_snapshot_rad - row.actual_snapshot_rad) <= 1.0e-6
      end)

    assert failures == []
  end

  defp phase_difference({ar, ai}, {br, bi}), do: :math.atan2(ar * bi - ai * br, ar * br + ai * bi)

  defp paths(scene, opts),
    do: Channel.paths_for_rx!(scene, :rx, [carrier_freq_hz: @carrier] ++ opts)

  defp paths(scene), do: paths(scene, [])

  defp world(tx, rx) do
    stationary = {0.0, 0.0, 0.0}

    World.new()
    |> World.add_node(%World.Node{id: :tx, type: :tx, pos: tx, vel: stationary})
    |> World.add_node(%World.Node{id: :rx, type: :rx, pos: rx, vel: stationary})
  end

  defp wall(id, x, {lower_y, upper_y}, z, material \\ :concrete) do
    %World.Wall{
      id: id,
      normal: {1.0, 0.0, 0.0},
      material: material,
      vertices: [{x, lower_y, -z}, {x, upper_y, -z}, {x, upper_y, z}, {x, lower_y, z}]
    }
  end

  defp render(samples, paths, rate \\ @rate) do
    modules = if native_loaded?(), do: [Reference, Native], else: [Reference]

    if System.get_env("CHRONOS_REQUIRE_NATIVE_TEST") == "1" do
      assert Native in modules, "native NIF must actually load"
    end

    tx = Packing.pack_complex(samples)
    packed = Packing.pack_paths(paths)

    for engine <- modules do
      {engine, engine.render_rx_block(tx, packed, rate, 0.0, 1) |> Packing.unpack_complex!()}
    end
  end

  defp native_loaded? do
    Native.nif_loaded()
  catch
    :error, :nif_not_loaded -> false
  end

  defp assert_phase(path, expected) do
    assert_complex(
      {:math.cos(path.phase), :math.sin(path.phase)},
      {:math.cos(expected), :math.sin(expected)},
      1.0e-10
    )
  end

  defp assert_rendered_phasor(path, gain, angle) do
    expected = {gain * :math.cos(angle), gain * :math.sin(angle)}

    for {_engine, [_ | samples]} <- render(@constant, [path]), sample <- samples do
      assert_complex(sample, expected, 5.0e-7 * gain)
    end
  end

  defp assert_rendered_magnitude(path, gain) do
    for {engine, [_ | samples]} <- render(@constant, [path]), sample <- samples do
      assert_in_delta magnitude(sample), gain, 5.0e-7 * gain, inspect(engine)
    end
  end

  defp block_power(samples) do
    Enum.sum(for {re, im} <- samples, do: re * re + im * im) / length(samples)
  end

  defp magnitude({re, im}), do: :math.sqrt(re * re + im * im)

  defp assert_complex({actual_re, actual_im}, {expected_re, expected_im}, epsilon) do
    assert_in_delta actual_re, expected_re, epsilon
    assert_in_delta actual_im, expected_im, epsilon
  end

  defp assert_point({x, y, z}, {expected_x, expected_y, expected_z}) do
    assert_in_delta x, expected_x, 1.0e-10
    assert_in_delta y, expected_y, 1.0e-10
    assert_in_delta z, expected_z, 1.0e-10
  end
end
