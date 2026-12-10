defmodule Chronos.PanelEditTest do
  @moduledoc """
  Pure server-side property-edit validation for the editing panel (#35).
  Every edit preserves x/y; ranges mirror ChronosWeb.ApiParams; the client is
  never trusted.
  """
  use ExUnit.Case, async: true

  alias Chronos.Material
  alias Chronos.PanelEdit
  alias Chronos.Scenario
  alias Chronos.World

  defp world, do: Scenario.world("orbit")
  defp bounds, do: Scenario.bounds("orbit")

  describe "range constants" do
    test "match the design lock" do
      assert PanelEdit.attenuation_range() == {0.0, 40.0}
      assert PanelEdit.z_range() == {-5.0, 5.0}
      assert PanelEdit.max_walls() == 1024
      assert PanelEdit.max_txs() == 4
    end
  end

  describe "set_wall_attenuation/3" do
    test "sets an explicit override that replaces the reflection loss only" do
      {:ok, updated} = PanelEdit.set_wall_attenuation(world(), "wall_x", 25.0)
      wall = World.wall(updated, :wall_x)
      assert wall.attenuation_db == 25.0
      assert Material.reflection_loss_db(wall) == 25.0
      # Transmission and diffraction still come from the material (brick).
      assert Material.transmission_loss_db(wall) == 10.0
      assert Material.diffraction_loss_db(wall) == 4.0
    end

    test "nil clears the override (Auto: use the material)" do
      {:ok, explicit} = PanelEdit.set_wall_attenuation(world(), "wall_x", 25.0)
      {:ok, auto} = PanelEdit.set_wall_attenuation(explicit, "wall_x", nil)
      wall = World.wall(auto, :wall_x)
      assert wall.attenuation_db == nil
      assert Material.reflection_loss_db(wall) == 4.0
    end

    test "accepts the boundary values 0 and 40" do
      for db <- [0, 0.0, 40, 40.0] do
        assert {:ok, updated} = PanelEdit.set_wall_attenuation(world(), "wall_x", db)
        assert World.wall(updated, :wall_x).attenuation_db == db
      end
    end

    test "rejects out-of-range, negative, and non-number values" do
      for db <- [-0.5, -1, 40.5, 100, 1.0e308, "12", :foo, true] do
        assert {:error, :invalid_value} = PanelEdit.set_wall_attenuation(world(), "wall_x", db)
      end
    end

    test "rejects unknown and non-string wall ids" do
      assert {:error, :unknown_entity} = PanelEdit.set_wall_attenuation(world(), "nope", 5)
      assert {:error, :invalid_payload} = PanelEdit.set_wall_attenuation(world(), :wall_x, 5)
    end
  end

  describe "set_node_z/3" do
    test "sets z while preserving x/y and velocity" do
      original = World.node(world(), :rx1)
      {:ok, updated} = PanelEdit.set_node_z(world(), "rx1", 2.5)
      node = World.node(updated, :rx1)
      {x, y, _} = original.pos
      assert node.pos == {x, y, 2.5}
      assert node.vel == original.vel
    end

    test "accepts the boundary values -5 and +5" do
      for z <- [-5, 5, -5.0, 5.0] do
        assert {:ok, updated} = PanelEdit.set_node_z(world(), "tx1", z)
        assert elem(World.node(updated, :tx1).pos, 2) == z
      end
    end

    test "rejects out-of-range and non-number values" do
      for z <- [-5.1, 5.1, 100, -100, 1.0e308, "1", nil, :foo] do
        assert {:error, :invalid_value} = PanelEdit.set_node_z(world(), "tx1", z)
      end
    end

    test "rejects unknown and non-string node ids" do
      assert {:error, :unknown_entity} = PanelEdit.set_node_z(world(), "nope", 1)
      assert {:error, :invalid_payload} = PanelEdit.set_node_z(world(), :tx1, 1)
    end
  end

  describe "set_wall_z/3" do
    test "translates every vertex by the same delta, preserving x/y and extent" do
      # wall_x spans z -1..1 (reference height 0).
      {:ok, updated} = PanelEdit.set_wall_z(world(), "wall_x", 3.0)
      wall = World.wall(updated, :wall_x)
      assert Enum.map(wall.vertices, &elem(&1, 2)) == [2.0, 2.0, 4.0, 4.0]
      assert World.wall_z(wall) == 3.0

      original = World.wall(world(), :wall_x)

      for {{ox, oy, _}, {nx, ny, _}} <- Enum.zip(original.vertices, wall.vertices) do
        assert {ox, oy} == {nx, ny}
      end

      # Vertical extent (2 m) and normal are unchanged.
      assert wall.normal == original.normal
    end

    test "a flat wall (single shared z) lands exactly at the requested height" do
      flat = %World.Wall{
        id: "flat",
        vertices: [{0.0, 0.0, 1.0}, {1.0, 0.0, 1.0}, {1.0, 1.0, 1.0}],
        normal: {0.0, 0.0, 1.0}
      }

      w = World.add_wall(World.new(), flat)
      {:ok, updated} = PanelEdit.set_wall_z(w, "flat", -2.5)
      assert Enum.map(World.wall(updated, "flat").vertices, &elem(&1, 2)) == [-2.5, -2.5, -2.5]
    end

    test "accepts the boundary values and rejects out-of-range values" do
      for z <- [-5, 5] do
        assert {:ok, _} = PanelEdit.set_wall_z(world(), "wall_x", z)
      end

      for z <- [-5.5, 5.5, "0", nil] do
        assert {:error, :invalid_value} = PanelEdit.set_wall_z(world(), "wall_x", z)
      end
    end

    test "rejects unknown and non-string wall ids" do
      assert {:error, :unknown_entity} = PanelEdit.set_wall_z(world(), "nope", 1)
      assert {:error, :invalid_payload} = PanelEdit.set_wall_z(world(), :wall_x, 1)
    end
  end

  describe "set_wall_material/3" do
    test "accepts string and atom catalogue ids and updates the losses" do
      for id <- ["metal", :metal] do
        {:ok, updated} = PanelEdit.set_wall_material(world(), "wall_x", id)
        wall = World.wall(updated, :wall_x)
        assert wall.material == :metal
        assert Material.reflection_loss_db(wall) == 0.5
        assert Material.transmission_loss_db(wall) == 40.0
      end
    end

    test "an explicit attenuation override survives a material change" do
      {:ok, w} = PanelEdit.set_wall_attenuation(world(), "wall_x", 12.0)
      {:ok, updated} = PanelEdit.set_wall_material(w, "wall_x", "glass")
      wall = World.wall(updated, :wall_x)
      assert wall.attenuation_db == 12.0
      assert Material.reflection_loss_db(wall) == 12.0
      assert Material.transmission_loss_db(wall) == 3.0
    end

    test "rejects ids outside the 11-material catalogue" do
      for id <- ["unobtainium", "", "concrete ", nil, 123, :vibranium] do
        assert {:error, :invalid_value} = PanelEdit.set_wall_material(world(), "wall_x", id)
      end
    end

    test "rejects unknown and non-string wall ids" do
      assert {:error, :unknown_entity} = PanelEdit.set_wall_material(world(), "nope", "glass")
      assert {:error, :invalid_payload} = PanelEdit.set_wall_material(world(), :wall_x, "glass")
    end
  end

  describe "add_wall/2" do
    test "adds a short default wall near the viewport center, nodes untouched" do
      original = world()
      {:ok, updated} = PanelEdit.add_wall(original, bounds())

      assert map_size(updated.walls) == map_size(original.walls) + 1
      assert updated.nodes == original.nodes

      wall = World.wall(updated, "wall_1")
      assert wall.material == :concrete
      assert wall.attenuation_db == nil
      assert wall.normal == {1.0, 0.0, 0.0}

      # 1 m long (y), 1 m tall (z), centered near the bounds center.
      ys = Enum.map(wall.vertices, &elem(&1, 1))
      zs = Enum.map(wall.vertices, &elem(&1, 2))
      assert_in_delta Enum.max(ys) - Enum.min(ys), 1.0, 1.0e-9
      assert_in_delta Enum.max(zs) - Enum.min(zs), 1.0, 1.0e-9

      %{min: {min_x, min_y}, max: {max_x, max_y}} = bounds()
      cx = (min_x + max_x) / 2.0
      cy = (min_y + max_y) / 2.0

      for {x, y, _} <- wall.vertices do
        assert abs(x - cx) <= 2.0
        assert abs(y - cy) <= 0.5 + 1.0e-9
      end
    end

    test "repeated adds get unique ids and stay bounded" do
      {:ok, w1} = PanelEdit.add_wall(world(), bounds())
      {:ok, w2} = PanelEdit.add_wall(w1, bounds())
      assert World.wall(w2, "wall_1")
      assert World.wall(w2, "wall_2")
      assert map_size(w2.walls) == 4
    end

    test "rejects adds at the scene wall cap without touching the world" do
      full =
        Enum.reduce(1..PanelEdit.max_walls(), World.new(), fn i, acc ->
          World.add_wall(acc, %World.Wall{
            id: "w#{i}",
            vertices: [{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {1.0, 1.0, 0.0}],
            normal: {0.0, 0.0, 1.0}
          })
        end)

      assert {:error, :wall_cap_reached} = PanelEdit.add_wall(full, bounds())
      assert map_size(full.walls) == PanelEdit.max_walls()
    end
  end

  describe "remove_wall/2" do
    test "removes by id and never touches nodes" do
      original = world()
      {:ok, updated} = PanelEdit.remove_wall(original, "wall_x")
      assert World.wall(updated, :wall_x) == nil
      assert World.wall(updated, :wall_y)
      assert updated.nodes == original.nodes
    end

    test "rejects unknown and non-string ids" do
      assert {:error, :unknown_entity} = PanelEdit.remove_wall(world(), "nope")
      assert {:error, :invalid_payload} = PanelEdit.remove_wall(world(), :wall_x)
    end
  end

  describe "add_tx/2" do
    test "adds a TX inside bounds with the smallest unused tx id" do
      original = world()
      {:ok, updated} = PanelEdit.add_tx(original, bounds())

      # The scenario TX is keyed :tx1, which stringifies to "tx1", so the
      # smallest unused id is "tx2".
      assert txs = World.nodes_by_type(updated, :tx)
      assert length(txs) == 2
      added = Enum.find(txs, &(&1.id == "tx2"))
      assert added != nil
      assert added.type == :tx
      assert added.vel == {0.0, 0.0, 0.0}

      %{min: {x0, y0}, max: {x1, y1}} = bounds()
      {x, y, z} = added.pos
      assert x >= x0 and x <= x1
      assert y >= y0 and y <= y1
      assert z == 0.0

      # Nodes other than the new AP are untouched.
      assert World.node(updated, :rx1) == World.node(original, :rx1)
      assert World.node(updated, :tx1) == World.node(original, :tx1)
    end

    test "repeated adds pick the next ids and stay inside bounds" do
      {:ok, w1} = PanelEdit.add_tx(world(), bounds())
      {:ok, w2} = PanelEdit.add_tx(w1, bounds())

      assert World.node(w2, "tx2")
      assert World.node(w2, "tx3")
      assert length(World.nodes_by_type(w2, :tx)) == 3

      %{min: {x0, y0}, max: {x1, y1}} = bounds()

      for node <- World.nodes_by_type(w2, :tx) do
        {x, y, _z} = node.pos
        assert x >= x0 and x <= x1
        assert y >= y0 and y <= y1
      end
    end

    test "rejects adds at the TX cap without touching the world" do
      {:ok, w1} = PanelEdit.add_tx(world(), bounds())
      {:ok, w2} = PanelEdit.add_tx(w1, bounds())
      {:ok, w3} = PanelEdit.add_tx(w2, bounds())
      assert length(World.nodes_by_type(w3, :tx)) == PanelEdit.max_txs()
      assert {:error, :tx_cap_reached} = PanelEdit.add_tx(w3, bounds())
    end

    test "places at the bounds center when no TX exists yet" do
      rx_only =
        World.add_node(World.new(), %World.Node{
          id: :rx1,
          type: :rx,
          pos: {0.0, 0.0, 0.0},
          vel: {0.0, 0.0, 0.0}
        })

      {:ok, updated} = PanelEdit.add_tx(rx_only, %{min: {-3.0, -3.0}, max: {4.4, 3.0}})
      assert [tx] = World.nodes_by_type(updated, :tx)
      assert tx.id == "tx1"
      # Center is ((−3 + 4.4) / 2, 0) = (0.7, 0.0).
      assert_in_delta elem(tx.pos, 0), 0.7, 1.0e-9
      assert_in_delta elem(tx.pos, 1), 0.0, 1.0e-9
      assert elem(tx.pos, 2) == 0.0
    end

    test "falls through to tx5 when tx1..tx4 are all taken by receivers" do
      rx_world =
        Enum.reduce(1..4, World.new(), fn i, acc ->
          World.add_node(acc, %World.Node{
            id: "tx#{i}",
            type: :rx,
            pos: {0.0, 0.0, 0.0},
            vel: {0.0, 0.0, 0.0}
          })
        end)

      {:ok, updated} = PanelEdit.add_tx(rx_world, %{min: {-3.0, -3.0}, max: {4.4, 3.0}})

      assert [tx] = World.nodes_by_type(updated, :tx)
      assert tx.id == "tx5"
    end

    test "places the new AP at least 0.35 m from a single centered TX" do
      centered =
        World.add_node(World.new(), %World.Node{
          id: :tx1,
          type: :tx,
          pos: {0.7, 0.0, 0.0},
          vel: {0.0, 0.0, 0.0}
        })

      {:ok, updated} = PanelEdit.add_tx(centered, %{min: {-3.0, -3.0}, max: {4.4, 3.0}})

      assert [new_tx] = World.nodes_by_type(updated, :tx) |> Enum.reject(&(&1.id == :tx1))
      {x, y, _z} = new_tx.pos
      distance = :math.sqrt((x - 0.7) * (x - 0.7) + (y - 0.0) * (y - 0.0))
      assert distance >= 0.35
    end
  end

  describe "remove_tx/2" do
    test "removes a TX when more than one remains" do
      {:ok, with_tx2} = PanelEdit.add_tx(world(), bounds())
      {:ok, updated} = PanelEdit.remove_tx(with_tx2, "tx2")

      assert World.node(updated, "tx2") == nil
      assert World.node(updated, :tx1)
      assert length(World.nodes_by_type(updated, :tx)) == 1
    end

    test "rejects removing the last TX with :min_tx" do
      assert {:error, :min_tx} = PanelEdit.remove_tx(world(), "tx1")
    end

    test "rejects removing a receiver with :invalid_value" do
      {:ok, with_tx2} = PanelEdit.add_tx(world(), bounds())
      assert {:error, :invalid_value} = PanelEdit.remove_tx(with_tx2, "rx1")
    end

    test "rejects unknown and non-string ids" do
      assert {:error, :unknown_entity} = PanelEdit.remove_tx(world(), "nope")
      assert {:error, :invalid_payload} = PanelEdit.remove_tx(world(), :tx1)
    end
  end

  describe "apply_template/3" do
    defp assert_walls_inside_bounds(walls, b) do
      %{min: {x0, y0}, max: {x1, y1}} = b

      for wall <- walls, {x, y, _z} <- wall.vertices do
        assert x >= x0 and x <= x1
        assert y >= y0 and y <= y1
      end
    end

    test "room replaces all walls with a 4-wall drywall enclosure" do
      original = world()
      assert {:ok, updated, "Room"} = PanelEdit.apply_template(original, bounds(), "room")

      walls = Map.values(updated.walls)
      assert length(walls) == 4
      assert Enum.all?(walls, &(&1.material == :drywall))
      assert Enum.all?(walls, &(&1.attenuation_db == nil))

      assert Enum.map(walls, & &1.id) |> Enum.sort() ==
               ["template_room_1", "template_room_2", "template_room_3", "template_room_4"]

      assert updated.nodes == original.nodes
      assert_walls_inside_bounds(walls, bounds())
    end

    test "template wall ids are template-scoped and disjoint across templates" do
      ids =
        for template <- ["room", "corridor", "office"], into: %{} do
          {:ok, updated, _label} = PanelEdit.apply_template(world(), bounds(), template)
          {template, MapSet.new(Map.keys(updated.walls))}
        end

      assert ids["room"] ==
               MapSet.new(~w(template_room_1 template_room_2 template_room_3 template_room_4))

      assert ids["corridor"] ==
               MapSet.new(~w(template_corridor_1 template_corridor_2 template_corridor_3))

      assert ids["office"] ==
               MapSet.new(~w(template_office_1 template_office_2 template_office_3))

      for template <- ["room", "corridor", "office"],
          other <- ["room", "corridor", "office"],
          template < other do
        assert MapSet.disjoint?(ids[template], ids[other])
      end
    end

    test "room has a ~25% doorway gap on the right wall" do
      {:ok, updated, "Room"} = PanelEdit.apply_template(world(), bounds(), "room")
      walls = Map.values(updated.walls)
      # Right wall is the vertical segment at maximal x, spanning 75% of its
      # full side (lower portion kept; upper quarter is the doorway gap).
      %{min: {_x0, y0}, max: {_x1, y1}} = bounds()
      full_span = 0.6 * (y1 - y0)
      right_x = walls |> Enum.flat_map(& &1.vertices) |> Enum.map(&elem(&1, 0)) |> Enum.max()
      right = Enum.find(walls, fn w -> Enum.all?(w.vertices, &(elem(&1, 0) == right_x)) end)
      assert right
      ys = Enum.map(right.vertices, &elem(&1, 1))
      span = Enum.max(ys) - Enum.min(ys)
      assert_in_delta span / full_span, 0.75, 0.01
      # Gap reaches the top corner: max y is below the top edge (ry1).
      all_ys = Enum.flat_map(walls, fn w -> Enum.map(w.vertices, &elem(&1, 1)) end)
      refute Enum.max(ys) == Enum.max(all_ys)
    end

    test "corridor replaces all walls with 2 concrete + 1 glass cross-partition walls" do
      assert {:ok, updated, "Corridor"} =
               PanelEdit.apply_template(world(), bounds(), "corridor")

      walls = Map.values(updated.walls)
      assert length(walls) == 3
      assert Enum.count(walls, &(&1.material == :concrete)) == 2
      assert Enum.count(walls, &(&1.material == :glass)) == 1
      # Concrete walls are horizontal (constant y, spanning x); the glass
      # partition is vertical (constant x, spanning y).
      concrete = Enum.filter(walls, &(&1.material == :concrete))
      glass = Enum.find(walls, &(&1.material == :glass))
      for w <- concrete, do: assert(length(Enum.uniq(Enum.map(w.vertices, &elem(&1, 1)))) == 1)
      assert length(Enum.uniq(Enum.map(glass.vertices, &elem(&1, 0)))) == 1
      assert_walls_inside_bounds(walls, bounds())
    end

    test "office replaces all walls with 1 concrete core + 2 glass partitions" do
      assert {:ok, updated, "Office"} = PanelEdit.apply_template(world(), bounds(), "office")

      walls = Map.values(updated.walls)
      assert length(walls) == 3
      assert Enum.count(walls, &(&1.material == :concrete)) == 1
      assert Enum.count(walls, &(&1.material == :glass)) == 2
      assert_walls_inside_bounds(walls, bounds())
    end

    test "templates fit inside bounds with ~15% inset margin" do
      for template <- ["room", "corridor", "office"] do
        {:ok, updated, _label} = PanelEdit.apply_template(world(), bounds(), template)
        %{min: {x0, y0}, max: {x1, y1}} = bounds()
        width = x1 - x0
        height = y1 - y0

        for wall <- Map.values(updated.walls), {x, y, _z} <- wall.vertices do
          assert x >= x0 + 0.15 * width - 1.0e-9 and x <= x1 - 0.15 * width + 1.0e-9
          assert y >= y0 + 0.15 * height - 1.0e-9 and y <= y1 - 0.15 * height + 1.0e-9
        end
      end
    end

    test "unknown template names are rejected" do
      for bad <- ["castle", "", "ROOM", :room, nil, 42] do
        assert {:error, :unknown_template} =
                 PanelEdit.apply_template(world(), bounds(), bad)
      end
    end
  end
end
