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
    * Floorplan templates — `apply_template/3` replaces all walls with a
      deterministic Room/Corridor/Office layout fitted inside the current
      scene bounds (15%+ inset), in one undoable step.
  """

  alias Chronos.Channel.Physics
  alias Chronos.Material
  alias Chronos.SceneEdit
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
  @max_rxs 16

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

  @doc "Adds one stationary radio at an exact authored position."
  def add_node(%World{} = world, type, {x, y, z}) when type in [:tx, :rx] do
    limit = if type == :tx, do: @max_txs, else: @max_rxs

    cond do
      length(World.nodes_by_type(world, type)) >= limit ->
        {:error, :radio_cap_reached}

      Enum.all?([x, y, z], &SceneEdit.in_range?/1) ->
        node = %World.Node{
          id: next_radio_id(world, type),
          type: type,
          pos: {x * 1.0, y * 1.0, z * 1.0},
          vel: {0.0, 0.0, 0.0}
        }

        {:ok, World.add_node(world, node)}

      true ->
        {:error, :invalid_value}
    end
  end

  @doc "Removes an authored radio; a work in progress may have no live link."
  def remove_node(%World{} = world, id) do
    with {:ok, node} <- World.fetch_node(world, id), do: World.remove_node(world, node.id)
  end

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
      id = next_radio_id(world, :tx)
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
  defp next_radio_id(world, type) do
    existing = MapSet.new(world.nodes, fn {id, _node} -> to_string(id) end)

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(&"#{type}#{&1}")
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

  # -- floorplan templates (v2.0.0) ------------------------------------------
  # Deterministic 1-click layouts replacing every wall. Geometry is fitted
  # inside the supplied bounds with a 15% inset margin, so templates never
  # push the viewport out and always sit strictly inside the scene bounds.
  # Walls are vertical quads spanning z -1..1 (the same shape drawn walls
  # use), with template-scoped `template_<name>_N` ids — distinct per
  # template so Three.js `syncWalls()` never reuses a stale bounding sphere
  # when switching templates — and Auto (nil) attenuation.

  @template_inset_frac 0.15

  @doc """
  Replaces every wall with the named floorplan template fitted inside
  `bounds` (`%{min: {x0, y0}, max: {x1, y1}}`, 15% inset margin).

    * `"room"` — 4-wall drywall enclosure around the inner 60% of the
      floorplan, with a ~25% doorway gap in the right wall (segmented as
      top, bottom, left, partial-right).
    * `"corridor"` — 2 parallel horizontal concrete hallway walls spanning
      70% of the width at mid-height ±20%, plus 1 vertical glass
      cross-partition at mid-width.
    * `"office"` — central concrete core wall plus 2 perpendicular glass
      conference partitions (3 walls).

  Nodes and time are preserved; existing walls are replaced. Returns
  `{:ok, updated_world, label}` or `{:error, :unknown_template}`.
  """
  @spec apply_template(World.t(), Chronos.Scene.bounds(), String.t()) ::
          {:ok, World.t(), String.t()} | {:error, :unknown_template}
  def apply_template(%World{} = world, bounds, template) do
    case template_segments(bounds, template) do
      {:ok, segments, label} ->
        updated =
          segments
          |> Enum.with_index(1)
          |> Enum.reduce(%{world | walls: %{}}, fn {{p1, p2, material}, n}, acc ->
            World.add_wall(acc, template_wall(p1, p2, material, "template_#{template}_#{n}"))
          end)

        {:ok, updated, label}

      :error ->
        {:error, :unknown_template}
    end
  end

  defp template_segments(_bounds, template)
       when template not in ["room", "corridor", "office"],
       do: :error

  defp template_segments(%{min: {x0, y0}, max: {x1, y1}}, "room") do
    {ix0, iy0, ix1, iy1} = inset_box(x0, y0, x1, y1, @template_inset_frac)
    {rx0, ry0, rx1, ry1} = centered_box(x0, y0, x1, y1, 0.6)
    # Right wall keeps the lower 75% of its span; the upper quarter is the
    # doorway gap. Segments: top, bottom, left, partial-right.
    gap_y = ry0 + 0.75 * (ry1 - ry0)

    segments = [
      {{rx0, ry1}, {rx1, ry1}, :drywall},
      {{rx1, ry0}, {rx0, ry0}, :drywall},
      {{rx0, ry0}, {rx0, ry1}, :drywall},
      {{rx1, ry0}, {rx1, gap_y}, :drywall}
    ]

    {:ok, shrink_segments(segments, ix0, iy0, ix1, iy1), "Room"}
  end

  defp template_segments(%{min: {x0, y0}, max: {x1, y1}}, "corridor") do
    {ix0, iy0, ix1, iy1} = inset_box(x0, y0, x1, y1, @template_inset_frac)
    width = x1 - x0
    height = y1 - y0
    cx0 = x0 + 0.15 * width
    cx1 = x0 + 0.85 * width
    cy = (y0 + y1) / 2.0
    y_lo = cy - 0.20 * height
    y_hi = cy + 0.20 * height
    mx = (x0 + x1) / 2.0

    segments = [
      {{cx0, y_lo}, {cx1, y_lo}, :concrete},
      {{cx1, y_hi}, {cx0, y_hi}, :concrete},
      {{mx, iy0}, {mx, iy1}, :glass}
    ]

    {:ok, shrink_segments(segments, ix0, iy0, ix1, iy1), "Corridor"}
  end

  defp template_segments(%{min: {x0, y0}, max: {x1, y1}}, "office") do
    {ix0, iy0, ix1, iy1} = inset_box(x0, y0, x1, y1, @template_inset_frac)
    width = x1 - x0
    height = y1 - y0
    mx = (x0 + x1) / 2.0
    my = (y0 + y1) / 2.0
    core_half = 0.35 * width
    part_half = 0.25 * height

    segments = [
      {{mx - core_half, my}, {mx + core_half, my}, :concrete},
      {{mx, my - part_half}, {mx, my + part_half}, :glass},
      {{mx - core_half, my}, {mx - core_half, my + 0.8 * part_half}, :glass}
    ]

    {:ok, shrink_segments(segments, ix0, iy0, ix1, iy1), "Office"}
  end

  # Inset box at fraction `frac` of the width/height from each edge.
  defp inset_box(x0, y0, x1, y1, frac) do
    width = x1 - x0
    height = y1 - y0
    {x0 + frac * width, y0 + frac * height, x1 - frac * width, y1 - frac * height}
  end

  # Centered box spanning `frac` of the width/height around the center.
  defp centered_box(x0, y0, x1, y1, frac) do
    width = x1 - x0
    height = y1 - y0
    mx = (x0 + x1) / 2.0
    my = (y0 + y1) / 2.0

    {mx - frac * width / 2.0, my - frac * height / 2.0, mx + frac * width / 2.0,
     my + frac * height / 2.0}
  end

  # Move every endpoint towards the box center until it sits inside the
  # inset box (floorplan segments are already inside by construction, so
  # this only ever clamps a point that rounding pushed to the edge).
  defp shrink_segments(segments, ix0, iy0, ix1, iy1) do
    Enum.map(segments, fn {{ax, ay}, {bx, by}, material} ->
      {{clamp_coord(ax, ix0, ix1), clamp_coord(ay, iy0, iy1)},
       {clamp_coord(bx, ix0, ix1), clamp_coord(by, iy0, iy1)}, material}
    end)
  end

  defp clamp_coord(value, low, high), do: value |> max(low) |> min(high)

  # One vertical wall quad from XY endpoints p1 -> p2, z -1..1, with the
  # normalized horizontal normal (same shape as SceneEdit.drawn walls).
  defp template_wall({x1, y1}, {x2, y2}, material, id) do
    dx = x2 - x1
    dy = y2 - y1
    len = :math.sqrt(dx * dx + dy * dy)

    normal =
      if len > 0.0 and Physics.finite?(len),
        do: {-dy / len, dx / len, 0.0},
        else: {1.0, 0.0, 0.0}

    %World.Wall{
      id: id,
      vertices: [{x1, y1, -1.0}, {x2, y2, -1.0}, {x2, y2, 1.0}, {x1, y1, 1.0}],
      normal: normal,
      material: material,
      attenuation_db: nil
    }
  end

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
