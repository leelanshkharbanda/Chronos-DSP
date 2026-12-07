defmodule Chronos.Geometry do
  @type vec3 :: {float(), float(), float()}

  @spec add(vec3(), vec3()) :: vec3()
  def add({ax, ay, az}, {bx, by, bz}), do: {ax + bx, ay + by, az + bz}

  @spec sub(vec3(), vec3()) :: vec3()
  def sub({ax, ay, az}, {bx, by, bz}), do: {ax - bx, ay - by, az - bz}

  @spec scale(vec3(), float()) :: vec3()
  def scale({x, y, z}, s), do: {x * s, y * s, z * s}

  @spec dot(vec3(), vec3()) :: float()
  def dot({ax, ay, az}, {bx, by, bz}), do: ax * bx + ay * by + az * bz

  @spec cross(vec3(), vec3()) :: vec3()
  def cross({ax, ay, az}, {bx, by, bz}),
    do: {ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx}

  @spec norm(vec3()) :: float()
  def norm(v), do: :math.sqrt(dot(v, v))

  @spec distance(vec3(), vec3()) :: float()
  def distance(a, b), do: norm(sub(a, b))

  @spec normalize(vec3()) :: {:ok, vec3()} | {:error, :zero_vector}
  def normalize(v) do
    n = norm(v)

    if n == 0.0 do
      {:error, :zero_vector}
    else
      {:ok, scale(v, 1.0 / n)}
    end
  end

  @spec ray_plane_intersect(vec3(), vec3(), vec3(), vec3()) ::
          {:ok, vec3(), float()} | :parallel | :behind | {:error, :zero_normal}
  def ray_plane_intersect(ray_origin, ray_dir, plane_point, plane_normal) do
    with {:ok, n_hat} <- normalize(plane_normal) do
      denom = dot(ray_dir, n_hat)

      if abs(denom) < 1.0e-9 do
        :parallel
      else
        t = dot(sub(plane_point, ray_origin), n_hat) / denom

        if t < 0.0 do
          :behind
        else
          {:ok, add(ray_origin, scale(ray_dir, t)), t}
        end
      end
    end
  end

  @spec segment_plane_intersect(vec3(), vec3(), vec3(), vec3()) ::
          {:ok, vec3(), float()} | :parallel | :outside | {:error, :zero_normal}
  def segment_plane_intersect(a, b, plane_point, plane_normal) do
    dir = sub(b, a)

    case ray_plane_intersect(a, dir, plane_point, plane_normal) do
      {:ok, point, t} when t >= 0.0 and t <= 1.0 -> {:ok, point, t}
      {:ok, _point, _t} -> :outside
      # A segment is undirected: an intersection beyond either endpoint is
      # outside the segment, so the classification is symmetric in a/b.
      :behind -> :outside
      other -> other
    end
  end

  @spec reflect_point_across_plane(vec3(), vec3(), vec3()) ::
          {:ok, vec3()} | {:error, :zero_normal}
  def reflect_point_across_plane(point, plane_point, plane_normal) do
    with {:ok, n_hat} <- normalize(plane_normal) do
      v = sub(point, plane_point)
      dist = dot(v, n_hat)
      reflected = sub(point, scale(n_hat, 2.0 * dist))
      {:ok, reflected}
    end
  end

  @doc """
  Returns true when the point lies inside the polygon, boundary included.

  The point must lie on the polygon's plane (within tolerance), and the
  polygon needs at least three vertices. A point exactly on an edge counts as
  inside: a reflection or transmission that lands on a wall edge is a valid
  hit, not a miss. Use `point_strictly_inside_polygon?/3` when grazing contact
  must not count (occlusion checks).
  """
  @spec point_in_polygon(vec3(), list(vec3()), vec3()) :: boolean()
  def point_in_polygon(_point, vertices, _plane_normal) when length(vertices) < 3, do: false

  def point_in_polygon(point, vertices, plane_normal) do
    [plane_point | _] = vertices

    with {:ok, unit_normal} <- normalize(plane_normal),
         true <- on_plane?(point, plane_point, unit_normal) do
      {proj_point, proj_vertices} = project_to_2d(point, vertices, plane_normal)

      # A point on the boundary counts as inside: a reflection or transmission
      # that lands exactly on a wall edge is a valid hit, not a miss.
      point_on_polygon_2d?(proj_point, proj_vertices) or
        point_in_polygon_2d(proj_point, proj_vertices)
    else
      _ -> false
    end
  end

  @doc """
  Returns true when the point is strictly inside the polygon.

  A point on the boundary is not strictly inside: a path that only grazes a
  wall edge passes the wall instead of being absorbed by it.
  """
  @spec point_strictly_inside_polygon?(vec3(), list(vec3()), vec3()) :: boolean()
  def point_strictly_inside_polygon?(_point, vertices, _plane_normal) when length(vertices) < 3,
    do: false

  def point_strictly_inside_polygon?(point, vertices, plane_normal) do
    [plane_point | _] = vertices

    with {:ok, unit_normal} <- normalize(plane_normal),
         true <- on_plane?(point, plane_point, unit_normal) do
      {proj_point, proj_vertices} = project_to_2d(point, vertices, plane_normal)

      not point_on_polygon_2d?(proj_point, proj_vertices) and
        point_in_polygon_2d(proj_point, proj_vertices)
    else
      _ -> false
    end
  end

  @doc """
  Returns the edges of a polygon as `{from, to}` vertex pairs.

  The last edge closes the polygon back to its first vertex.
  """
  @spec polygon_edges(list(vec3())) :: [{vec3(), vec3()}]
  def polygon_edges([]), do: []

  def polygon_edges(vertices) do
    count = length(vertices)

    vertices
    |> Enum.with_index()
    |> Enum.map(fn {vertex, index} ->
      {vertex, Enum.at(vertices, rem(index + 1, count))}
    end)
  end

  @doc """
  Returns the point on the segment `{a, b}` closest to `point`.

  Degenerate (zero-length) segments collapse to their single endpoint.
  """
  @spec closest_point_on_segment(vec3(), {vec3(), vec3()}) :: vec3()
  def closest_point_on_segment(point, {a, b}) do
    ab = sub(b, a)
    length_squared = dot(ab, ab)

    if length_squared == 0.0 do
      a
    else
      t = dot(sub(point, a), ab) / length_squared
      add(a, scale(ab, clamp(t, 0.0, 1.0)))
    end
  end

  @spec segment_intersects_polygon?(vec3(), vec3(), list(vec3()), vec3()) :: boolean()
  def segment_intersects_polygon?(_a, _b, vertices, _plane_normal) when length(vertices) < 3,
    do: false

  def segment_intersects_polygon?(a, b, vertices, plane_normal) do
    [plane_point | _] = vertices

    case segment_plane_intersect(a, b, plane_point, plane_normal) do
      {:ok, point, _t} -> point_in_polygon(point, vertices, plane_normal)
      _ -> false
    end
  end

  @doc "Clamps `value` into `min..max` (`min` when the bounds are inverted)."
  @spec clamp(number(), number(), number()) :: number()
  def clamp(value, min, max), do: value |> max(min) |> min(max)

  # Points are considered on the plane when they are within this distance of
  # it. Coordinates are metres, so this is far below any physical resolution.
  @plane_epsilon 1.0e-9

  defp on_plane?(point, plane_point, unit_normal) do
    abs(dot(sub(point, plane_point), unit_normal)) <= @plane_epsilon
  end

  defp point_on_polygon_2d?(point, vertices) do
    vertices
    |> polygon_edges_2d()
    |> Enum.any?(fn {from, to} -> point_on_segment_2d?(point, from, to) end)
  end

  defp polygon_edges_2d([first | rest]) do
    # Include the closing edge (vn -> v0) as well as the first edge
    # (v0 -> v1). Zipping `rest` with itself drops the first edge, which
    # makes boundary classification depend on which vertex a wall starts at.
    Enum.zip([first | rest], rest ++ [first])
  end

  defp point_on_segment_2d?({px, py}, {x1, y1}, {x2, y2}) do
    cross = (x2 - x1) * (py - y1) - (y2 - y1) * (px - x1)

    if abs(cross) > 1.0e-9 do
      false
    else
      px >= min(x1, x2) - 1.0e-9 and px <= max(x1, x2) + 1.0e-9 and
        py >= min(y1, y2) - 1.0e-9 and py <= max(y1, y2) + 1.0e-9
    end
  end

  defp project_to_2d(point, vertices, {nx, ny, nz}) do
    {ax, ay, az} = {abs(nx), abs(ny), abs(nz)}

    drop =
      cond do
        ax >= ay and ax >= az -> :x
        ay >= ax and ay >= az -> :y
        true -> :z
      end

    {project(point, drop), Enum.map(vertices, &project(&1, drop))}
  end

  defp project({_x, y, z}, :x), do: {y, z}
  defp project({x, _y, z}, :y), do: {x, z}
  defp project({x, y, _z}, :z), do: {x, y}

  defp point_in_polygon_2d(_point, vertices) when length(vertices) < 3, do: false

  defp point_in_polygon_2d({px, py}, vertices) do
    [first | rest] = vertices
    pairs = Enum.zip(vertices, rest ++ [first])

    crossings =
      Enum.count(pairs, fn {{x1, y1}, {x2, y2}} ->
        cond do
          y1 == y2 ->
            false

          py < min(y1, y2) or py >= max(y1, y2) ->
            false

          true ->
            x_intersect = x1 + (py - y1) * (x2 - x1) / (y2 - y1)
            x_intersect > px
        end
      end)

    rem(crossings, 2) == 1
  end
end
