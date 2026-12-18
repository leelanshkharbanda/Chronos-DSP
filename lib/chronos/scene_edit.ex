defmodule Chronos.SceneEdit do
  @moduledoc """
  Server-side validation and application of canvas drag commits (issue #34).

  The `SimCanvas` hook previews drags locally and pushes ONE `commit_geometry`
  event on pointer release. This module re-validates that payload — the client
  is never trusted: positions are clamped to the viewport bounds plus a small
  margin, whole-wall drags must be pure translations, and endpoint drags keep
  every wall edge above a minimum length so a wall cannot collapse.

  Payload shapes (string keys, XY only — z is preserved from the current world
  and is edited via the panel in slice #35):

    * `%{"kind" => "node", "id" => id, "pos" => [x, y]}`
    * `%{"kind" => "wall", "id" => id, "vertices" => [[x, y], ...]}` — every
      vertex, moved by a single shared translation
    * `%{"kind" => "wall_vertex", "id" => id, "index" => i, "pos" => [x, y]}`

  When the LiveView's snap-to-grid toggle is on, the payload may carry
  `"grid_step"` (the grid spacing the canvas draws). Node/endpoint positions
  and whole-wall translation deltas are rounded to that step before clamping.

  Dragged nodes also get zero velocity so they stay where they were dropped;
  `Chronos.SimServer` pins exactly that node (the one an edit dropped with zero
  velocity) to velocity stepping, while every other node keeps its scenario
  kinematics.
  """

  alias Chronos.Channel.Physics
  alias Chronos.Material
  alias Chronos.PanelEdit
  alias Chronos.WaypointMotion
  alias Chronos.World
  import Chronos.Geometry, only: [clamp: 3]

  @bounds_margin 0.25
  @min_wall_edge 0.1
  @min_drawn_wall_length 0.25
  @translation_tolerance 1.0e-6
  @max_grid_step 1_000.0
  @max_coordinate 1.0e6
  @coordinate_limit 5.0
  @min_wall_height 0.1

  @doc "Limit for authored coordinates in metres, independent of camera zoom."
  def coordinate_limit, do: @coordinate_limit

  @doc "Fixed XY workspace used for a new blank project."
  def authoring_bounds do
    %{min: {-@coordinate_limit, -@coordinate_limit}, max: {@coordinate_limit, @coordinate_limit}}
  end

  @doc "Whether a world coordinate is finite and in the authoring range."
  def in_range?(value) when is_number(value) and abs(value) <= @coordinate_limit,
    do: Physics.finite?(value)

  def in_range?(_value), do: false

  @doc "Moves a node to an exact XYZ location and stops its motion."
  def set_node_position(%World{} = world, id, {x, y, z}) do
    with {:ok, node} <- World.fetch_node(world, id),
         true <- Enum.all?([x, y, z], &in_range?/1) do
      position = {x * 1.0, y * 1.0, z * 1.0}

      if position == node.pos and node.vel == {0.0, 0.0, 0.0} and is_nil(node.waypoints) do
        {:ok, world}
      else
        {:ok,
         World.add_node(world, %{node | pos: position, vel: {0.0, 0.0, 0.0}, waypoints: nil})}
      end
    else
      false -> {:error, :invalid_value}
      error -> error
    end
  end

  @doc "Replaces future motion from the selected tick without changing the anchor position."
  def set_waypoints(%World{} = world, id, tick, offsets)
      when is_integer(tick) and is_list(offsets) do
    with {:ok, node} <- World.fetch_node(world, id),
         true <-
           Enum.all?(offsets, fn
             {offset, _} -> is_integer(offset)
             _ -> false
           end),
         route = [
           {tick, node.pos} | Enum.map(offsets, fn {offset, pos} -> {tick + offset, pos} end)
         ],
         :ok <- WaypointMotion.validate(route) do
      {:ok, World.add_node(world, %{node | vel: {0.0, 0.0, 0.0}, waypoints: route})}
    else
      false -> {:error, :waypoints}
      error -> error
    end
  end

  @doc "Removes a waypoint route and keeps the radio stationary at this tick."
  def clear_waypoints(%World{} = world, id) do
    with {:ok, node} <- World.fetch_node(world, id) do
      updated =
        if node.waypoints,
          do: World.add_node(world, %{node | vel: {0.0, 0.0, 0.0}, waypoints: nil}),
          else: world

      {:ok, updated}
    end
  end

  @doc "Reads the two floor endpoints and vertical span of a rectangular wall."
  def wall_dimensions(%World.Wall{vertices: vertices}), do: wall_dimensions(vertices)

  def wall_dimensions(vertices) do
    case Enum.uniq(Enum.map(vertices, fn {x, y, _z} -> {x, y} end)) do
      [{ax, ay}, {bx, by}] when length(vertices) == 4 ->
        {bottom, top} = vertices |> Enum.map(&elem(&1, 2)) |> Enum.min_max()
        corners = [{ax, ay, bottom}, {bx, by, bottom}, {bx, by, top}, {ax, ay, top}]

        if top > bottom and Enum.sort(corners) == Enum.sort(vertices),
          do: {:ok, %{a: {ax, ay}, b: {bx, by}, bottom: bottom, top: top}},
          else: {:error, :not_rectangular}

      _ ->
        {:error, :not_rectangular}
    end
  end

  @doc "Sets exact wall dimensions, preserving its ID and reflection override."
  def set_wall_at(%World{} = world, id, p1, p2, opts) do
    with {:ok, wall} <- World.fetch_wall(world, id),
         {:ok, _current} <- wall_dimensions(wall),
         {:ok, replacement} <- rectangular_wall(wall, p1, p2, opts) do
      {:ok, put_wall(world, replacement)}
    end
  end

  @doc "World-unit margin added around the viewport bounds when clamping drags."
  @spec bounds_margin() :: float()
  def bounds_margin, do: @bounds_margin

  @doc "Minimum XY edge length (world units) kept between adjacent wall vertices."
  @spec min_wall_edge() :: float()
  def min_wall_edge, do: @min_wall_edge

  @doc """
  Applies a validated drag commit to `world`.

  `bounds` are the session's current XY viewport bounds (tuple form, as
  returned by `Chronos.Scene.bounds/2`). Options:

    * `:snap` - round to the grid when true (default `false`)
    * `:grid_step` - grid spacing supplied by the client; ignored unless
      finite and in `0 < step <= 1000`
    * `:rectangular_endpoint` - move both coincident wall vertices together
      only when an authored project opted in; legacy scene drags move one

  Returns `{:ok, world}` or `{:error, :invalid_payload | :unknown_entity}`.
  """
  @spec apply(World.t(), Chronos.Scene.bounds(), map(), keyword()) ::
          {:ok, World.t()} | {:error, :invalid_payload | :unknown_entity}
  def apply(world, bounds, payload, opts \\ [])

  def apply(%World{} = world, bounds, %{"kind" => "node", "id" => id, "pos" => pos}, opts) do
    with {:ok, x, y} <- parse_xy(pos),
         {:ok, node} <- World.fetch_node(world, id) do
      {x, y} = maybe_snap({x, y}, opts)
      {x, y} = clamp_point({x, y}, bounds)
      {_, _, z} = node.pos
      set_node_position(world, id, {x, y, z})
    end
  end

  def apply(%World{} = world, _bounds, %{"kind" => "node_height", "id" => id, "z" => z}, _opts) do
    with {:ok, node} <- World.fetch_node(world, id) do
      {x, y, _} = node.pos
      set_node_position(world, id, {x, y, z})
    end
  end

  def apply(
        %World{} = world,
        bounds,
        %{"kind" => "wall", "id" => id, "vertices" => vertices},
        opts
      ) do
    with {:ok, wall} <- World.fetch_wall(world, id),
         {:ok, points} <- parse_vertices(vertices, length(wall.vertices)),
         {:ok, dx, dy} <- translation_delta(wall.vertices, points) do
      {dx, dy} = maybe_snap({dx, dy}, opts)
      {dx, dy} = clamp_translation(wall.vertices, {dx, dy}, bounds)
      vertices = Enum.map(wall.vertices, fn {x, y, z} -> {x + dx, y + dy, z} end)
      {:ok, put_wall(world, %{wall | vertices: vertices})}
    end
  end

  def apply(
        %World{} = world,
        bounds,
        %{"kind" => "wall_vertex", "id" => id, "index" => index, "pos" => pos},
        opts
      ) do
    with {:ok, wall} <- World.fetch_wall(world, id),
         :ok <- validate_index(index, length(wall.vertices)),
         {:ok, x, y} <- parse_xy(pos) do
      requested = maybe_snap({x, y}, opts)
      clamped = clamp_point(requested, bounds)

      dimensions =
        if Keyword.get(opts, :rectangular_endpoint, false),
          do: wall_dimensions(wall),
          else: {:error, :not_rectangular}

      case dimensions do
        {:ok, %{a: a, b: b, bottom: bottom, top: top}} ->
          {vx, vy, _} = Enum.at(wall.vertices, index)
          {p1, p2} = if {vx, vy} == a, do: {clamped, b}, else: {a, clamped}
          set_wall_at(world, id, p1, p2, bottom: bottom, top: top, material: wall.material)

        {:error, :not_rectangular} ->
          case place_vertex(clamped, requested, wall.vertices, index, bounds) do
            {:ok, {px, py}} ->
              vertices =
                List.replace_at(
                  wall.vertices,
                  index,
                  {px, py, elem(Enum.at(wall.vertices, index), 2)}
                )

              {:ok, put_wall(world, %{wall | vertices: vertices})}

            :error ->
              {:error, :invalid_payload}
          end
      end
    end
  end

  def apply(_world, _bounds, _payload, _opts), do: {:error, :invalid_payload}

  @doc "Minimum length (world units) of an interactively drawn wall."
  @spec min_drawn_wall_length() :: float()
  def min_drawn_wall_length, do: @min_drawn_wall_length

  @doc """
  Adds a vertical wall drawn interactively between XY points `p1` and `p2`
  (2-tuples or 2-element lists). All four coordinates must be finite, the
  wall must be at least `min_drawn_wall_length/0` long, and the world must be
  below the wall cap (same cap as `Chronos.PanelEdit.add_wall/2`). The new
  wall spans z -1..1 with a normalized horizontal normal; material defaults
  to `:concrete` unless a validated `:material` option is passed.

  Returns `{:ok, updated_world, wall_id}` or `{:error, :invalid_payload |
  :too_short | :wall_cap_reached | :invalid_value}`.
  """
  @spec add_wall_at(
          World.t(),
          {number(), number()} | [number()] | term(),
          {number(), number()} | [number()] | term(),
          keyword()
        ) ::
          {:ok, World.t(), String.t()}
          | {:error, :invalid_payload | :too_short | :wall_cap_reached | :invalid_value}
  def add_wall_at(world, p1, p2, opts \\ []) do
    with :ok <- validate_wall_cap(world),
         {:ok, wall} <-
           rectangular_wall(
             %World.Wall{id: World.next_wall_id(world), vertices: [], normal: {0.0, 0.0, 0.0}},
             p1,
             p2,
             opts
           ) do
      {:ok, World.add_wall(world, wall), wall.id}
    end
  end

  defp rectangular_wall(wall, p1, p2, opts) do
    bottom = Keyword.get(opts, :bottom, -1.0)
    top = Keyword.get(opts, :top, 1.0)

    with {:ok, x1, y1} <- parse_point(p1),
         {:ok, x2, y2} <- parse_point(p2),
         {x1, y1, x2, y2} <- maybe_clamp_points({x1, y1, x2, y2}, Keyword.get(opts, :bounds)),
         true <- Enum.all?([x1, y1, x2, y2, bottom, top], &in_range?/1),
         :ok <- if(top - bottom >= @min_wall_height, do: :ok, else: {:error, :wall_height}),
         {:ok, dx, dy, len} <- drawn_length(x1, y1, x2, y2),
         {:ok, material} <- validate_drawn_material(opts) do
      {:ok,
       %{
         wall
         | vertices: [{x1, y1, bottom}, {x2, y2, bottom}, {x2, y2, top}, {x1, y1, top}],
           normal: {-dy / len, dx / len, 0.0},
           material: material
       }}
    else
      false -> {:error, :invalid_value}
      error -> error
    end
  end

  defp parse_point({x, y}) do
    if valid_coordinate?(x) and valid_coordinate?(y) do
      {:ok, x * 1.0, y * 1.0}
    else
      {:error, :invalid_payload}
    end
  end

  defp parse_point([x, y]) do
    if valid_coordinate?(x) and valid_coordinate?(y) do
      {:ok, x * 1.0, y * 1.0}
    else
      {:error, :invalid_payload}
    end
  end

  defp parse_point(_point), do: {:error, :invalid_payload}

  defp valid_coordinate?(value)
       when is_number(value) and abs(value) <= @max_coordinate do
    Physics.finite?(value)
  end

  defp valid_coordinate?(_value), do: false

  defp validate_wall_cap(world) do
    if map_size(world.walls) >= PanelEdit.max_walls() do
      {:error, :wall_cap_reached}
    else
      :ok
    end
  end

  defp drawn_length(x1, y1, x2, y2) do
    dx = x2 - x1
    dy = y2 - y1
    len = :math.sqrt(dx * dx + dy * dy)

    if Physics.finite?(len) and len >= @min_drawn_wall_length do
      {:ok, dx, dy, len}
    else
      {:error, :too_short}
    end
  end

  defp maybe_clamp_points({x1, y1, x2, y2}, nil), do: {x1, y1, x2, y2}

  defp maybe_clamp_points({x1, y1, x2, y2}, bounds) do
    {cx1, cy1} = clamp_point({x1, y1}, bounds)
    {cx2, cy2} = clamp_point({x2, y2}, bounds)
    {cx1, cy1, cx2, cy2}
  end

  defp validate_drawn_material(opts) do
    case Keyword.get(opts, :material) do
      nil -> {:ok, Material.default().id}
      material -> validate_material_atom(material)
    end
  end

  defp validate_material_atom(material) do
    case Material.fetch(material) do
      nil -> {:error, :invalid_value}
      fetched -> {:ok, fetched.id}
    end
  end

  defp put_wall(world, wall), do: %{world | walls: Map.put(world.walls, wall.id, wall)}

  defp parse_xy(pos), do: parse_point(pos)

  defp parse_vertices(vertices, expected)
       when is_list(vertices) and length(vertices) == expected do
    vertices
    |> Enum.reduce_while([], fn pos, acc ->
      case parse_xy(pos) do
        {:ok, x, y} -> {:cont, [{x, y} | acc]}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:error, reason} -> {:error, reason}
      points -> {:ok, Enum.reverse(points)}
    end
  end

  defp parse_vertices(_vertices, _expected), do: {:error, :invalid_payload}

  defp validate_index(index, count) when is_integer(index) and index >= 0 and index < count,
    do: :ok

  defp validate_index(_index, _count), do: {:error, :invalid_payload}

  # A whole-wall commit must move every vertex by the same XY delta; anything
  # else is a malformed (or tampered) payload. A zero-vertex wall has no delta
  # to compute and must be rejected, not crash the LiveView event.
  defp translation_delta([], []), do: {:error, :invalid_payload}

  defp translation_delta([old | _] = old_vertices, [new | _] = new_vertices) do
    {ox, oy, _} = old
    {nx, ny} = new
    dx = nx - ox
    dy = ny - oy

    consistent? =
      Enum.zip(old_vertices, new_vertices)
      |> Enum.all?(fn {{ax, ay, _}, {bx, by}} ->
        abs(bx - ax - dx) <= @translation_tolerance and
          abs(by - ay - dy) <= @translation_tolerance
      end)

    if consistent?, do: {:ok, dx, dy}, else: {:error, :invalid_payload}
  end

  defp translation_delta(_old_vertices, _new_vertices), do: {:error, :invalid_payload}

  defp maybe_snap({x, y}, opts) do
    if Keyword.get(opts, :snap, false) do
      case grid_step(opts) do
        {:ok, step} -> {round(x / step) * step, round(y / step) * step}
        :error -> {x, y}
      end
    else
      {x, y}
    end
  end

  defp grid_step(opts) do
    case Keyword.get(opts, :grid_step) do
      step when is_number(step) and step > 0 and step <= @max_grid_step -> {:ok, step * 1.0}
      _ -> :error
    end
  end

  defp clamp_point({x, y}, %{min: {min_x, min_y}, max: {max_x, max_y}}) do
    {
      clamp(x, edited_lower(min_x), edited_upper(max_x)),
      clamp(y, edited_lower(min_y), edited_upper(max_y))
    }
  end

  defp edited_lower(value),
    do: clamp(value - @bounds_margin, -@coordinate_limit, @coordinate_limit)

  defp edited_upper(value),
    do: clamp(value + @bounds_margin, -@coordinate_limit, @coordinate_limit)

  # Clamp a shared translation so EVERY vertex stays inside bounds + margin.
  defp clamp_translation(vertices, {dx, dy}, %{min: {min_x, min_y}, max: {max_x, max_y}}) do
    {
      clamp_axis(dx, vertices, 0, edited_lower(min_x), edited_upper(max_x)),
      clamp_axis(dy, vertices, 1, edited_lower(min_y), edited_upper(max_y))
    }
  end

  defp clamp_axis(delta, vertices, axis, lower, upper) do
    lo = Enum.max(Enum.map(vertices, fn vertex -> lower - elem(vertex, axis) end))
    hi = Enum.min(Enum.map(vertices, fn vertex -> upper - elem(vertex, axis) end))
    # A wall wider than the viewport cannot translate inside it; hold it still.
    if lo > hi, do: 0.0, else: clamp(delta, lo, hi)
  end

  # A dragged vertex must stay inside bounds + margin AND at least
  # @min_wall_edge from each cyclic neighbour. A single pass of radial pushes
  # cannot enforce both: pushing away from one neighbour can shorten the other
  # edge, and pushing after clamping can leave the viewport. Try the clamped
  # point first, then a bounded fan of points on the minimum-radius circle
  # around each neighbour (clamped again), and reject the commit when no
  # candidate satisfies both constraints. Rejection means no sampled clamped
  # candidate satisfies both constraints — not proof that no valid placement
  # exists; the LiveView caller logs a warning and no-ops.
  defp place_vertex(clamped, requested, vertices, index, bounds) do
    neighbours = neighbour_vertices(vertices, index)

    if valid_placement?(clamped, neighbours) do
      {:ok, clamped}
    else
      {px, py} = clamped

      candidates =
        neighbours
        |> Enum.flat_map(fn {ax, ay, _} ->
          base = :math.atan2(py - ay, px - ax)

          for step <- 0..15 do
            angle = base + step * :math.pi() / 8.0

            clamp_point(
              {ax + :math.cos(angle) * @min_wall_edge, ay + :math.sin(angle) * @min_wall_edge},
              bounds
            )
          end
        end)
        |> Enum.uniq()
        |> Enum.sort_by(fn candidate -> squared_distance(candidate, requested) end)

      case Enum.find(candidates, &valid_placement?(&1, neighbours)) do
        nil -> :error
        placed -> {:ok, placed}
      end
    end
  end

  defp neighbour_vertices(vertices, index) do
    count = length(vertices)

    if count < 2 do
      []
    else
      [rem(index - 1 + count, count), rem(index + 1, count)]
      |> Enum.map(&Enum.at(vertices, &1))
    end
  end

  defp valid_placement?(point, neighbours) do
    min_dist_sq = @min_wall_edge * @min_wall_edge - 1.0e-12

    Enum.all?(neighbours, fn {ax, ay, _} ->
      squared_distance(point, {ax, ay}) >= min_dist_sq
    end)
  end

  defp squared_distance({x1, y1}, {x2, y2}), do: (x1 - x2) ** 2 + (y1 - y2) ** 2
end
