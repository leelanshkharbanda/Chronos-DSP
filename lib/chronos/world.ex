defmodule Chronos.World do
  @moduledoc """
  Mutable-by-replacement world state for the propagation simulator.

  Nodes are transmitters (`:tx`) or receivers (`:rx`) with a 3D position and
  velocity. Walls are planar polygons associated with a material. An optional
  explicit reflection attenuation can override that material's reflection loss.
  """

  alias Chronos.Geometry

  defmodule Node do
    @moduledoc "A transmitter or receiver in the world."

    @type t :: %__MODULE__{
            id: term(),
            type: :tx | :rx,
            pos: {float(), float(), float()},
            vel: {float(), float(), float()},
            waypoints: Chronos.WaypointMotion.route() | nil
          }

    @enforce_keys [:id, :type, :pos, :vel]
    defstruct [:id, :type, :pos, :vel, :waypoints]
  end

  defmodule Wall do
    @moduledoc """
    A planar polygon with a material that reflects and occludes signals.

    An optional `attenuation_db` overrides the material's reflection loss only
    when finite and non-negative; invalid overrides are ignored
    (`Chronos.Material.reflection_loss_db/1`).
    """

    @type t :: %__MODULE__{
            id: term(),
            vertices: list({float(), float(), float()}),
            normal: {float(), float(), float()},
            material: atom(),
            attenuation_db: number() | nil
          }

    @enforce_keys [:id, :vertices, :normal]
    defstruct [:id, :vertices, :normal, material: :concrete, attenuation_db: nil]
  end

  @type vec3 :: {float(), float(), float()}
  @type t :: %__MODULE__{
          time_s: float(),
          nodes: map(),
          walls: map(),
          floor_reference: Chronos.FloorReference.t() | nil
        }

  # Tolerance used when deciding whether a segment intersection happens in the
  # interior of the segment rather than at one of its ends.
  @epsilon 1.0e-9

  @enforce_keys [:time_s, :nodes, :walls]
  defstruct [:time_s, :nodes, :walls, :floor_reference]

  @spec new() :: %__MODULE__{}
  def new, do: %__MODULE__{time_s: 0.0, nodes: %{}, walls: %{}}

  @spec add_node(%__MODULE__{}, Node.t()) :: %__MODULE__{}
  def add_node(%__MODULE__{nodes: nodes} = world, %Node{id: id} = node) do
    %{world | nodes: Map.put(nodes, id, node)}
  end

  @spec add_wall(%__MODULE__{}, Wall.t()) :: %__MODULE__{}
  def add_wall(%__MODULE__{walls: walls} = world, %Wall{id: id} = wall) do
    %{world | walls: Map.put(walls, id, wall)}
  end

  @spec node(%__MODULE__{}, term()) :: Node.t() | nil
  def node(%__MODULE__{nodes: nodes}, id), do: Map.get(nodes, id)

  @doc """
  Fetches a node by its string id, `{:ok, node}` or `{:error, :unknown_entity}`.

  Shared by the scene and panel editing entry points, which receive ids from
  client payloads as strings and must reject non-binary ids uniformly.
  """
  @spec fetch_node(t(), term()) :: {:ok, Node.t()} | {:error, :invalid_payload | :unknown_entity}
  def fetch_node(_world, id) when not is_binary(id), do: {:error, :invalid_payload}

  def fetch_node(%__MODULE__{nodes: nodes}, id) do
    case Enum.find(nodes, fn {node_id, _node} -> to_string(node_id) == id end) do
      {_id, node} -> {:ok, node}
      nil -> {:error, :unknown_entity}
    end
  end

  @doc """
  Fetches a wall by its string id, `{:ok, wall}` or `{:error, :unknown_entity}`.

  The wall counterpart of `fetch_node/2`.
  """
  @spec fetch_wall(t(), term()) :: {:ok, Wall.t()} | {:error, :invalid_payload | :unknown_entity}
  def fetch_wall(_world, id) when not is_binary(id), do: {:error, :invalid_payload}

  def fetch_wall(%__MODULE__{walls: walls}, id) do
    case Enum.find(walls, fn {wall_id, _wall} -> to_string(wall_id) == id end) do
      {_id, wall} -> {:ok, wall}
      nil -> {:error, :unknown_entity}
    end
  end

  @doc """
  Returns true when the segment `a`-`b` intersects any wall polygon.

  `ignore_ids` lists the walls that are skipped, which is how a path model
  allows the walls it legitimately touches (the wall it reflects off, for
  example) without treating them as occluders.
  """
  @spec segment_occluded_by?(Geometry.vec3(), Geometry.vec3(), [Wall.t()], [term()]) ::
          boolean()
  def segment_occluded_by?(_a, _b, [], _ignore_ids), do: false

  def segment_occluded_by?(a, b, walls, ignore_ids) do
    Enum.any?(walls, fn
      %Wall{id: id, vertices: vertices, normal: normal} ->
        id not in ignore_ids and length(vertices) >= 3 and
          Geometry.segment_intersects_polygon?(a, b, vertices, normal)

      _ ->
        false
    end)
  end

  @doc """
  Returns true when the segment `a`-`b` passes *through* a wall polygon.

  Unlike `segment_occluded_by?/4`, an intersection at the very end of the
  segment does not block the path: a leg that only grazes the corner of a wall
  it does not bounce off is not blocked by that wall.
  """
  @spec segment_blocked_by?(Geometry.vec3(), Geometry.vec3(), [Wall.t()], [term()]) ::
          boolean()
  def segment_blocked_by?(a, b, walls, ignore_ids) do
    Enum.any?(walls, fn
      %Wall{id: id, vertices: vertices, normal: normal} ->
        id not in ignore_ids and length(vertices) >= 3 and
          blocks?(a, b, vertices, normal)

      _ ->
        false
    end)
  end

  defp blocks?(a, b, vertices, normal) do
    case Geometry.segment_plane_intersect(a, b, hd(vertices), normal) do
      {:ok, point, t} ->
        # Only an intersection in the interior of the leg, and strictly inside
        # the wall, blocks the leg. A leg that ends on a wall (the wall it
        # bounces off) or that grazes a wall edge passes it.
        t > @epsilon and t < 1.0 - @epsilon and
          Geometry.point_strictly_inside_polygon?(point, vertices, normal)

      _ ->
        false
    end
  end

  @doc """
  Moves an existing node to a new position and velocity.

  Returns `{:ok, world}` or `{:error, :unknown_node}`. Prefer this over
  `add_node/2` when updating kinematics because it will not silently create a
  node with a typoed id.
  """
  @spec move_node(t(), term(), vec3(), vec3()) :: {:ok, t()} | {:error, :unknown_node}
  def move_node(world, id, pos, vel) do
    update_entity(world, :nodes, id, :unknown_node, fn node ->
      %{node | pos: pos, vel: vel}
    end)
  end

  @spec wall(%__MODULE__{}, term()) :: Wall.t() | nil
  def wall(%__MODULE__{walls: walls}, id), do: Map.get(walls, id)

  @doc """
  Removes a wall by id. Returns `{:ok, world}` or `{:error, :unknown_wall}`.
  Only walls are touched; nodes are untouched here (see `remove_node/2`).
  """
  @spec remove_wall(t(), term()) :: {:ok, t()} | {:error, :unknown_wall}
  def remove_wall(%__MODULE__{walls: walls} = world, id) do
    case Map.pop(walls, id) do
      {nil, _walls} -> {:error, :unknown_wall}
      {_wall, remaining} -> {:ok, %{world | walls: remaining}}
    end
  end

  @doc """
  Removes a node by id. Returns `{:ok, world}` or `{:error, :unknown_node}`.
  Walls are never touched. Callers (`Chronos.PanelEdit`) enforce the TX
  min/max counts before removing.
  """
  @spec remove_node(t(), term()) :: {:ok, t()} | {:error, :unknown_node}
  def remove_node(%__MODULE__{nodes: nodes} = world, id) do
    case Map.pop(nodes, id) do
      {nil, _} -> {:error, :unknown_node}
      {_removed, rest} -> {:ok, %{world | nodes: rest}}
    end
  end

  @doc """
  Sets a node's z height, preserving its x/y position and velocity.
  Returns `{:ok, world}` or `{:error, :unknown_node}`.
  """
  @spec set_node_z(t(), term(), number()) :: {:ok, t()} | {:error, :unknown_node}
  def set_node_z(world, id, z) do
    update_entity(world, :nodes, id, :unknown_node, fn %Node{pos: {x, y, _}} = node ->
      %{node | pos: {x, y, z * 1.0}}
    end)
  end

  @doc """
  The wall's reference height: the mean z of its vertices. The panel's single
  per-wall z field displays and edits this value (#35).
  """
  @spec wall_z(Wall.t()) :: float()
  def wall_z(%Wall{vertices: []}), do: 0.0

  def wall_z(%Wall{vertices: vertices}) do
    Enum.sum(Enum.map(vertices, fn {_x, _y, z} -> z end)) / length(vertices)
  end

  @doc """
  Moves a wall to a new reference height (`wall_z/1`), preserving x/y.

  Every vertex is shifted by the SAME delta `z - wall_z(wall)`, so the wall
  keeps its shape and vertical extent (a vertical wall stays vertical). This
  is a pure z translation: setting all vertices to one flat z would collapse
  the default vertical walls to a degenerate line. For a wall whose vertices
  already share one z, the shift is equivalent to setting that z directly.
  Returns `{:ok, world}` or `{:error, :unknown_wall}`.
  """
  @spec set_wall_z(t(), term(), number()) :: {:ok, t()} | {:error, :unknown_wall}
  def set_wall_z(world, id, z) do
    update_entity(world, :walls, id, :unknown_wall, fn %Wall{vertices: vertices} = wall ->
      delta = z * 1.0 - wall_z(wall)
      %{wall | vertices: Enum.map(vertices, fn {x, y, vz} -> {x, y, vz + delta} end)}
    end)
  end

  @doc """
  Sets a wall's material id (a `Chronos.Material` catalogue atom).
  Returns `{:ok, world}` or `{:error, :unknown_wall}`. Catalogue membership is
  validated by the caller (`Chronos.PanelEdit` / `ChronosWeb.ApiParams`).
  """
  @spec set_wall_material(t(), term(), atom()) :: {:ok, t()} | {:error, :unknown_wall}
  def set_wall_material(world, id, material) do
    update_entity(world, :walls, id, :unknown_wall, &%{&1 | material: material})
  end

  @doc """
  Sets a wall's explicit reflection-loss override, or clears it with `nil`
  ("Auto": the material's reflection loss applies, `Chronos.Material`).
  Returns `{:ok, world}` or `{:error, :unknown_wall}`.
  """
  @spec set_wall_attenuation(t(), term(), number() | nil) ::
          {:ok, t()} | {:error, :unknown_wall}
  def set_wall_attenuation(world, id, attenuation_db) do
    update_entity(world, :walls, id, :unknown_wall, &%{&1 | attenuation_db: attenuation_db})
  end

  # One update shape for both entities: fetch, transform, put back, or the
  # entity-specific error tag. `collection` is `:nodes` or `:walls`.
  defp update_entity(%__MODULE__{} = world, collection, id, error, fun) do
    entities = Map.fetch!(world, collection)

    case Map.fetch(entities, id) do
      {:ok, entity} -> {:ok, Map.put(world, collection, Map.put(entities, id, fun.(entity)))}
      :error -> {:error, error}
    end
  end

  @doc """
  Returns a fresh unique wall id (`"wall_1"`, `"wall_2"`, ...) not present in
  the world, for the panel's add-wall button (#35). Ids stay strings so
  untrusted sessions never grow the atom table.
  """
  @spec next_wall_id(t()) :: String.t()
  def next_wall_id(%__MODULE__{walls: walls}) do
    existing = MapSet.new(walls, fn {id, _wall} -> to_string(id) end)

    Stream.iterate(1, &(&1 + 1))
    |> Enum.find_value(fn n ->
      id = "wall_#{n}"
      if MapSet.member?(existing, id), do: nil, else: id
    end)
  end

  @doc """
  Serializes the world as a named scene map for `Chronos.SceneStore` (#36).

  String keys and string ids throughout: atom ids are stringified, never the
  reverse, so untrusted scene data never grows the atom table (the inverse
  conversion is `Chronos.SceneStore.scene_to_world/1`). Positions and
  velocities become `[x, y, z]` float lists; walls carry their catalogue
  material id and include `attenuation_db` only when an explicit override is
  set. Nodes and walls are sorted by id so repeated saves are byte-stable.
  Pass `description: text` to attach an optional scene description.
  """
  @spec to_scene(t(), String.t(), keyword()) :: map()
  def to_scene(%__MODULE__{} = world, name, opts \\ []) when is_binary(name) do
    scene = %{
      "name" => name,
      "nodes" =>
        world.nodes
        |> Map.values()
        |> Enum.sort_by(&to_string(&1.id))
        |> Enum.map(&node_to_scene/1),
      "walls" =>
        world.walls
        |> Map.values()
        |> Enum.sort_by(&to_string(&1.id))
        |> Enum.map(&wall_to_scene/1)
    }

    case Keyword.get(opts, :description) do
      description when is_binary(description) -> Map.put(scene, "description", description)
      _other -> scene
    end
  end

  defp node_to_scene(%Node{id: id, type: type, pos: pos, vel: vel}) do
    %{
      "id" => to_string(id),
      "type" => Atom.to_string(type),
      "pos" => vec_to_list(pos),
      "vel" => vec_to_list(vel)
    }
  end

  defp wall_to_scene(%Wall{} = wall) do
    base = %{
      "id" => to_string(wall.id),
      "vertices" => Enum.map(wall.vertices, &vec_to_list/1),
      "normal" => vec_to_list(wall.normal),
      "material" => to_string(wall.material)
    }

    if is_nil(wall.attenuation_db),
      do: base,
      else: Map.put(base, "attenuation_db", wall.attenuation_db)
  end

  defp vec_to_list({x, y, z}), do: [x * 1.0, y * 1.0, z * 1.0]

  @spec nodes_by_type(%__MODULE__{}, atom()) :: list(Node.t())
  def nodes_by_type(%__MODULE__{nodes: nodes}, type) do
    nodes
    |> Map.values()
    |> Enum.filter(&(&1.type == type))
  end

  @spec step(%__MODULE__{}, float()) :: %__MODULE__{}
  def step(%__MODULE__{} = world, dt) do
    nodes =
      world.nodes
      |> Enum.map(fn {id, node} -> {id, update_node(node, dt)} end)
      |> Map.new()

    %{world | nodes: nodes, time_s: world.time_s + dt}
  end

  @doc """
  Restores the position of each node in `hold_ids` from `source`.

  Used after a kinematic step that moves every node: the ids the user is
  editing (compared as strings, atom or string ids alike) get the position
  they had before the step, so a dropped node stays where the pointer left it
  while the rest of the world keeps its own motion. Ids missing from either
  world are ignored.
  """
  @spec hold(t(), [term()], t()) :: t()
  def hold(%__MODULE__{} = world, hold_ids, %__MODULE__{} = source) do
    held = MapSet.new(hold_ids, &to_string/1)

    nodes =
      Map.new(world.nodes, fn {id, node} ->
        with true <- MapSet.member?(held, to_string(id)),
             %Node{} = kept <- node(source, id) do
          {id, %{node | pos: kept.pos}}
        else
          _ -> {id, node}
        end
      end)

    %{world | nodes: nodes}
  end

  @spec update_node(Node.t(), float()) :: Node.t()
  def update_node(%Node{pos: {x, y, z}, vel: {vx, vy, vz}} = node, dt) do
    %Node{node | pos: {x + vx * dt, y + vy * dt, z + vz * dt}}
  end
end
