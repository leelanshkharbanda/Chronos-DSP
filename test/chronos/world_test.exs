defmodule Chronos.WorldTest do
  use ExUnit.Case, async: true

  alias Chronos.World

  test "new world starts empty" do
    world = World.new()
    assert world.time_s == 0.0
    assert world.nodes == %{}
    assert world.walls == %{}
  end

  test "add_node and node lookup" do
    world = World.new()
    node = %World.Node{id: :tx1, type: :tx, pos: {0.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
    world = World.add_node(world, node)
    assert World.node(world, :tx1) == node
  end

  test "add_wall and wall lookup" do
    world = World.new()

    wall = %World.Wall{
      id: :w1,
      vertices: [{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {1.0, 1.0, 0.0}, {0.0, 1.0, 0.0}],
      normal: {0.0, 0.0, 1.0},
      attenuation_db: 3.0
    }

    world = World.add_wall(world, wall)
    assert World.wall(world, :w1) == wall
  end

  test "nodes_by_type returns matching nodes" do
    world =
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
        pos: {1.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    assert [tx] = World.nodes_by_type(world, :tx)
    assert tx.id == :tx1
  end

  test "step updates positions and time" do
    world =
      World.new()
      |> World.add_node(%World.Node{
        id: :rx1,
        type: :rx,
        pos: {0.0, 0.0, 0.0},
        vel: {1.0, 2.0, -1.0}
      })

    world = World.step(world, 0.5)
    assert %{pos: {0.5, 1.0, -0.5}} = World.node(world, :rx1)
    assert world.time_s == 0.5
  end

  test "update_node updates position" do
    node = %World.Node{id: :n1, type: :rx, pos: {1.0, 1.0, 1.0}, vel: {1.0, -1.0, 0.5}}
    updated = World.update_node(node, 2.0)
    assert updated.pos == {3.0, -1.0, 2.0}
  end

  test "hold restores the position of the listed nodes only" do
    world =
      World.new()
      |> World.add_node(%World.Node{
        id: :rx1,
        type: :rx,
        pos: {0.0, 0.0, 0.0},
        vel: {1.0, 0.0, 0.0}
      })
      |> World.add_node(%World.Node{
        id: :tx1,
        type: :tx,
        pos: {0.0, 0.0, 0.0},
        vel: {1.0, 0.0, 0.0}
      })

    stepped = World.step(world, 1.0)
    assert World.node(stepped, :rx1).pos == {1.0, 0.0, 0.0}
    assert World.node(stepped, :tx1).pos == {1.0, 0.0, 0.0}

    held = World.hold(stepped, [:rx1], world)
    # The held node goes back to its pre-step position, keeping its new kinematics.
    assert World.node(held, :rx1).pos == {0.0, 0.0, 0.0}
    assert World.node(held, :rx1).vel == {1.0, 0.0, 0.0}
    assert World.node(held, :tx1).pos == {1.0, 0.0, 0.0}
  end

  test "hold matches string ids to atom ids and ignores unknown ones" do
    world =
      World.new()
      |> World.add_node(%World.Node{
        id: :rx1,
        type: :rx,
        pos: {0.0, 0.0, 0.0},
        vel: {1.0, 0.0, 0.0}
      })

    stepped = World.step(world, 1.0)
    # The string id matches the atom id; the unknown id is ignored.
    assert World.hold(stepped, ["rx1", "nope"], world).nodes == world.nodes
    assert World.hold(stepped, [], world) == stepped
  end

  test "segment_occluded_by? ignores the listed walls" do
    wall = %World.Wall{
      id: :w1,
      vertices: [{0.0, -2.0, -2.0}, {0.0, 2.0, -2.0}, {0.0, 2.0, 2.0}, {0.0, -2.0, 2.0}],
      normal: {1.0, 0.0, 0.0}
    }

    assert World.segment_occluded_by?({-1.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, [wall], [])
    refute World.segment_occluded_by?({-1.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, [wall], [:w1])
    refute World.segment_occluded_by?({-1.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, [], [])
  end

  test "segment_blocked_by? only blocks legs that pass through a wall" do
    wall = %World.Wall{
      id: :w1,
      vertices: [{0.0, -2.0, -2.0}, {0.0, 2.0, -2.0}, {0.0, 2.0, 2.0}, {0.0, -2.0, 2.0}],
      normal: {1.0, 0.0, 0.0}
    }

    # Straight through the middle of the wall: blocked.
    assert World.segment_blocked_by?({-1.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, [wall], [])

    # Ending on the wall (the wall the path bounces off): not blocked.
    refute World.segment_blocked_by?({-1.0, 0.0, 0.0}, {0.0, 0.0, 0.0}, [wall], [])

    # Grazing the edge of the wall in the middle of the leg: the signal
    # passes the edge instead of being absorbed by the wall.
    refute World.segment_blocked_by?({-1.0, -2.0, 0.0}, {1.0, -2.0, 0.0}, [wall], [])

    # An ignored wall never blocks.
    refute World.segment_blocked_by?({-1.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, [wall], [:w1])
  end

  test "grazing an edge is independent of wall vertex order" do
    # Same physical wall and same grazing leg as above, but the grazing edge
    # is now the FIRST vertex pair. Boundary classification must not depend
    # on which vertex a wall polygon starts at.
    rotated = %World.Wall{
      id: :w2,
      vertices: [{0.0, -2.0, 2.0}, {0.0, -2.0, -2.0}, {0.0, 2.0, -2.0}, {0.0, 2.0, 2.0}],
      normal: {1.0, 0.0, 0.0}
    }

    refute World.segment_blocked_by?({-1.0, -2.0, 0.0}, {1.0, -2.0, 0.0}, [rotated], [])
  end
end
