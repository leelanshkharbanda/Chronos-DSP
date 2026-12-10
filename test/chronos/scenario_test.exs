defmodule Chronos.ScenarioTest do
  use ExUnit.Case, async: true

  import Chronos.TestHelpers, only: [assert_position_in_bounds: 2]

  alias Chronos.Scenario
  alias Chronos.World

  test "list/0 exposes the catalogue used by the dashboard" do
    scenarios = Scenario.list()

    assert Enum.map(scenarios, & &1.id) == [
             "orbit",
             "open_field",
             "statistical_tdl",
             "corridor",
             "office_glass",
             "urban_canyon",
             "warehouse"
           ]

    for scenario <- scenarios do
      assert is_binary(scenario.name)
      assert scenario.name != ""
      assert is_binary(scenario.description)
      assert scenario.description != ""
    end
  end

  test "ids/0 and default_id/0 agree with the catalogue" do
    assert Scenario.ids() == [
             "orbit",
             "open_field",
             "statistical_tdl",
             "corridor",
             "office_glass",
             "urban_canyon",
             "warehouse"
           ]

    assert Scenario.default_id() == "orbit"
    assert Scenario.default_id() in Scenario.ids()
  end

  test "name/1 resolves ids and falls back to the raw id" do
    assert Scenario.name("orbit") == "Orbit + corner walls"
    assert Scenario.name(:open_field) == "Open field"
    assert Scenario.name("statistical_tdl") == "Statistical TDL (Indoor A)"
    assert Scenario.name("custom") == "custom"
    assert Scenario.name(:custom) == "custom"
  end

  test "bounds/1 returns one stable viewport that contains every scenario" do
    bounds = Scenario.bounds()
    assert %{min: {min_x, min_y}, max: {max_x, max_y}} = bounds
    assert min_x < max_x
    assert min_y < max_y

    for id <- Scenario.ids() do
      assert Scenario.bounds(id) == bounds
      assert_within_bounds(Scenario.world(id), bounds)
    end

    assert Scenario.bounds("unknown") == bounds
  end

  test "orbit world contains a transmitter, a receiver and two walls" do
    world = Scenario.world("orbit")

    assert %World{} = world
    assert world.time_s == 0.0
    assert map_size(world.nodes) == 2
    assert Enum.sort(Enum.map(Map.keys(world.walls), &to_string/1)) == ["wall_x", "wall_y"]

    tx = World.node(world, :tx1)
    rx = World.node(world, :rx1)

    assert tx.type == :tx
    assert tx.pos == {0.0, 0.0, 0.0}
    assert rx.type == :rx
    refute rx.pos == tx.pos
    assert_within_bounds(world, Scenario.bounds("orbit"))
  end

  test "open field world has the same nodes but no walls" do
    world = Scenario.world("open_field")

    assert map_size(world.nodes) == 2
    assert world.walls == %{}
    refute World.node(world, :rx1).pos == {0.0, 0.0, 0.0}
    assert_within_bounds(world, Scenario.bounds("open_field"))

    assert Scenario.world(:open_field) == world
    assert Scenario.world("open_field") == world
  end

  test "unknown worlds fall back to the default orbit scene" do
    assert Scenario.world("does_not_exist") == Scenario.world("orbit")
    assert Scenario.world(:does_not_exist) == Scenario.world("orbit")
    assert Scenario.world(nil) == Scenario.world("orbit")
  end

  test "statistical_tdl uses the orbit world with the Indoor A channel" do
    world = Scenario.world("statistical_tdl")

    assert %World{} = world
    assert world.walls == %{}
    assert map_size(world.nodes) == 2
    assert Scenario.statistical_profile() == :indoor_a
    assert Scenario.channel_opts("statistical_tdl") == [channel_model: {:statistical, :indoor_a}]
    assert Scenario.channel_opts(:statistical_tdl) == [channel_model: {:statistical, :indoor_a}]

    for id <- ["orbit", "open_field", "unknown"] do
      assert Scenario.channel_opts(id) == []
    end

    stepped = Scenario.step(world, "statistical_tdl", 0.25)
    assert_in_delta stepped.time_s, 0.25, 1.0e-12
    refute World.node(stepped, :rx1).pos == World.node(world, :rx1).pos
  end

  test "orbit step moves the receiver along a curve and advances time" do
    world = Scenario.world("orbit")
    rx0 = World.node(world, :rx1)
    dt = 10.0

    stepped = Scenario.step(world, "orbit", dt)
    rx1 = World.node(stepped, :rx1)

    assert_in_delta stepped.time_s, dt, 1.0e-12
    assert World.node(stepped, :tx1) == World.node(world, :tx1)
    refute rx1.pos == rx0.pos
    assert_within_bounds(stepped, Scenario.bounds("orbit"))

    # The path is curved: a large step does not follow the straight-line
    # extrapolation of the receiver's initial velocity. At the dashboard's
    # 0.02 rad/s orbit rate a 0.25 s step curves by only ~1e-5 m, below any
    # meaningful tolerance, so this test steps 10 s (0.2 rad) instead.
    linear = add(rx0.pos, scale(rx0.vel, dt))
    assert distance(rx1.pos, linear) > 1.0e-3
  end

  test "orbit velocity is tangent to the receiver path" do
    world = Scenario.world("orbit")
    rx = World.node(world, :rx1)

    next_rx =
      world
      |> Scenario.step("orbit", 1.0e-4)
      |> World.node(:rx1)

    step_dir = normalize(sub(next_rx.pos, rx.pos))
    velocity_dir = normalize(rx.vel)

    assert dot(step_dir, velocity_dir) > 0.9999
  end

  test "repeated orbit steps stay inside the scene bounds and accumulate time" do
    world =
      Enum.reduce(1..200, Scenario.world("orbit"), fn _i, acc ->
        Scenario.step(acc, "orbit", 0.1)
      end)

    assert_in_delta world.time_s, 20.0, 1.0e-9
    assert_within_bounds(world, Scenario.bounds("orbit"))
  end

  test "open_field uses the same orbit kinematics without reflections" do
    world = Scenario.step(Scenario.world("open_field"), "open_field", 0.4)

    assert map_size(world.walls) == 0
    assert_in_delta world.time_s, 0.4, 1.0e-12
    assert_within_bounds(world, Scenario.bounds("open_field"))
  end

  test "corridor world is a concrete L-corridor with the receiver inside it" do
    world = Scenario.world("corridor")

    assert %World{} = world
    assert map_size(world.nodes) == 2
    assert World.node(world, :tx1).pos == {-1.8, 0.0, 0.0}
    assert World.node(world, :rx1).pos == {3.3, 1.3, 0.0}

    assert Enum.sort(Map.keys(world.walls)) == [
             :corridor_divider,
             :corridor_east,
             :corridor_north
           ]

    assert Enum.all?(world.walls, fn {_id, wall} -> wall.material == :concrete end)
    assert_within_bounds(world, Scenario.bounds("corridor"))
    assert Scenario.world(:corridor) == world
    assert Scenario.name("corridor") == "L-corridor"
  end

  test "office_glass world contrasts a glass partition with a concrete pillar" do
    world = Scenario.world("office_glass")

    assert %World{} = world
    assert map_size(world.nodes) == 2
    assert World.node(world, :tx1).pos == {-2.2, 0.0, 0.0}
    assert World.node(world, :rx1).pos == {3.5, 0.6, 0.0}

    assert Enum.sort(Map.keys(world.walls)) == [:concrete_pillar, :glass_wall]
    assert world.walls[:glass_wall].material == :glass
    assert world.walls[:concrete_pillar].material == :concrete
    assert_within_bounds(world, Scenario.bounds("office_glass"))
    assert Scenario.world(:office_glass) == world
    assert Scenario.name("office_glass") == "Glass partition"
  end

  test "urban_canyon world is a street canyon with a side corner wall" do
    world = Scenario.world("urban_canyon")

    assert %World{} = world
    assert map_size(world.nodes) == 2
    assert World.node(world, :tx1).pos == {-2.0, -0.2, 0.0}
    {rx_x, rx_y, rx_z} = World.node(world, :rx1).pos
    assert_in_delta rx_x, 2.9, 1.0e-9
    assert_in_delta rx_y, 0.0, 1.0e-12
    assert_in_delta rx_z, 0.0, 1.0e-12
    refute World.node(world, :rx1).pos == World.node(world, :tx1).pos

    assert Enum.sort(Map.keys(world.walls)) == [
             :urban_canyon_corner,
             :urban_canyon_north,
             :urban_canyon_south
           ]

    assert world.walls[:urban_canyon_north].material == :reinforced_concrete
    assert world.walls[:urban_canyon_south].material == :brick
    assert world.walls[:urban_canyon_corner].material == :reinforced_concrete

    assert Scenario.urban_canyon_ellipse() == {{1.1, 0.0}, 1.8, 0.85}
    assert_within_bounds(world, Scenario.bounds("urban_canyon"))
    assert Scenario.world(:urban_canyon) == world
    assert Scenario.name("urban_canyon") == "Urban canyon"
  end

  test "warehouse world is metallic racking aisles with a drywall partition" do
    world = Scenario.world("warehouse")

    assert %World{} = world
    assert map_size(world.nodes) == 2
    assert World.node(world, :tx1).pos == {-2.1, 1.5, 0.0}
    assert World.node(world, :rx1).pos == {2.8, 0.0, 0.0}
    refute World.node(world, :rx1).pos == World.node(world, :tx1).pos

    assert Enum.sort(Map.keys(world.walls)) == [
             :warehouse_aisle_east,
             :warehouse_aisle_west,
             :warehouse_partition
           ]

    assert world.walls[:warehouse_aisle_west].material == :metal
    assert world.walls[:warehouse_aisle_east].material == :metal
    assert world.walls[:warehouse_partition].material == :drywall

    assert Scenario.warehouse_ellipse() == {{1.2, 0.0}, 1.6, 1.5}
    assert_within_bounds(world, Scenario.bounds("warehouse"))
    assert Scenario.world(:warehouse) == world
    assert Scenario.name("warehouse") == "Metal warehouse"
  end

  test "showcase scenarios step cleanly, stay in bounds, and render frames" do
    for id <- ["corridor", "office_glass", "urban_canyon", "warehouse"] do
      world = Scenario.world(id)
      stepped = Scenario.step(world, id, 0.25)

      assert_in_delta stepped.time_s, 0.25, 1.0e-12
      assert World.node(stepped, :tx1) == World.node(world, :tx1)
      refute World.node(stepped, :rx1).pos == World.node(world, :rx1).pos
      assert_within_bounds(stepped, Scenario.bounds(id))

      # A full revolution (~314 s at 0.02 rad/s) must never leave the viewport.
      orbited =
        Enum.reduce(1..1_256, world, fn _i, acc -> Scenario.step(acc, id, 0.25) end)

      assert_within_bounds(orbited, Scenario.bounds(id))

      frame = Chronos.SimFrame.from_world(stepped, tick: 1)
      assert Map.has_key?(frame, :nodes)
      assert Map.has_key?(frame, :walls)
      assert Map.has_key?(frame, :paths)
      assert Map.has_key?(frame, :metrics)
      assert length(frame.walls) == map_size(world.walls)
    end
  end

  test "absolute_noise_opts are the tuned first-paint receiver terms" do
    opts = Scenario.absolute_noise_opts()

    assert opts[:noise_figure_db] == 40.0
    assert opts[:bandwidth_hz] == 100_000_000.0
  end

  test "atom scenario ids behave like string ids" do
    world = Scenario.world(:orbit)
    assert Scenario.step(world, :orbit, 0.3) == Scenario.step(world, "orbit", 0.3)
  end

  test "unknown scenarios fall back to linear World.step/2" do
    world =
      World.new()
      |> World.add_node(%World.Node{
        id: :rx1,
        type: :rx,
        pos: {1.0, 1.0, 0.0},
        vel: {2.0, -1.0, 0.0}
      })

    stepped = Scenario.step(world, "custom", 0.5)

    assert stepped == World.step(world, 0.5)
    assert World.node(stepped, :rx1).pos == {2.0, 0.5, 0.0}
    assert stepped.time_s == 0.5
  end

  test "a known scenario without the orbit receiver also falls back to linear stepping" do
    world =
      World.new()
      |> World.add_node(%World.Node{
        id: :tx1,
        type: :tx,
        pos: {0.0, 0.0, 0.0},
        vel: {1.0, 0.0, 0.0}
      })

    assert Scenario.step(world, "orbit", 0.5) == World.step(world, 0.5)
  end

  defp assert_within_bounds(%World{} = world, bounds) do
    for node <- Map.values(world.nodes) do
      assert_position_in_bounds(node.pos, bounds)
    end

    for wall <- Map.values(world.walls), vertex <- wall.vertices do
      assert_position_in_bounds(vertex, bounds)
    end
  end

  defp add({ax, ay, az}, {bx, by, bz}), do: {ax + bx, ay + by, az + bz}

  defp sub({ax, ay, az}, {bx, by, bz}), do: {ax - bx, ay - by, az - bz}

  defp scale({x, y, z}, factor), do: {x * factor, y * factor, z * factor}

  defp dot({ax, ay, az}, {bx, by, bz}), do: ax * bx + ay * by + az * bz

  defp distance(a, b), do: a |> sub(b) |> norm()

  defp norm({x, y, z}), do: :math.sqrt(x * x + y * y + z * z)

  defp normalize(vector) do
    magnitude = norm(vector)

    if magnitude == 0.0 do
      {0.0, 0.0, 0.0}
    else
      scale(vector, 1.0 / magnitude)
    end
  end
end
