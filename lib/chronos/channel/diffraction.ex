defmodule Chronos.Channel.Diffraction do
  @moduledoc """
  Deterministic knife-edge diffraction paths around blocking wall polygons.

  This is the ITU-R P.526 single knife-edge model. For each wall that
  intersects the direct transmitter-to-receiver segment, the model evaluates
  every polygon edge, keeps the least-loss edge, and emits one diffracted path
  per blocking wall.

  ## Signed obstruction height

  The obstruction height `h` is the perpendicular distance `||E - P||` from the
  selected edge point `E` to the straight TX-RX line, signed positive when `E`
  protrudes into the blocking side and **negative when `E` lies on the clear
  side** (P.526 Eq. 26 defines `h` this way). With `P` the closest point on the
  infinite line, `ê = (E - P) / ||E - P||`, and `ŵ` the local inward unit
  normal of that edge in the wall plane:

      h = -sign(dot(ê, ŵ)) * ||E - P||

  An edge point exactly on the line has `h = 0` and is kept (grazing), not
  skipped. Zero-length edges (duplicate consecutive vertices) are skipped.

  ## Loss function

  `J(v)` is the exact P.526 Eq. 30 knife-edge loss

      J(v) = -20 * log10( sqrt((1 - C(v) - S(v))^2 + (C(v) - S(v))^2) / 2 )

  where `C` and `S` are the Fresnel cosine and sine integrals
  `C(v) = integral_0^v cos(pi t^2 / 2) dt` and
  `S(v) = integral_0^v sin(pi t^2 / 2) dt`. There is **no clamp**: negative `v`
  is the focusing region where the obstruction clears the direct path, and
  `J(v)` is negative (gain) there, rippling toward `0 dB` as `v -> -inf`.
  `J(0) = 6.0206 dB`, `J(2) = 19.0910 dB`, and `J(-1) = -1.0010 dB`.

  `C` and `S` are evaluated with a fixed, mirrorable scheme (no adaptive
  iteration and no library Fresnel routine):

    * `|v| <= 2`: a 16-term alternating power series. The truncation error is
      bounded by the first omitted term, below `1e-11` in `C` and `S` at
      `|v| = 2` and far smaller below it.
    * `2 < |v| <= 1e4`: the Boersma rational approximation used by P.526
      §2.7 (Eq. 8b, the `x >= 4` branch, since `x = pi v^2 / 2 > 2 pi` at the
      crossover), with absolute error below `5e-10` (Boersma 1960; see also
      Mielenz, J. Res. NIST 105, 2000).
    * `|v| > 1e4`: the asymptotic limits `C, S -> ±0.5`, and the loss uses
      the leading Eq. 30 tail `20 log10(pi v) + 10 log10(2)` for positive `v`
      (or `0 dB` for negative `v`), so every finite input returns a finite
      result.

  `C` and `S` are odd (`C(-v) = -C(v)`, `S(-v) = -S(v)`), so negative `v`
  reuses the magnitude and flips the sign.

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

  # Fresnel-integral scheme (see "Loss function" in the moduledoc).
  @series_terms 16
  @series_crossover 2.0
  @asymptotic_parameter 1.0e4
  @half_pi :math.pi() / 2.0
  @half_pi_squared @half_pi * @half_pi

  # Boersma coefficients as tabulated in ITU-R P.526 §2.7 (Eq. 8b).
  @boersma_c [
    0.0,
    -0.024933975,
    0.000003936,
    0.005770956,
    0.000689892,
    -0.009497136,
    0.011948809,
    -0.006748873,
    0.000246420,
    0.002102967,
    -0.001217930,
    0.000233939
  ]
  @boersma_d [
    0.199471140,
    0.000000023,
    -0.009351341,
    0.000023006,
    0.004851466,
    0.001903218,
    -0.017122914,
    0.029064067,
    -0.027928955,
    0.016497308,
    -0.005598515,
    0.000838386
  ]
  # Highest-degree coefficient first, for Horner evaluation.
  @boersma_c_horner Enum.reverse(@boersma_c)
  @boersma_d_horner Enum.reverse(@boersma_d)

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
         {:ok, direction} <- line_direction(tx_pos, rx_pos) do
      wavelength = Physics.wavelength(opts)
      speed_of_light = Physics.speed_of_light(opts)
      max_paths = Keyword.get(opts, :max_paths, @default_max_paths)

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
    centroid = vertex_centroid(vertices)

    candidates =
      vertices
      |> Geometry.polygon_edges()
      |> Enum.flat_map(fn edge ->
        case edge_candidate(edge, tx_pos, rx_pos, direction, wall, centroid) do
          nil -> []
          candidate -> [candidate]
        end
      end)
      |> Enum.filter(fn {edge_point, _height, _distance_tx, _distance_rx} ->
        not World.segment_blocked_by?(tx_pos, edge_point, walls, []) and
          not World.segment_blocked_by?(edge_point, rx_pos, walls, [])
      end)
      |> Enum.map(fn {edge_point, height, distance_to_tx, distance_to_rx} ->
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

  @min_terminal_distance 1.0e-9

  # Returns the point on an edge closest to the infinite direct line, its
  # signed obstruction height, and its distances to the terminals, skipping
  # zero-length edges and edges touching/underflowing either terminal.
  defp edge_candidate({a, b}, tx_pos, rx_pos, direction, wall, centroid) do
    edge_vector = Geometry.sub(b, a)

    with {:ok, edge_hat} <- Geometry.normalize(edge_vector) do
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
      distance_to_tx = Geometry.distance(tx_pos, edge_point)
      distance_to_rx = Geometry.distance(edge_point, rx_pos)

      if distance_to_tx > @min_terminal_distance and distance_to_rx > @min_terminal_distance do
        line_point = closest_point_on_infinite_line(edge_point, tx_pos, direction)

        height =
          signed_obstruction_height(edge_point, line_point, a, b, edge_hat, wall, centroid)

        {edge_point, height, distance_to_tx, distance_to_rx}
      end
    else
      {:error, :zero_vector} -> nil
    end
  end

  defp signed_obstruction_height(edge_point, line_point, a, b, edge_hat, wall, centroid) do
    offset = Geometry.sub(edge_point, line_point)
    distance = Geometry.norm(offset)

    with true <- distance > 0.0,
         {:ok, e_hat} <- Geometry.normalize(offset),
         {:ok, w_hat} <- inward_edge_normal(a, b, edge_point, edge_hat, wall, centroid) do
      dot = Geometry.dot(e_hat, w_hat)

      cond do
        dot > 1.0e-12 -> -distance
        dot < -1.0e-12 -> distance
        true -> 0.0
      end
    else
      _ -> 0.0
    end
  end

  # Local inward unit normal in the wall plane, perpendicular to `edge_hat`.
  # Disambiguates the two perpendicular directions via strict polygon interior
  # testing so non-convex walls and edges collinear with the centroid resolve
  # accurately, falling back to the centroid only for sub-epsilon edges.
  defp inward_edge_normal(a, b, edge_point, edge_hat, wall, centroid) do
    with {:ok, wall_normal} <- Geometry.normalize(wall.normal),
         {:ok, perp} <- Geometry.normalize(Geometry.cross(edge_hat, wall_normal)) do
      mid = Geometry.scale(Geometry.add(a, b), 0.5)
      probe = min(Geometry.distance(a, b) * 0.1, 1.0e-4)

      cond do
        probe > 0.0 and
            Geometry.point_strictly_inside_polygon?(
              Geometry.add(mid, Geometry.scale(perp, probe)),
              wall.vertices,
              wall_normal
            ) ->
          {:ok, perp}

        probe > 0.0 and
            Geometry.point_strictly_inside_polygon?(
              Geometry.add(mid, Geometry.scale(perp, -probe)),
              wall.vertices,
              wall_normal
            ) ->
          {:ok, Geometry.scale(perp, -1.0)}

        true ->
          Geometry.normalize(
            perpendicular_component(Geometry.sub(centroid, edge_point), edge_hat)
          )
      end
    else
      _ ->
        Geometry.normalize(perpendicular_component(Geometry.sub(centroid, edge_point), edge_hat))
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
  Returns the Fresnel cosine and sine integrals `{C(v), S(v)}`:

      C(v) = integral_0^v cos(pi t^2 / 2) dt
      S(v) = integral_0^v sin(pi t^2 / 2) dt

  Evaluation is the fixed scheme documented in the moduledoc: a 16-term power
  series for `|v| <= 2`, the Boersma rational approximation for
  `2 < |v| <= 1e4`, and the asymptotic limit `{±0.5, ±0.5}` beyond. `C` and
  `S` are odd, so a negative argument returns the negated positive-argument
  value. Every finite input returns finite values.
  """
  @spec fresnel_integrals(number()) :: {float(), float()}
  def fresnel_integrals(v) when is_number(v) do
    v = v * 1.0
    magnitude = abs(v)

    {c, s} =
      cond do
        magnitude > @asymptotic_parameter -> {0.5, 0.5}
        magnitude <= @series_crossover -> power_series(magnitude)
        true -> boersma(magnitude)
      end

    if v < 0.0, do: {-c, -s}, else: {c, s}
  end

  @doc """
  Returns the exact ITU-R P.526 single knife-edge diffraction loss in decibels.

  `fresnel_parameter` is the signed Fresnel parameter `v`:

      v = h * sqrt(2 / wavelength * (1 / d1 + 1 / d2))

  where `h` is the signed obstruction height above the direct path (negative
  below it), and `d1` and `d2` are the distances from the transmitter and the
  receiver to the obstruction. The loss is the exact P.526 Eq. 30

      J(v) = -20 * log10( sqrt((1 - C(v) - S(v))^2 + (C(v) - S(v))^2) / 2 )

  with `C` and `S` the Fresnel integrals. There is no clamp: negative `v`
  (obstruction clear of the direct path) is the focusing region, where the
  loss is negative (gain) and ripples toward `0 dB` as `v -> -inf`. Canonical
  values: `J(0) = 6.0206`, `J(2) = 19.0910`, `J(-1) = -1.0010`,
  `J(-1.2) = -1.3661` dB.

  The function is total for every finite input: beyond `|v| = 1e4` it uses the
  asymptotic tail instead of the Fresnel values, which would otherwise lose
  all precision to cancellation.
  """
  @spec knife_edge_loss_db(number()) :: float()
  def knife_edge_loss_db(fresnel_parameter) when is_number(fresnel_parameter) do
    v = fresnel_parameter * 1.0

    cond do
      v > @asymptotic_parameter ->
        asymptotic_loss_db(v)

      v < -@asymptotic_parameter ->
        0.0

      true ->
        {c, s} = fresnel_integrals(v)
        magnitude = :math.sqrt((1.0 - c - s) * (1.0 - c - s) + (c - s) * (c - s)) / 2.0
        -20.0 * :math.log10(magnitude)
    end
  end

  # Eq. 30's magnitude is |Fc(v) - (1 + j)/2| / sqrt(2), and the tail is
  # |Fc(v) - (1 + j)/2| ~ 1 / (pi v), giving 20 log10(pi v) + 10 log10(2).
  defp asymptotic_loss_db(v) do
    20.0 * (:math.log10(v) + :math.log10(:math.pi())) + 10.0 * :math.log10(2.0)
  end

  # Fixed-term alternating power series for |v| <= 2. Terms are generated by
  # the ratio of consecutive series coefficients, so the operation order is
  # fixed and mirrorable; the alternating truncation error is bounded by the
  # first omitted term.
  defp power_series(v) do
    v4 = v * v * v * v

    {sum_c, sum_s, _c, _s} =
      Enum.reduce(
        0..(@series_terms - 1),
        {0.0, 0.0, v, @half_pi * v * v * v / 3.0},
        fn n, {sum_c, sum_s, c, s} ->
          next_c =
            -c * @half_pi_squared * v4 * (4 * n + 1) /
              ((2 * n + 1) * (2 * n + 2) * (4 * n + 5))

          next_s =
            -s * @half_pi_squared * v4 * (4 * n + 3) /
              ((2 * n + 2) * (2 * n + 3) * (4 * n + 7))

          {sum_c + c, sum_s + s, next_c, next_s}
        end
      )

    {sum_c, sum_s}
  end

  # ITU-R P.526 §2.7 Eq. 8b, the x >= 4 branch (guaranteed by the crossover:
  # x = pi v^2 / 2 > 2 pi whenever v > 2).
  defp boersma(v) do
    x = @half_pi * v * v
    argument = 4.0 / x
    real = horner(@boersma_c_horner, argument)
    imaginary = -horner(@boersma_d_horner, argument)
    scale = :math.sqrt(argument)
    real = real * scale
    imaginary = imaginary * scale
    cos_x = :math.cos(x)
    sin_x = :math.sin(x)

    {cos_x * real - sin_x * imaginary + 0.5, sin_x * real + cos_x * imaginary + 0.5}
  end

  defp horner(coefficients, x) do
    Enum.reduce(coefficients, 0.0, fn coefficient, acc -> acc * x + coefficient end)
  end

  defp closest_point_on_infinite_line(point, tx_pos, direction) do
    projection = Geometry.dot(Geometry.sub(point, tx_pos), direction)
    Geometry.add(tx_pos, Geometry.scale(direction, projection))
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

  defp clamp(value, min, max), do: value |> max(min) |> min(max)
end
