defmodule Chronos.PanelEdit do
  @moduledoc """
  Server-side validation and application of editing-panel property commits
  (issue #35, slice 3 of #20). Sibling of `Chronos.SceneEdit` (drag commits):
  the panel edits properties, not XY geometry, so every function here preserves
  x/y. The client is never trusted — `ChronosWeb.SimLive` parses and validates
  form values through `ChronosWeb.ApiParams` first, and this module re-guards
  types, ranges, catalogue membership, entity existence, and the scene caps
  before touching the world. Commits reach the session through
  `Chronos.SimServer.update_world/2`.

  Semantics:

    * Attenuation override — a finite number in `0..40` dB sets
      `wall.attenuation_db`, overriding ONLY the material's reflection loss
      (`Chronos.Material.reflection_loss_db/1`). `nil` means "Auto (use
      material)": the override is cleared and the material's value applies.
    * z height — a finite number in `-5..+5` m. For a node it replaces pos z
      (x/y and velocity preserved). For a wall the single field edits the
      wall's reference height (`Chronos.World.wall_z/1`, the mean vertex z):
      every vertex shifts by the same delta, keeping the wall's shape and
      vertical extent. Drag never edits z (#34).
    * Material — must be one of the 11 `Chronos.Material` catalogue ids.
    * Add/remove TX — adds a transmitter (AP) at the opposite-quadrant point
      from the existing TX centroid, capped at `max_txs/0` (4); removes one
      only while more than one TX remains. Receivers are never added or removed.
    * Add wall — creates a short default vertical wall near the viewport
      center, bounded by the scene item cap (`Chronos.SceneStore`, 1024
      walls) so edited worlds stay saveable.
  """

  alias Chronos.Channel.Physics
  alias Chronos.Material
  alias Chronos.SceneStore
  alias Chronos.World

  # Range constants are the single source for the form boundaries;
  # ChronosWeb.ApiParams delegates its range getters here.
  @attenuation_range {0.0, 40.0}
  @z_range {-5.0, 5.0}
  @default_wall_half_length 0.5
  @default_wall_half_height 0.5
  # Repeated adds stagger along x so new walls do not stack exactly.
  @add_stagger 0.25
  @add_stagger_period 8
  # Access-point (TX) count bounds for the multi-AP panel controls. The cap
  # keeps the pushed frame and the path search bounded; the minimum keeps a
  # scene with at least one transmitter to link against.
  @max_txs 4

  @doc "The attenuation-override bounds in dB (`0..40`), per the design lock."
  @spec attenuation_range() :: {float(), float()}
  def attenuation_range, do: @attenuation_range

  @doc "The z-height bounds in metres (`-5..+5`), per the design lock."
  @spec z_range() :: {float(), float()}
  def z_range, do: @z_range

  @doc "Maximum walls in an edited world (the scene item cap)."
  @spec max_walls() :: pos_integer()
  def max_walls, do: SceneStore.max_scene_items()

  @doc "Maximum transmitters (access points, TX) in an edited world."
  @spec max_txs() :: pos_integer()
  def max_txs, do: @max_txs

  @doc """
  Sets a wall's reflection-loss override, or clears it with `nil` (Auto).
  Returns `{:ok, world}` or `{:error, :invalid_payload | :invalid_value |
  :unknown_entity}`.
  """
  @spec set_wall_attenuation(World.t(), term(), number() | nil) ::
          {:ok, World.t()} | {:error, :invalid_payload | :invalid_value | :unknown_entity}
  def set_wall_attenuation(%World{} = world, id, db) do
    with {:ok, wall} <- World.fetch_wall(world, id),
         :ok <- validate_attenuation(db) do
      World.set_wall_attenuation(world, wall.id, db)
    end
  end

  @doc """
  Sets a node's z height (x/y and velocity preserved).
  Returns `{:ok, world}` or `{:error, :invalid_payload | :invalid_value |
  :unknown_entity}`.
  """
  @spec set_node_z(World.t(), term(), number()) ::
          {:ok, World.t()} | {:error, :invalid_payload | :invalid_value | :unknown_entity}
  def set_node_z(%World{} = world, id, z) do
    with {:ok, node} <- World.fetch_node(world, id),
         :ok <- validate_z(z) do
      World.set_node_z(world, node.id, z)
    end
  end

  @doc """
  Moves a wall to a new reference height by a pure z translation (x/y and
  shape preserved). Returns `{:ok, world}` or `{:error, :invalid_payload |
  :invalid_value | :unknown_entity}`.
  """
  @spec set_wall_z(World.t(), term(), number()) ::
          {:ok, World.t()} | {:error, :invalid_payload | :invalid_value | :unknown_entity}
  def set_wall_z(%World{} = world, id, z) do
    with {:ok, wall} <- World.fetch_wall(world, id),
         :ok <- validate_z(z) do
      World.set_wall_z(world, wall.id, z)
    end
  end

  @doc """
  Sets a wall's material from a catalogue id (atom or string). Unknown ids are
  rejected, never silently defaulted. Returns `{:ok, world}` or
  `{:error, :invalid_payload | :invalid_value | :unknown_entity}`.
  """
  @spec set_wall_material(World.t(), term(), atom() | String.t()) ::
          {:ok, World.t()} | {:error, :invalid_payload | :invalid_value | :unknown_entity}
  def set_wall_material(%World{} = world, id, material) do
    with {:ok, wall} <- World.fetch_wall(world, id),
         {:ok, catalogue_id} <- validate_material(material) do
      World.set_wall_material(world, wall.id, catalogue_id)
    end
  end

  @doc """
  Adds a transmitter (access point, `:tx`) inside `bounds`, at the
  opposite-quadrant point from the existing TX centroid (reflected across the
  bounds center, then clamped inside the padded bounds), so the new AP
  spreads coverage away from the current APs. A slight stagger keeps repeated
  adds from stacking on the same spot. The id is the smallest unused
  `"txN"` — except existing `:tx1` atom ids count as taken, so a
  fresh scenario world (whose TX is `:tx1`) gets `"tx1"` as a distinct string
  id would collide by string, never by key; the unused-id scan checks the
  string form, so the first add to a default world yields `"tx2"`. Bounded
  by `max_txs/0`. Returns `{:ok, world}` or `{:error, :tx_cap_reached}`.
  """
  @spec add_tx(World.t(), Chronos.Scene.bounds()) ::
          {:ok, World.t()} | {:error, :tx_cap_reached}
  def add_tx(%World{} = world, %{min: {x0, y0}, max: {x1, y1}}) do
    txs = World.nodes_by_type(world, :tx)

    if length(txs) >= @max_txs do
      {:error, :tx_cap_reached}
    else
      id = next_tx_id(world)
      {x, y} = next_tx_position(txs, x0, y0, x1, y1)
      node = %World.Node{id: id, type: :tx, pos: {x, y, 0.0}, vel: {0.0, 0.0, 0.0}}
      {:ok, World.add_node(world, node)}
    end
  end

  # Smallest unused `"txN"` id. World keys are compared as strings:
  # a scenario world keys its TX as the `:tx1` atom, which stringifies to
  # `"tx1"`, so scanning raw keys with `Map.has_key?/2` for the string would
  # wrongly reuse `"tx1"` and grow a duplicate — check the stringified key
  # set instead (the same convention `World.next_wall_id/1` and
  # `World.fetch_node/2` use). The scan is unbounded (`tx1`, `tx2`, ...), so
  # it always finds a free id even when `tx1`..`tx4` are all taken by
  # receivers.
  defp next_tx_id(world) do
    existing = MapSet.new(world.nodes, fn {id, _node} -> to_string(id) end)

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(&"tx#{&1}")
    |> Enum.find(fn id -> not MapSet.member?(existing, id) end)
  end

  defp next_tx_position(txs, x0, y0, x1, y1) do
    cx = (x0 + x1) / 2.0
    cy = (y0 + y1) / 2.0
    mx_pad = min(0.5, (x1 - x0) * 0.1)
    my_pad = min(0.5, (y1 - y0) * 0.1)

    case txs do
      [] ->
        {cx, cy}

      _ ->
        n = length(txs)

        {sum_x, sum_y} =
          Enum.reduce(txs, {0.0, 0.0}, fn %World.Node{pos: {x, y, _z}}, {sx, sy} ->
            {sx + x, sy + y}
          end)

        avg_x = sum_x / n
        avg_y = sum_y / n
        # Stagger successive adds so they do not stack on one reflection point.
        stagger = 0.35 * (n - 1)

        x =
          (2.0 * cx - avg_x + stagger)
          |> max(x0 + mx_pad)
          |> min(x1 - mx_pad)

        y =
          (2.0 * cy - avg_y + stagger)
          |> max(y0 + my_pad)
          |> min(y1 - my_pad)

        # Single centered TX (or any clustered centroid) reflects onto the
        # existing AP itself; if the candidate sits within 0.35 m of an
        # existing TX, relocate to the padded corner farthest (by minimum
        # distance) from every existing TX instead.
        occupied? =
          Enum.any?(txs, fn %World.Node{pos: {tx, ty, _}} ->
            :math.sqrt((x - tx) * (x - tx) + (y - ty) * (y - ty)) < 0.35
          end)

        if occupied? do
          corners = [
            {x0 + mx_pad, y0 + my_pad},
            {x1 - mx_pad, y1 - my_pad},
            {x1 - mx_pad, y0 + my_pad},
            {x0 + mx_pad, y1 - my_pad}
          ]

          Enum.max_by(corners, fn {cx2, cy2} ->
            Enum.min(
              Enum.map(txs, fn %World.Node{pos: {tx, ty, _}} ->
                :math.sqrt((cx2 - tx) * (cx2 - tx) + (cy2 - ty) * (cy2 - ty))
              end)
            )
          end)
        else
          {x, y}
        end
    end
  end

  @doc """
  Removes a transmitter (access point, `:tx`) by id. Receivers cannot be
  removed, and the last remaining TX cannot be removed (a scene must keep at
  least one transmitter). Returns `{:ok, world}` or
  `{:error, :invalid_payload | :invalid_value | :min_tx | :unknown_entity}`.
  """
  @spec remove_tx(World.t(), term()) ::
          {:ok, World.t()}
          | {:error, :invalid_payload | :invalid_value | :min_tx | :unknown_entity}
  def remove_tx(%World{} = world, id) do
    with {:ok, node} <- World.fetch_node(world, id) do
      cond do
        node.type != :tx ->
          {:error, :invalid_value}

        length(World.nodes_by_type(world, :tx)) <= 1 ->
          {:error, :min_tx}

        true ->
          World.remove_node(world, node.id)
      end
    end
  end

  @doc """
  Adds a short default wall (1 m long, 1 m tall, concrete, Auto attenuation)
  near the center of `bounds` (tuple form, `Chronos.Scene.bounds/1`). Bounded
  by `max_walls/0`; nodes are never touched. Returns `{:ok, world}` or
  `{:error, :wall_cap_reached}`.
  """
  @spec add_wall(World.t(), Chronos.Scene.bounds()) ::
          {:ok, World.t()} | {:error, :wall_cap_reached}
  def add_wall(%World{walls: walls} = world, %{min: {min_x, min_y}, max: {max_x, max_y}}) do
    if map_size(walls) >= max_walls() do
      {:error, :wall_cap_reached}
    else
      cx = (min_x + max_x) / 2.0 + @add_stagger * rem(map_size(walls), @add_stagger_period)
      cy = (min_y + max_y) / 2.0
      hl = @default_wall_half_length
      hh = @default_wall_half_height

      wall = %World.Wall{
        id: World.next_wall_id(world),
        vertices: [
          {cx, cy - hl, -hh},
          {cx, cy + hl, -hh},
          {cx, cy + hl, hh},
          {cx, cy - hl, hh}
        ],
        normal: {1.0, 0.0, 0.0},
        material: Material.default().id,
        attenuation_db: nil
      }

      {:ok, World.add_wall(world, wall)}
    end
  end

  @doc """
  Removes a wall by id. Nodes are never touched.
  Returns `{:ok, world}` or `{:error, :invalid_payload | :unknown_entity}`.
  """
  @spec remove_wall(World.t(), term()) ::
          {:ok, World.t()} | {:error, :invalid_payload | :unknown_entity}
  def remove_wall(%World{} = world, id) do
    with {:ok, wall} <- World.fetch_wall(world, id) do
      World.remove_wall(world, wall.id)
    end
  end

  @doc "Removes every wall from the world in one undoable step. Returns `{:error, :empty}` when no walls exist."
  @spec clear_walls(World.t()) :: {:ok, World.t()} | {:error, :empty}
  def clear_walls(%World{walls: walls}) when map_size(walls) == 0, do: {:error, :empty}
  def clear_walls(%World{} = world), do: {:ok, %{world | walls: %{}}}

  # -- validation (pure; mirrors the ChronosWeb.ApiParams form validators) --

  defp validate_attenuation(nil), do: :ok

  defp validate_attenuation(db) do
    {minimum, maximum} = @attenuation_range

    if is_number(db) and Physics.finite?(db) and db >= minimum and db <= maximum do
      :ok
    else
      {:error, :invalid_value}
    end
  end

  defp validate_z(z) do
    {minimum, maximum} = @z_range

    if is_number(z) and Physics.finite?(z) and z >= minimum and z <= maximum do
      :ok
    else
      {:error, :invalid_value}
    end
  end

  defp validate_material(id) do
    case Material.fetch(id) do
      nil -> {:error, :invalid_value}
      material -> {:ok, material.id}
    end
  end
end
