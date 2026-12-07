defmodule Chronos.Channel.Diffraction do
  @moduledoc """
  Deterministic knife-edge diffraction paths around blocking wall polygons.

  Two ITU-R P.526 mechanisms are combined:

    * **finite-screen edge summation** (§5.1) for the edges of one wall;
    * **multiple-knife-edge series diffraction** (§4.3, Deygout) across
      successive blocking walls.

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
  opt-in UTD model (see below), which derives material effects from
  `:relative_permittivity` / `:conductivity_s_per_m` instead of the catalogue.

  ## True UTD (opt-in)

  `:diffraction_model` selects the diffraction model:

    * `:knife_edge` (default) - everything documented above, unchanged;
    * `:utd` - the ITU-R P.526-16 §6 uniform theory of diffraction (UTD)
      field for a finitely conducting wedge (Eqs. 90-106), as a documented
      teaching model.

  UTD is opt-in and never replaces the knife-edge model silently. It keeps the
  same path geometry (blocking edges and Deygout order) as the knife-edge
  model, but carries the **complex** diffracted field instead of a scalar
  loss.

  ### Polar representation in the existing path record

  A path already stores a complex field in polar form: `gain` is its
  magnitude and `phase` is its argument. UTD fills both exactly, so the
  24-byte packing, the NIF, and `Chronos.DSP.Reference` need no change - both
  values are already carried. With `F` the complex field relative to free
  space over the same polyline,

      F        = product over edges of D_e * sqrt(1/s1 + 1/s2)
      gain     = Physics.path_gain(total_length, -20 log10 |F|, opts)
      phase    = Physics.wrap_phase(Physics.path_phase(delay_s, opts) + arg(F))

  `gain` therefore carries `|F|` times the free-space and link-budget
  factors, and `phase` carries `arg(F)` on top of the delay phase. The
  diffraction path carries only the diffracted ray; the line-of-sight ray is
  its own path (P.526 Eq. 105 is used only by the n = 2 equivalence check in
  the tests).

  ### Formulation

  With `n = 2` (zero-thickness wall edge, a half-plane), `k = 2 pi / lambda`,
  `L = s1 s2 / (s1 + s2)`, and `F(x)` the P.526 transition function built from
  the Fresnel integrals above:

      D = -exp(-j pi/4) / (2 n sqrt(2 pi k)) * [
            cot((pi + (phi2 - phi1)) / (2 n)) F(k L a+ (phi2 - phi1))
          + cot((pi - (phi2 - phi1)) / (2 n)) F(k L a- (phi2 - phi1))
          + R0 cot((pi - (phi2 + phi1)) / (2 n)) F(k L a- (phi2 + phi1))
          + Rn cot((pi + (phi2 + phi1)) / (2 n)) F(k L a+ (phi2 + phi1)) ]

      F(x) = 2 j sqrt(x) exp(j x) sqrt(pi / 2) [(1/2 - C(u)) - j (1/2 - S(u))]
      u    = sqrt(2 x / pi)
      a±(beta) = 2 cos^2((2 n pi N± - beta) / 2)
      N±       = nearest integer to (beta ± pi) / (2 n pi)
      R_perp   = (sin(phi) - sqrt(eta - cos^2(phi))) /
                 (sin(phi) + sqrt(eta - cos^2(phi)))
      R_par    = (eta sin(phi) - sqrt(eta - cos^2(phi))) /
                 (eta sin(phi) + sqrt(eta - cos^2(phi)))
      eta      = eps_r - j 18e9 sigma / f          (f in Hz)
      phi      = phi1 for R0, n pi - phi2 for Rn

  `phi1` and `phi2` are the incident and diffracted angles measured from the
  illuminated face in the plane perpendicular to the edge. The transition
  function reuses `fresnel_integrals/1`, so no new special function is
  introduced.

  ### Polarization

  Chronos has no polarization state. `:polarization` is `:soft` (default,
  perpendicular/TE), `:hard` (parallel/TM), or `:average` (the arithmetic mean
  of the two complex coefficients). This is illustrative, not a calibrated
  polarization model.

  ### Material

  `:relative_permittivity` (default `5.3`) and `:conductivity_s_per_m`
  (default `0.01`) are finite, validated, concrete-like illustrative values
  used only by UTD, through `eta` and the face reflection coefficients
  `R0`/`Rn`. The material catalogue is untouched.

  ### 2D specialization and skew

  P.526 §6 is the two-dimensional wedge geometry. For each edge Chronos
  projects the terminal directions onto the plane perpendicular to the edge,
  keeps the true 3D distances `s1`, `s2`, and uses `n = 2`. This is the
  straight-edge/perpendicular-plane approximation: it is accurate for
  vertical wall edges and near-horizontal rays (the angle between edge and
  incident ray is near 90 degrees); a rigorous oblique reduction would
  replace `k` by `k sin(beta0)` in the ray-fixed coordinates of
  Kouyoumjian-Pathak (Balanis §13.3.3). Steep rays are therefore
  approximate.

  ### Cotangent singularities

  When a cotangent argument is a multiple of `pi` (a shadow or reflection
  boundary), the `cot * F` term is evaluated with the P.526 Eq. 102 finite
  limit using `epsilon` from Eqs. 103-104 instead of dividing by zero. Exactly
  at `epsilon = 0` the limit is taken from the `epsilon > 0` side; both sides
  give the same field magnitude.

  ### Multiple edges

  The contributing edges of one wall are summed coherently as complex fields
  (the knife-edge model can only power-sum them), and successive walls in the
  Deygout chain multiply their complex fields. The path delay still follows
  the representative edge, so small inter-edge delay differences are not
  resolved; the same single-path simplification applies to the knife-edge
  model.

  ## Finite-screen edge summation

  Every edge of a blocking wall that survives the edge filter is a knife edge
  with its own Fresnel parameter `v_i` and exact loss `J_i`. A scalar-gain
  model has no field phase to add, so the edges of one wall combine as a power
  sum over their linear amplitudes:

      J_wall = -10 * log10( sum_i 10^(-J_i / 10) )

  For `N` equal edges at loss `J` this is `J - 10 log10(N)` (P.526 §5.1's
  finite-width-screen result). `finite_screen_loss_db/1` implements this
  convention. Coherent (complex-amplitude) summation is not available in a
  scalar-gain model: it would need a phase per edge that the knife-edge
  approximation does not carry. The convention is intentionally additive in
  power, so more edges of one screen can only lower the combined loss.

  Edge filtering is unchanged from #61: an edge contributes when its closest
  point is not a terminal, when neither leg to it is blocked by a wall that is
  not part of the current series path, and its signed height is used as-is
  (negative below the line is focusing gain). The least-loss edge of the wall
  is its representative for path geometry and for choosing the dominant wall;
  ties break by polygon vertex order.

  ## Series walls: Deygout

  Blocking walls in series are **not** power-summed. §5.1 applies to the
  parallel edges of one screen; applying it across successive obstacles would
  *reduce* the loss as blockers are added. Across walls the model uses the
  Deygout construction of P.526 §4.3:

    1. Of the walls blocking the current terminal-to-terminal segment, the
       **dominant** wall has the largest main-edge Fresnel parameter `v`
       (ties: wall id, then polygon vertex order).
    2. Its finite-screen loss is computed from the true distances to the
       current terminals (`d1` and `d2` are the actual terminal-to-edge
       distances, not projections).
    3. Its representative edge splits the path, and the terminal-to-edge and
       edge-to-terminal sub-paths are solved recursively for the remaining
       walls. The losses add in decibels, so successive obstructing walls
       increase the total (a wall in the focusing region can still contribute
       gain, exactly as a single edge can).

  The result is **one** diffracted path per TX-RX pair: a wall set in series is
  one path around all of them (the DSP would otherwise sum independent per-wall
  paths and double count). `points` is the polyline
  `TX -> edge_1 -> ... -> edge_n -> RX`, and `interactions` is one
  `{:diffraction, wall_id, edge_point}` per contributing wall, in path order.
  A single blocking wall still yields one path, with its edges summed by
  `finite_screen_loss_db/1`.

  Every leg of the returned polyline is checked against every wall
  (`Chronos.World.segment_blocked_by?/4`): a leg may touch a wall at its
  diffraction endpoint but may not pass through a wall interior. Walls are
  processed in stable id order, so the result is deterministic. This is a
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
  Returns the one combined diffracted path when walls block the direct path.

  Options:

    * `:diffraction` - set to `false` to disable diffraction (default `true`)
    * `:diffraction_model` - `:knife_edge` (default) or `:utd`
    * `:polarization` - UTD only: `:soft` (default), `:hard`, or `:average`
    * `:relative_permittivity`, `:conductivity_s_per_m` - UTD only: the
      wedge material, with concrete-like illustrative defaults
    * `:max_paths` - maximum number of paths to return (default `32`)
    * `:speed_of_light`, `:carrier_freq_hz`, `:global_gain`, `:tx_power` - the
      shared propagation options from `Chronos.Channel.Physics`

  Invalid option values raise `ArgumentError`
  (`Chronos.Channel.Physics.validate_opts!/1`).

  Walls are processed in stable id order. If several edges on one wall have
  the same loss, polygon vertex order breaks the tie. The returned path is the
  Deygout series combination described in the moduledoc; a single blocking
  wall still returns a single path.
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
         {:ok, _direction} <- line_direction(tx_pos, rx_pos) do
      wavelength = Physics.wavelength(opts)
      speed_of_light = Physics.speed_of_light(opts)
      max_paths = Keyword.get(opts, :max_paths, @default_max_paths)
      config = diffraction_config(opts, wavelength)

      {interactions, total_loss_db, field} =
        deygout(tx_pos, rx_pos, walls, walls, wavelength, config)

      points =
        [tx_pos | Enum.map(interactions, fn {:diffraction, _id, point} -> point end)] ++
          [rx_pos]

      if interactions != [] and valid_polyline?(points, walls) do
        [
          build_path(
            interactions,
            points,
            total_loss_db,
            field,
            tx_vel,
            rx_vel,
            opts,
            wavelength,
            speed_of_light
          )
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.take(max_paths)
      else
        []
      end
    else
      _ -> []
    end
  end

  # Deygout recursion (P.526 §4.3): pick the dominant wall blocking `a`-`b`,
  # add its finite-screen loss, then solve both sub-paths with the remaining
  # walls while still testing occlusion against `all_walls`. Returns
  # `{interactions, total_loss_db, field}` with `field == nil` for knife-edge.
  defp deygout(a, b, all_walls, remaining, wavelength, config) do
    blocking = blocking_walls(remaining, a, b)
    ignore_ids = Enum.map(blocking, & &1.id)

    screens =
      Enum.flat_map(blocking, fn wall ->
        case wall_screen(wall, a, b, all_walls, ignore_ids, wavelength, config) do
          {:ok, screen} -> [{wall, screen}]
          :error -> []
        end
      end)

    case screens do
      [] ->
        {[], 0.0, field_identity(config)}

      screens ->
        {wall, screen} = dominant_wall(screens)
        rest = without_wall(remaining, wall.id)
        interaction = {:diffraction, wall.id, screen.edge_point}

        {left_interactions, left_loss, left_field} =
          deygout(a, screen.edge_point, all_walls, rest, wavelength, config)

        # Each wall contributes at most once to a path. A wall that would
        # also block the RX side resolves to the TX side (left first) and
        # the final polyline check rejects the path if a leg still passes
        # through it.
        used = MapSet.new(left_interactions, fn {:diffraction, id, _point} -> id end)
        right_walls = without_used(rest, used)

        {right_interactions, right_loss, right_field} =
          deygout(screen.edge_point, b, all_walls, right_walls, wavelength, config)

        field = combine_fields(config, left_field, screen.field, right_field)

        {left_interactions ++ [interaction] ++ right_interactions,
         left_loss + screen.loss_db + right_loss, field}
    end
  end

  @min_terminal_distance 1.0e-9

  # One wall's finite-screen edge set for the segment `a`-`b`. Edges are
  # filtered by endpoints and by occlusion; the wall's combined loss is the
  # power sum of the surviving edge losses (see the moduledoc).
  defp wall_screen(
         %World.Wall{vertices: vertices} = wall,
         a,
         b,
         all_walls,
         ignore_ids,
         wavelength,
         config
       ) do
    with {:ok, direction} <- line_direction(a, b) do
      centroid = vertex_centroid(vertices)
      ignore_ids = [wall.id | ignore_ids]

      candidates =
        vertices
        |> Geometry.polygon_edges()
        |> Enum.with_index()
        |> Enum.map(fn {{from, to}, index} ->
          edge_candidate(from, to, index, a, b, direction, wall, centroid, wavelength)
        end)
        |> Enum.reject(&is_nil/1)
        |> Enum.filter(fn candidate ->
          edge_point = candidate.edge_point

          not World.segment_blocked_by?(a, edge_point, all_walls, ignore_ids) and
            not World.segment_blocked_by?(edge_point, b, all_walls, ignore_ids)
        end)

      case candidates do
        [] -> :error
        candidates -> {:ok, screen(candidates, a, b, config)}
      end
    else
      :error -> :error
    end
  end

  # The representative edge is the least-loss one (ties by vertex order); the
  # wall's loss is the power sum of every surviving edge. In UTD mode the
  # wall also carries the coherent (complex) sum of its edge fields.
  defp screen(candidates, a, b, config) do
    representative =
      Enum.reduce(candidates, hd(candidates), fn candidate, best ->
        if {candidate.loss_db, candidate.vertex_index} <
             {best.loss_db, best.vertex_index},
           do: candidate,
           else: best
      end)

    %{
      edge_point: representative.edge_point,
      loss_db: finite_screen_loss_db(Enum.map(candidates, & &1.loss_db)),
      fresnel: representative.fresnel,
      vertex_index: representative.vertex_index,
      field: screen_field(candidates, a, b, config)
    }
  end

  # The wall's complex field: the coherent sum of its edge fields in UTD mode,
  # and no field at all for the scalar knife-edge model.
  defp screen_field(_candidates, _a, _b, :knife_edge), do: nil

  defp screen_field(candidates, a, b, config) do
    Enum.reduce(candidates, {0.0, 0.0}, fn candidate, acc ->
      complex_add(acc, utd_edge_field(candidate, a, b, config))
    end)
  end

  # Dominant obstacle: largest main-edge Fresnel parameter, ties by wall id,
  # then polygon vertex order.
  defp dominant_wall(screens) do
    Enum.min_by(screens, fn {wall, screen} ->
      {-screen.fresnel, to_string(wall.id), screen.vertex_index}
    end)
  end

  # Returns the point on an edge closest to the infinite direct line, its
  # signed obstruction height, and its Fresnel parameter and loss for the
  # current terminals, skipping zero-length edges and edges touching either terminal.
  defp edge_candidate(from, to, index, a, b, direction, wall, centroid, wavelength) do
    edge_vector = Geometry.sub(to, from)

    with {:ok, edge_hat} <- Geometry.normalize(edge_vector) do
      perpendicular_edge = perpendicular_component(edge_vector, direction)
      perpendicular_to_a = perpendicular_component(Geometry.sub(from, a), direction)
      edge_length_squared = Geometry.dot(perpendicular_edge, perpendicular_edge)

      parameter =
        if edge_length_squared == 0.0 do
          0.0
        else
          (-Geometry.dot(perpendicular_to_a, perpendicular_edge) / edge_length_squared)
          |> clamp(0.0, 1.0)
        end

      edge_point = Geometry.add(from, Geometry.scale(edge_vector, parameter))
      distance_to_a = Geometry.distance(a, edge_point)
      distance_to_b = Geometry.distance(edge_point, b)

      if distance_to_a > @min_terminal_distance and distance_to_b > @min_terminal_distance do
        line_point = closest_point_on_infinite_line(edge_point, a, direction)

        {height, inward} =
          signed_obstruction_height(edge_point, line_point, from, to, edge_hat, wall, centroid)

        fresnel =
          height *
            :math.sqrt(2.0 / wavelength * (1.0 / distance_to_a + 1.0 / distance_to_b))

        %{
          edge_point: edge_point,
          edge_direction: edge_hat,
          inward: inward,
          height: height,
          fresnel: fresnel,
          loss_db: knife_edge_loss_db(fresnel),
          vertex_index: index
        }
      end
    else
      {:error, :zero_vector} -> nil
    end
  end

  # ITU-R P.526 Eq. 26 signed obstruction height and the inward screen unit
  # direction from `edge_point`. Returns `{0.0, nil}` when degenerate so UTD
  # falls back cleanly to scalar loss.
  defp signed_obstruction_height(edge_point, line_point, a, b, edge_hat, wall, centroid) do
    offset = Geometry.sub(edge_point, line_point)
    distance = Geometry.norm(offset)

    with true <- distance > 0.0,
         {:ok, e_hat} <- Geometry.normalize(offset),
         {:ok, w_hat} <- inward_edge_normal(a, b, edge_point, edge_hat, wall, centroid) do
      dot = Geometry.dot(e_hat, w_hat)

      height =
        cond do
          dot > 1.0e-12 -> -distance
          dot < -1.0e-12 -> distance
          true -> 0.0
        end

      {height, w_hat}
    else
      _ -> {0.0, nil}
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
         interactions,
         points,
         total_loss_db,
         field,
         tx_vel,
         rx_vel,
         opts,
         wavelength,
         speed_of_light
       ) do
    total_length = Physics.path_length(points)
    {loss_db, field_phase} = path_field_terms(field, total_loss_db)
    gain = Physics.path_gain(total_length, loss_db, opts)
    doppler_hz = Physics.doppler_hz(points, tx_vel, rx_vel, wavelength)
    delay_s = total_length / speed_of_light
    phase = path_phase_with_field(delay_s, field_phase, opts)

    if Physics.finite_positive?(total_length) and Physics.finite?(loss_db) and
         Physics.finite?(gain) and Physics.finite?(doppler_hz) and Physics.finite?(phase) do
      Path.new(
        delay_s: delay_s,
        gain: gain,
        doppler_hz: doppler_hz,
        phase: phase,
        kind: :diffraction,
        bounces: 0,
        points: points,
        interactions: interactions
      )
    end
  end

  # The knife-edge model has no field phase, so it keeps the exact delay phase
  # (including a possible -0.0) untouched; UTD adds its field argument.
  defp path_phase_with_field(delay_s, field_phase, opts) when field_phase == 0.0 do
    Physics.path_phase(delay_s, opts)
  end

  defp path_phase_with_field(delay_s, field_phase, opts) do
    Physics.wrap_phase(Physics.path_phase(delay_s, opts) + field_phase)
  end

  # The knife-edge model keeps its scalar loss and zero extra phase. UTD
  # converts its complex field to the same pair: the loss is the field
  # magnitude in dB and the extra phase is its argument. A vanishing or
  # non-finite field falls back to the scalar loss (documented degenerate
  # case), so a path is never silently dropped.
  defp path_field_terms(nil, loss_db), do: {loss_db, 0.0}

  defp path_field_terms(field, fallback_loss_db) do
    magnitude = utd_magnitude(field)

    if Physics.finite_positive?(magnitude) do
      {-20.0 * :math.log10(magnitude), utd_phase(field)}
    else
      {fallback_loss_db, 0.0}
    end
  end

  # Per-call UTD configuration. The knife-edge model is represented by the
  # atom :knife_edge so the default path never computes complex arithmetic.
  defp diffraction_config(opts, wavelength) do
    case Physics.diffraction_model(opts) do
      :knife_edge ->
        :knife_edge

      :utd ->
        %{
          k: 2.0 * :math.pi() / wavelength,
          eta:
            utd_material_eta(
              Physics.relative_permittivity(opts),
              Physics.conductivity_s_per_m(opts),
              Physics.carrier_freq_hz(opts)
            ),
          polarization: Physics.polarization(opts)
        }
    end
  end

  defp field_identity(:knife_edge), do: nil
  defp field_identity(_config), do: {1.0, 0.0}

  defp combine_fields(:knife_edge, _left, _screen, _right), do: nil

  defp combine_fields(_config, left, screen, right) do
    complex_multiply(complex_multiply(left, screen), right)
  end

  # One edge's complex UTD field relative to free space over the `a`-edge-`b`
  # polyline. The angles are measured in the plane perpendicular to the edge
  # (the documented 2D specialization). A degenerate projection (terminal on
  # the edge axis, zero-length edge, or a wall whose centroid lies on the
  # edge line) falls back to the scalar knife-edge amplitude with no extra
  # phase instead of producing a non-finite field.
  defp utd_edge_field(candidate, a, b, config) do
    %{
      edge_point: edge_point,
      edge_direction: edge_direction,
      inward: inward,
      loss_db: loss_db
    } = candidate

    s1 = Geometry.distance(a, edge_point)
    s2 = Geometry.distance(edge_point, b)

    with true <- s1 > 0.0 and s2 > 0.0,
         {:ok, edge_hat} <- unit_or_error(edge_direction),
         {:ok, inward_hat} <- unit_or_error(inward),
         {:ok, q1} <-
           Geometry.normalize(perpendicular_component(Geometry.sub(a, edge_point), edge_hat)),
         {:ok, q2} <-
           Geometry.normalize(perpendicular_component(Geometry.sub(b, edge_point), edge_hat)),
         {:ok, orientation} <- Geometry.normalize(Geometry.cross(edge_hat, inward_hat)) do
      phi1 = utd_path_angle(q1, inward_hat, orientation)
      phi2 = utd_path_angle(q2, inward_hat, orientation)

      # Normalize so face 0 always lies on the illuminated side (phi1 <= pi);
      # reversing a wall's vertices flips orientation and must not alter UTD.
      {phi1, phi2} =
        if phi1 > :math.pi() do
          {2.0 * :math.pi() - phi1, 2.0 * :math.pi() - phi2}
        else
          {phi1, phi2}
        end

      utd_relative_field(s1, s2, phi1, phi2, config.k, config.eta, config.polarization)
    else
      _ -> {Physics.db_to_linear(-loss_db), 0.0}
    end
  end

  defp unit_or_error(nil), do: :error
  defp unit_or_error(vector), do: Geometry.normalize(vector)

  # Angle of `q` measured counter-clockwise from the inward face direction,
  # wrapped to 0..2pi.
  defp utd_path_angle(q, inward, orientation) do
    angle = :math.atan2(Geometry.dot(q, orientation), Geometry.dot(q, inward))
    wrapped = :math.fmod(angle, 2.0 * :math.pi())
    if wrapped < 0.0, do: wrapped + 2.0 * :math.pi(), else: wrapped
  end

  @doc """
  Combines the losses (dB) of the parallel edges of one finite screen.

  Scalar-gain fields add in power, not in field amplitude:

      J_comb = -10 * log10( sum_i 10^(-J_i / 10) )

  so `N` equal edges at loss `J` combine to `J - 10 log10(N)` (P.526 §5.1).
  More edges of one screen therefore lower the combined loss; a single edge
  is returned unchanged. The empty list is `0.0` dB (no edge contributes).
  Coherent summation is deliberately not used: the knife-edge model carries no
  edge phase to add.
  """
  @spec finite_screen_loss_db([number()]) :: float()
  def finite_screen_loss_db([]), do: 0.0

  def finite_screen_loss_db([_ | _] = losses_db) do
    min_loss = Enum.min(losses_db) * 1.0

    # In the focusing region (negative loss = gain), keep the strongest edge
    # rather than summing gain across edges above free space.
    if min_loss < 0.0 do
      min_loss
    else
      power =
        Enum.reduce(losses_db, 0.0, fn loss_db, acc ->
          acc + :math.pow(10.0, -(loss_db - min_loss) / 10.0)
        end)

      min_loss - 10.0 * :math.log10(power)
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

  # --- UTD (P.526-16 §6) ------------------------------------------------------

  # Below this |epsilon| the cot * F term uses the Eq. 102 finite limit.
  @utd_singularity_epsilon 1.0e-3

  @typedoc "A complex field as a `{real, imaginary}` pair."
  @type complex :: {float(), float()}

  @typedoc "UTD polarization: soft (perpendicular), hard (parallel), or their average."
  @type utd_polarization :: :soft | :hard | :average

  @doc """
  Returns the P.526 transition function `F(x)` of Eqs. 92-93 as a complex
  `{re, im}` pair:

      F(x) = 2j sqrt(x) exp(jx) sqrt(pi/2) [(1/2 - C(u)) - j (1/2 - S(u))]
      u    = sqrt(2 x / pi)

  with `C` and `S` the Fresnel integrals of `fresnel_integrals/1`. `x` must be
  non-negative (it is `k L a±`, a product of positive quantities). `F(0) = 0`
  and `F(x)` tends to `1` for large `x` (the `sqrt(x)` prefactor cancels the
  `1/sqrt(x)` Fresnel remainder).
  """
  @spec utd_transition(float()) :: complex()
  def utd_transition(x) when is_number(x) and x >= 0.0 do
    x = x * 1.0
    u = :math.sqrt(2.0 * x / :math.pi())

    if u > @asymptotic_parameter do
      # Beyond the Fresnel scheme's range the C/S remainder is O(1/u) around
      # the 0.5 limit; the asymptotic F tends to 1, so return its leading term
      # instead of losing it to the 0.5 cancellation.
      {1.0, 0.0}
    else
      {c, s} = fresnel_integrals(u)

      {0.0, 2.0 * :math.sqrt(x)}
      |> complex_multiply(complex_expj(x))
      |> complex_scale(:math.sqrt(:math.pi() / 2.0))
      |> complex_multiply({0.5 - c, -(0.5 - s)})
    end
  end

  @doc """
  Magnitude of a complex field `{re, im}`.
  """
  @spec utd_magnitude(complex()) :: float()
  def utd_magnitude({re, im}), do: :math.sqrt(re * re + im * im)

  @doc """
  Argument of a complex field `{re, im}` in radians, wrapped to `-pi..pi`.
  """
  @spec utd_phase(complex()) :: float()
  def utd_phase({re, im}), do: :math.atan2(im, re)

  @doc """
  Complex relative permittivity of the wedge material, `eta = eps_r - j 18e9
  sigma / f` (P.526 §6; `f` in hertz).
  """
  @spec utd_material_eta(number(), number(), number()) :: complex()
  def utd_material_eta(relative_permittivity, conductivity_s_per_m, frequency_hz) do
    {relative_permittivity * 1.0, -18.0e9 * conductivity_s_per_m / frequency_hz}
  end

  @doc """
  Fresnel reflection coefficient of one wedge face (P.526 Eqs. 100-101).

  `phi` is the angle between the ray and the face, `eta` the complex relative
  permittivity from `utd_material_eta/3`, and `polarization` is `:soft`
  (perpendicular, `R_perp`) or `:hard` (parallel, `R_par`). A perfectly
  conducting face is the `eta -> infinity` limit (`R_soft -> -1`,
  `R_hard -> +1`); `eta = 1` is the absorbing limit (`R = 0`).
  """
  @spec utd_reflection_coefficient(float(), complex(), :soft | :hard) :: complex()
  def utd_reflection_coefficient(phi, {eta_re, eta_im} = eta, polarization)
      when polarization in [:soft, :hard] do
    sin_phi = abs(:math.sin(phi))
    cos_phi = :math.cos(phi)
    root = complex_sqrt({eta_re - cos_phi * cos_phi, eta_im})

    case polarization do
      :soft ->
        complex_divide(
          complex_add({sin_phi, 0.0}, complex_negate(root)),
          complex_add({sin_phi, 0.0}, root)
        )

      :hard ->
        eta_sin = complex_scale(eta, sin_phi)

        complex_divide(
          complex_add(eta_sin, complex_negate(root)),
          complex_add(eta_sin, root)
        )
    end
  end

  @doc """
  UTD diffraction coefficient `D` of P.526 Eq. 91 for a wedge of exterior
  angle `n pi` (so `n = 2` is a zero-thickness screen).

  `k` is the wavenumber, `L = s1 s2 / (s1 + s2)`, and `r0` / `rn` are the
  complex reflection coefficients of the `0` and `n` faces. `polarization`
  selects the coefficient only through the caller-supplied `r0`/`rn` and the
  naming of the result: `:soft` and `:hard` compute the same Eq. 91 with the
  given face coefficients (only the reflection coefficients differ). Returns
  a complex `{re, im}` pair; the cotangent singularity is handled with the
  Eq. 102 finite limit.
  """
  @spec utd_coefficient(
          float(),
          float(),
          float(),
          float(),
          float(),
          complex(),
          complex(),
          :soft | :hard
        ) ::
          complex()
  def utd_coefficient(phi1, phi2, n, k, l, r0, rn, polarization)
      when polarization in [:soft, :hard] do
    beta_minus = phi2 - phi1
    beta_plus = phi2 + phi1

    sum =
      [
        utd_term(beta_minus, 1.0, n, k, l),
        utd_term(beta_minus, -1.0, n, k, l),
        complex_multiply(r0, utd_term(beta_plus, -1.0, n, k, l)),
        complex_multiply(rn, utd_term(beta_plus, 1.0, n, k, l))
      ]
      |> Enum.reduce({0.0, 0.0}, &complex_add/2)

    prefactor = -1.0 / (2.0 * n * :math.sqrt(2.0 * :math.pi() * k))
    complex_multiply(complex_scale(sum, prefactor), complex_expj(-:math.pi() / 4.0))
  end

  @doc """
  Complex UTD field relative to free space over the same polyline,
  `D * sqrt(1/s1 + 1/s2)`.

  `s1` and `s2` are the source-edge and edge-receiver distances, `phi1` /
  `phi2` the angles from the illuminated face in the plane perpendicular to
  the edge, `k` the wavenumber, and `eta` the complex relative permittivity.
  `:soft` and `:hard` compute their own face reflection coefficients;
  `:average` is the arithmetic mean of the two complex fields.
  """
  @spec utd_relative_field(
          float(),
          float(),
          float(),
          float(),
          float(),
          complex(),
          utd_polarization()
        ) ::
          complex()
  def utd_relative_field(s1, s2, phi1, phi2, k, eta, polarization) do
    spreading = :math.sqrt(1.0 / s1 + 1.0 / s2)

    field =
      case polarization do
        :average ->
          soft = utd_single_field(s1, s2, phi1, phi2, k, eta, :soft)
          hard = utd_single_field(s1, s2, phi1, phi2, k, eta, :hard)
          complex_scale(complex_add(soft, hard), 0.5)

        single ->
          utd_single_field(s1, s2, phi1, phi2, k, eta, single)
      end

    complex_scale(field, spreading)
  end

  defp utd_single_field(s1, s2, phi1, phi2, k, eta, polarization) do
    n = 2.0
    l = s1 * s2 / (s1 + s2)
    r0 = utd_reflection_coefficient(phi1, eta, polarization)
    rn = utd_reflection_coefficient(2.0 * :math.pi() - phi2, eta, polarization)
    utd_coefficient(phi1, phi2, n, k, l, r0, rn, polarization)
  end

  # One cot * F term of Eq. 91. `sign` is +1 for the a+ / cot((pi + beta)/2n)
  # terms and -1 for the a- / cot((pi - beta)/2n) terms.
  defp utd_term(beta, sign, n, k, l) do
    nearest =
      trunc(Float.round((beta + sign * :math.pi()) / (2.0 * n * :math.pi())))

    a = 2.0 * :math.pow(:math.cos((2.0 * n * :math.pi() * nearest - beta) / 2.0), 2)
    epsilon = :math.pi() + sign * beta - 2.0 * :math.pi() * n * nearest

    if abs(epsilon) < @utd_singularity_epsilon do
      # P.526 Eq. 102 finite limit (Eqs. 103-104 for epsilon). At epsilon == 0
      # exactly we take the epsilon > 0 side; both sides give the same field
      # magnitude, so the result stays finite and continuous.
      sign_epsilon = if epsilon >= 0.0, do: 1.0, else: -1.0

      inner =
        complex_add(
          {sign_epsilon * :math.sqrt(2.0 * :math.pi() * k * l), 0.0},
          complex_scale(complex_expj(:math.pi() / 4.0), -2.0 * k * l * epsilon)
        )

      complex_scale(complex_multiply(inner, complex_expj(:math.pi() / 4.0)), n)
    else
      angle = (:math.pi() + sign * beta) / (2.0 * n)
      cotangent = :math.cos(angle) / :math.sin(angle)
      complex_scale(utd_transition(k * l * a), cotangent)
    end
  end

  defp complex_add({ar, ai}, {br, bi}), do: {ar + br, ai + bi}
  defp complex_negate({re, im}), do: {-re, -im}

  defp complex_multiply({ar, ai}, {br, bi}),
    do: {ar * br - ai * bi, ar * bi + ai * br}

  defp complex_scale({re, im}, scale), do: {re * scale, im * scale}

  defp complex_expj(angle), do: {:math.cos(angle), :math.sin(angle)}

  defp complex_divide({ar, ai}, {br, bi}) do
    denominator = br * br + bi * bi

    if denominator == 0.0 do
      {0.0, 0.0}
    else
      {(ar * br + ai * bi) / denominator, (ai * br - ar * bi) / denominator}
    end
  end

  # Principal square root, branch cut on the negative real axis.
  defp complex_sqrt({re, im}) do
    magnitude = :math.sqrt(re * re + im * im)

    cond do
      magnitude == 0.0 ->
        {0.0, 0.0}

      im == 0.0 and re < 0.0 ->
        {0.0, :math.sqrt(-re)}

      true ->
        real = :math.sqrt((magnitude + re) / 2.0)
        imaginary = :math.sqrt((magnitude - re) / 2.0)
        if im < 0.0, do: {real, -imaginary}, else: {real, imaginary}
    end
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

  defp blocking_walls(walls, a, b) do
    walls
    |> Enum.filter(&match?(%World.Wall{}, &1))
    |> Enum.sort_by(&to_string(&1.id))
    |> Enum.filter(fn %World.Wall{vertices: vertices, normal: normal} ->
      length(vertices) >= 3 and segment_intersects_polygon_interior?(a, b, vertices, normal)
    end)
  end

  defp segment_intersects_polygon_interior?(a, b, vertices, normal) do
    case Geometry.segment_plane_intersect(a, b, hd(vertices), normal) do
      {:ok, point, t} ->
        t > @min_terminal_distance and t < 1.0 - @min_terminal_distance and
          Geometry.point_in_polygon(point, vertices, normal)

      _ ->
        false
    end
  end

  # The whole polyline must be traversable: each leg may touch a wall at its
  # diffraction endpoint but may not pass through a wall interior.
  defp valid_polyline?([_single], _walls), do: true

  defp valid_polyline?([a, b | rest], walls) do
    not World.segment_blocked_by?(a, b, walls, []) and valid_polyline?([b | rest], walls)
  end

  defp without_wall(walls, id) do
    Enum.reject(walls, fn
      %World.Wall{id: wall_id} -> wall_id == id
      _ -> false
    end)
  end

  defp without_used(walls, used) do
    Enum.reject(walls, fn
      %World.Wall{id: id} -> MapSet.member?(used, id)
      _ -> false
    end)
  end

  defp closest_point_on_infinite_line(point, a, direction) do
    projection = Geometry.dot(Geometry.sub(point, a), direction)
    Geometry.add(a, Geometry.scale(direction, projection))
  end

  defp perpendicular_component(vector, direction) do
    parallel = Geometry.scale(direction, Geometry.dot(vector, direction))
    Geometry.sub(vector, parallel)
  end

  defp line_direction(a, b) do
    case Geometry.normalize(Geometry.sub(b, a)) do
      {:ok, direction} -> {:ok, direction}
      {:error, :zero_vector} -> :error
    end
  end

  defp clamp(value, min, max), do: value |> max(min) |> min(max)
end
