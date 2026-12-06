defmodule Chronos.Channel.Diffraction do
  @moduledoc """
  Deterministic knife-edge diffraction paths around blocking wall polygons.

  This is the ITU-R P.526 single knife-edge model. For each wall that
  intersects the direct transmitter-to-receiver segment, the model evaluates
  every polygon edge, keeps the least-loss edge, and emits one diffracted path
  per blocking wall.

  ## Signed obstruction height

  The obstruction height `h` is the height of the selected edge point `E`
  above the straight TX-RX line, and is **negative when `E` lies below that
  line** (P.526 Eq. 26 defines `h` this way). With `P` the closest point on the
  infinite line, `ê = (E - P) / ||E - P||`, and `ŵ` the unit direction from `E`
  into the wall interior perpendicular to the edge (the vertex centroid minus
  `E`, projected off the edge direction, normalized):

      h = -||E - P|| * dot(ê, ŵ)

  This is exact for a convex polygon. An edge point exactly on the line has
  `h = 0` and is kept (grazing), not skipped. If `ŵ` is degenerate because the
  centroid lies on the edge's line, `h` deterministically falls back to `0`.

  ## Loss function

  `J(v)` is the P.526 Eq. 31 approximation of the exact Fresnel-integral loss
  (Eq. 30), with the recommendation's `J = 0` clamp below `v = -0.78`. The
  approximation is **within 0.123 dB** of exact Eq. 30 for `v >= -0.78`, so
  the clamp and the approximation are kept as the P.526 engineering choice.

  ## No material double-count

  `J(v)` is the whole diffraction loss of the opaque knife edge. The wall
  material's catalogue `diffraction_loss_db` is deliberately **not** added:
  that would double count. The material field stays as metadata for the
  deferred UTD model.

  ## Edges and multiple walls

  Each blocking wall yields one path from its least-loss edge; ties break by
  polygon vertex order. Multiple blocking walls yield **independent** per-wall
  paths, which the DSP sums like any other paths.

  Do **not** combine blocking walls with a parallel power sum: P.526 §5.1's
  `Jav = J - 10log10(N)` applies to the parallel edges of one finite screen,
  not to successive obstacles in series, where it would reduce loss as
  blockers are added. Multi-edge models are deferred (#75); this decision is
  intentional and tested so it is not "fixed" back.

  Both legs (TX->edge, edge->RX) are checked against every wall, including the
  blocking wall itself. Walls are processed in stable id order. This is a
  teaching model, not a calibrated prediction.
  """

  alias Chronos.Channel.Path
  alias Chronos.Channel.Physics
  alias Chronos.Geometry
  alias Chronos.World

  @default_max_paths 32

  @doc """
  Returns the best diffracted path for every wall that blocks the direct path.

  Options:

    * `:diffraction` - set to `false` to disable diffraction (default `true`)
    * `:max_paths` - maximum number of paths to return (default `32`)
    * `:speed_of_light`, `:carrier_freq_hz`, `:global_gain`, `:tx_power` - the
      shared propagation options from `Chronos.Channel.Physics`

  Invalid option values raise `ArgumentError`
  (`Chronos.Channel.Physics.validate_opts!/1`).

  Walls are processed in stable id order. If several edges on one wall have
  the same loss, polygon vertex order breaks the tie.
  """
  @spec paths(World.Node.t(), World.Node.t(), list(World.Wall.t()), keyword()) :: [Path.t()]
  def paths(
        %World.Node{pos: tx_pos, vel: tx_vel},
        %World.Node{pos: rx_pos, vel: rx_vel},
        walls,
        opts
      ) do
    opts = Physics.validate_opts!(opts)

    with true <- Keyword.get(opts, :diffraction, true) != false,
         {:ok, direction} <- line_direction(tx_pos, rx_pos),
         {:ok, wavelength} <- positive_wavelength(opts),
         {:ok, speed_of_light} <- positive_speed_of_light(opts),
         max_paths <- max_paths(opts) do
      walls
      |> blocking_walls(tx_pos, rx_pos)
      |> Enum.map(
        &best_path_for_wall(
          &1,
          tx_pos,
          rx_pos,
          tx_vel,
          rx_vel,
          direction,
          walls,
          opts,
          wavelength,
          speed_of_light
        )
      )
      |> Enum.reject(&is_nil/1)
      |> Enum.take(max_paths)
    else
      _ -> []
    end
  end

  defp blocking_walls(walls, tx_pos, rx_pos) do
    walls
    |> Enum.sort_by(&to_string(&1.id))
    |> Enum.filter(fn
      %World.Wall{vertices: vertices, normal: normal} ->
        length(vertices) >= 3 and
          Geometry.segment_intersects_polygon?(tx_pos, rx_pos, vertices, normal)

      _ ->
        false
    end)
  end

  defp best_path_for_wall(
         %World.Wall{vertices: vertices} = wall,
         tx_pos,
         rx_pos,
         tx_vel,
         rx_vel,
         direction,
         walls,
         opts,
         wavelength,
         speed_of_light
       ) do
    # Legs are validated against every wall, including the blocking wall
    # itself: a leg may touch the wall at the diffraction edge (endpoint
    # contact, which `World.segment_blocked_by?/4` allows) but must not pass
    # through its interior. For a planar wall a leg ending on the wall plane
    # can only contact it at that endpoint, so this is defense in depth.
    ignored_ids = MapSet.new()
    centroid = vertex_centroid(vertices)

    candidates =
      vertices
      |> Geometry.polygon_edges()
      |> Enum.map(&edge_candidate(&1, tx_pos, direction, centroid))
      |> Enum.filter(fn {edge_point, _height, _distance} ->
        edge_point != tx_pos and edge_point != rx_pos
      end)
      |> Enum.filter(fn {edge_point, _height, _distance} ->
        not segment_occluded_by_others?(tx_pos, edge_point, walls, ignored_ids) and
          not segment_occluded_by_others?(edge_point, rx_pos, walls, ignored_ids)
      end)
      |> Enum.map(fn {edge_point, height, distance_to_tx} ->
        distance_to_rx = Geometry.distance(edge_point, rx_pos)

        fresnel_parameter =
          height *
            :math.sqrt(2.0 / wavelength * (1.0 / distance_to_tx + 1.0 / distance_to_rx))

        # The knife-edge loss is the whole diffraction loss. Do not add the
        # material's diffraction loss here: it double counts (the catalogue
        # field stays metadata for the deferred UTD work).
        loss_db = knife_edge_loss_db(fresnel_parameter)
        {edge_point, distance_to_tx, distance_to_rx, loss_db}
      end)

    case candidates do
      [] ->
        nil

      candidates ->
        # One path per wall: keep the least-loss edge. Strict `<` keeps the
        # earlier candidate on ties, and candidates are in polygon vertex
        # order, so ties break deterministically by vertex order.
        {edge_point, _distance_to_tx, _distance_to_rx, loss_db} =
          Enum.reduce(candidates, hd(candidates), fn candidate, best ->
            if elem(candidate, 3) < elem(best, 3), do: candidate, else: best
          end)

        build_path(
          wall,
          edge_point,
          loss_db,
          tx_pos,
          rx_pos,
          tx_vel,
          rx_vel,
          opts,
          wavelength,
          speed_of_light
        )
    end
  end

  # Returns the point on an edge closest to the infinite direct line, its
  # signed obstruction height, and its distance to the transmitter.
  defp edge_candidate({a, b}, tx_pos, direction, centroid) do
    edge_vector = Geometry.sub(b, a)
    perpendicular_edge = perpendicular_component(edge_vector, direction)
    perpendicular_to_tx = perpendicular_component(Geometry.sub(a, tx_pos), direction)
    edge_length_squared = Geometry.dot(perpendicular_edge, perpendicular_edge)

    parameter =
      if edge_length_squared == 0.0 do
        0.0
      else
        (-Geometry.dot(perpendicular_to_tx, perpendicular_edge) / edge_length_squared)
        |> clamp(0.0, 1.0)
      end

    edge_point = Geometry.add(a, Geometry.scale(edge_vector, parameter))
    line_point = closest_point_on_infinite_line(edge_point, tx_pos, direction)
    height = signed_obstruction_height(edge_point, line_point, edge_vector, centroid)

    {edge_point, height, Geometry.distance(tx_pos, edge_point)}
  end

  # ITU-R P.526 Eq. 26 signed obstruction height: positive when the edge
  # protrudes above the TX-RX line (the wall interior points back toward the
  # line), negative when the edge is on the clearance side below it.
  #
  #   h = -||E - P|| * dot(e_hat, w_hat)
  #
  # with P the closest point on the infinite line, e_hat = (E - P)/||E - P||,
  # and w_hat the unit direction from E into the wall interior, perpendicular
  # to the edge. Deterministic fallbacks: an edge point exactly on the line
  # has h = 0 (grazing is kept, not skipped), and a degenerate w_hat (the
  # centroid lies on the edge's line, or the edge is zero length) also gives
  # h = 0.
  defp signed_obstruction_height(edge_point, line_point, edge_vector, centroid) do
    offset = Geometry.sub(edge_point, line_point)
    distance = Geometry.norm(offset)

    with true <- distance > 0.0,
         {:ok, e_hat} <- Geometry.normalize(offset),
         {:ok, edge_hat} <- Geometry.normalize(edge_vector),
         inward = perpendicular_component(Geometry.sub(centroid, edge_point), edge_hat),
         {:ok, w_hat} <- Geometry.normalize(inward) do
      -distance * Geometry.dot(e_hat, w_hat)
    else
      _ -> 0.0
    end
  end

  # Vertex centroid: the mean of the polygon's vertices. Used only to pick the
  # inward direction of an edge, so any interior reference point works for a
  # convex polygon.
  defp vertex_centroid(vertices) do
    count = length(vertices)

    vertices
    |> Enum.reduce({0.0, 0.0, 0.0}, fn vertex, acc -> Geometry.add(acc, vertex) end)
    |> Geometry.scale(1.0 / count)
  end

  defp build_path(
         wall,
         edge_point,
         total_loss_db,
         tx_pos,
         rx_pos,
         tx_vel,
         rx_vel,
         opts,
         wavelength,
         speed_of_light
       ) do
    points = [tx_pos, edge_point, rx_pos]
    total_length = Physics.path_length(points)
    gain = Physics.path_gain(total_length, total_loss_db, opts)
    doppler_hz = Physics.doppler_hz(points, tx_vel, rx_vel, wavelength)
    delay_s = total_length / speed_of_light
    phase = Physics.path_phase(delay_s, opts)

    if Physics.finite_positive?(total_length) and Physics.finite?(total_loss_db) and
         Physics.finite?(gain) and Physics.finite?(doppler_hz) and Physics.finite?(phase) do
      Path.new(
        delay_s: delay_s,
        gain: gain,
        doppler_hz: doppler_hz,
        phase: phase,
        kind: :diffraction,
        bounces: 0,
        points: points,
        interactions: [{:diffraction, wall.id, edge_point}]
      )
    end
  end

  @doc """
  Returns the ITU-R P.526 single knife-edge diffraction loss in decibels.

  `fresnel_parameter` is the signed Fresnel parameter `v`:

      v = h * sqrt(2 / wavelength * (1 / d1 + 1 / d2))

  where `h` is the signed obstruction height above the direct path (negative
  below it), and `d1` and `d2` are the distances from the transmitter and the
  receiver to the obstruction. The loss is

      J(v) = 6.9 + 20 * log10(sqrt((v - 0.1)^2 + 1) + v - 0.1)

  which gives about 6 dB at `v = 0`, 14 dB at `v = 1`, and 19 dB at `v = 2`.
  This is the P.526 Eq. 31 approximation, within 0.123 dB of the exact Eq. 30
  Fresnel-integral form for `v >= -0.78`. Values below `-0.78` mean the
  obstruction is well clear of the direct path (negative clearance), so the
  diffraction loss is clamped to zero: the recommendation's own engineering
  simplification.
  """
  @spec knife_edge_loss_db(float()) :: float()
  def knife_edge_loss_db(fresnel_parameter) when fresnel_parameter < -0.78, do: 0.0

  def knife_edge_loss_db(fresnel_parameter) do
    argument =
      :math.sqrt((fresnel_parameter - 0.1) * (fresnel_parameter - 0.1) + 1.0) +
        fresnel_parameter - 0.1

    6.9 + 20.0 * :math.log10(argument)
  end

  defp segment_occluded_by_others?(a, b, walls, ignored_ids) do
    World.segment_blocked_by?(a, b, walls, MapSet.to_list(ignored_ids))
  end

  defp closest_point_on_infinite_line(point, tx_pos, direction) do
    projection = Geometry.dot(Geometry.sub(point, tx_pos), direction)
    extent = max(abs(projection), 1.0) + 1.0
    segment_start = Geometry.sub(tx_pos, Geometry.scale(direction, extent))
    segment_end = Geometry.add(tx_pos, Geometry.scale(direction, extent))

    Geometry.closest_point_on_segment(point, {segment_start, segment_end})
  end

  defp perpendicular_component(vector, direction) do
    parallel = Geometry.scale(direction, Geometry.dot(vector, direction))
    Geometry.sub(vector, parallel)
  end

  defp line_direction(tx_pos, rx_pos) do
    case Geometry.normalize(Geometry.sub(rx_pos, tx_pos)) do
      {:ok, direction} -> {:ok, direction}
      {:error, :zero_vector} -> :error
    end
  end

  defp positive_wavelength(opts) do
    wavelength = Physics.wavelength(opts)

    if Physics.finite_positive?(wavelength) do
      {:ok, wavelength}
    else
      :error
    end
  end

  defp positive_speed_of_light(opts) do
    speed_of_light = Physics.speed_of_light(opts)

    if Physics.finite_positive?(speed_of_light) do
      {:ok, speed_of_light}
    else
      :error
    end
  end

  defp max_paths(opts) do
    case Keyword.get(opts, :max_paths, @default_max_paths) do
      max_paths when is_integer(max_paths) and max_paths > 0 -> max_paths
      _ -> 0
    end
  end

  defp clamp(value, min, max), do: value |> max(min) |> min(max)
end
