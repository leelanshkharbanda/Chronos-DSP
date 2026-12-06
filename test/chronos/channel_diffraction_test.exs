defmodule Chronos.Channel.DiffractionTest do
  use ExUnit.Case, async: true

  alias Chronos.Channel.Diffraction
  alias Chronos.Channel.Physics
  alias Chronos.Geometry
  alias Chronos.Material
  alias Chronos.World

  @wall_id :blocking_wall
  @tx_pos {-1.0, 0.0, 0.0}
  @rx_pos {1.0, 0.0, 0.0}
  @zero_vel {0.0, 0.0, 0.0}

  test "a blocking wall yields one diffracted path around an edge" do
    tx = tx_node()
    rx = rx_node()
    wall = blocking_wall()

    assert [path] = Diffraction.paths(tx, rx, [wall], speed_of_light: 1.0)

    assert path.kind == :diffraction
    assert path.bounces == 0
    assert [_tx_pos, edge_point, _rx_pos] = path.points
    assert [{:diffraction, @wall_id, ^edge_point}] = path.interactions

    straight_length = Physics.path_length([@tx_pos, @rx_pos])
    diffracted_length = Physics.path_length(path.points)
    assert diffracted_length > straight_length
    assert path.delay_s == diffracted_length / 1.0
  end

  test "diffraction loss makes the gain lower than unobstructed free space" do
    [diffracted_path] = Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], [])

    straight_length = Physics.path_length([@tx_pos, @rx_pos])
    unobstructed_gain = Physics.free_space_gain(straight_length)

    assert diffracted_path.gain < unobstructed_gain

    assert diffracted_path.gain <
             Physics.free_space_gain(Physics.path_length(diffracted_path.points))
  end

  test "gain uses only the ITU knife-edge loss, never the material loss" do
    opts = [carrier_freq_hz: 2.4e9]
    wall = blocking_wall()

    [path] = Diffraction.paths(tx_node(), rx_node(), [wall], opts)
    [_tx_pos, edge_point, _rx_pos] = path.points

    height = 1.5
    distance_to_tx = Geometry.distance(@tx_pos, edge_point)
    distance_to_rx = Geometry.distance(edge_point, @rx_pos)
    wavelength = Physics.wavelength(opts)

    fresnel_parameter =
      height *
        :math.sqrt(2.0 / wavelength * (1.0 / distance_to_tx + 1.0 / distance_to_rx))

    # The square wall has four equal edges, so the finite-screen power sum is
    # J - 10 log10(4) (see finite_screen_loss_db/1).
    edge_loss_db = Diffraction.knife_edge_loss_db(fresnel_parameter)
    loss_db = Diffraction.finite_screen_loss_db(List.duplicate(edge_loss_db, 4))
    path_length = Physics.path_length(path.points)

    assert_in_delta path.gain, Physics.path_gain(path_length, loss_db, opts), 1.0e-12

    # The catalogue's diffraction loss is metadata for the deferred UTD model;
    # adding it here would double count the knife-edge loss.
    material_loss = loss_db + Material.diffraction_loss_db(wall)
    refute_in_delta path.gain, Physics.path_gain(path_length, material_loss, opts), 1.0e-9
  end

  test "diffraction_model :utd is opt-in and keeps the knife-edge geometry" do
    opts = [carrier_freq_hz: 2.4e9]
    [knife] = Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], opts)

    [utd] =
      Diffraction.paths(
        tx_node(),
        rx_node(),
        [blocking_wall()],
        opts ++ [diffraction_model: :utd]
      )

    assert utd.kind == :diffraction
    assert utd.points == knife.points
    assert utd.interactions == knife.interactions
    # The complex field lands in the existing path record: a different gain
    # and an extra phase on top of the delay phase, both finite and inside the
    # documented ranges.
    assert utd.gain != knife.gain
    assert utd.phase != knife.phase
    assert utd.gain > 0.0
    assert utd.phase >= -:math.pi() and utd.phase <= :math.pi()
  end

  test "the default diffraction model is bit-identical to explicit :knife_edge" do
    opts = [carrier_freq_hz: 2.4e9]

    assert Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], opts) ==
             Diffraction.paths(
               tx_node(),
               rx_node(),
               [blocking_wall()],
               opts ++ [diffraction_model: :knife_edge]
             )
  end

  test "UTD polarization and material options shape the path field" do
    opts = [carrier_freq_hz: 2.4e9, diffraction_model: :utd]
    [soft] = Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], opts)

    [hard] =
      Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], opts ++ [polarization: :hard])

    [absorbing] =
      Diffraction.paths(
        tx_node(),
        rx_node(),
        [blocking_wall()],
        opts ++ [relative_permittivity: 1.0, conductivity_s_per_m: 0.0]
      )

    [concrete] =
      Diffraction.paths(
        tx_node(),
        rx_node(),
        [blocking_wall()],
        opts ++ [relative_permittivity: 5.3, conductivity_s_per_m: 0.01]
      )

    [pec] =
      Diffraction.paths(
        tx_node(),
        rx_node(),
        [blocking_wall()],
        opts ++ [relative_permittivity: 1.0e6, conductivity_s_per_m: 0.0]
      )

    assert soft.gain != hard.gain
    assert soft.phase != hard.phase
    # More reflective faces produce a weaker diffracted field in this
    # geometry: absorbing > concrete > PEC in amplitude.
    assert absorbing.gain > concrete.gain
    assert concrete.gain > pec.gain
  end

  test "UTD keeps a finite path when the edge frame is degenerate" do
    opts = [carrier_freq_hz: 2.4e9, diffraction_model: :utd]

    # Same non-convex wall as the knife-edge degenerate-inward test: the
    # centroid lies on the line of the two vertical edges, so their inward
    # direction is degenerate and UTD falls back to the scalar amplitude.
    wall = %World.Wall{
      id: :degenerate_inward,
      vertices: [
        {0.0, -1.0, -1.0},
        {0.0, 1.0, -1.0},
        {0.0, 1.0, -0.5},
        {0.0, 3.0, -0.5},
        {0.0, 3.0, 0.5},
        {0.0, 1.0, 0.5},
        {0.0, 1.0, 1.0},
        {0.0, -1.0, 1.0}
      ],
      normal: {1.0, 0.0, 0.0}
    }

    assert [path] = Diffraction.paths(tx_node(), rx_node(), [wall], opts)
    assert is_float(path.gain)
    assert path.gain > 0.0
    assert is_float(path.phase)
  end

  test "the edges of one finite screen combine by power sum (P.526 §5.1)" do
    opts = [carrier_freq_hz: 2.4e9]
    # An equilateral triangle centred on the TX-RX line whose inradius is
    # chosen so every edge has Fresnel parameter v = 1.
    wall = unit_fresnel_triangle(opts)

    [path] = Diffraction.paths(tx_node(), rx_node(), [wall], opts)

    j1 = Diffraction.knife_edge_loss_db(1.0)
    expected = j1 - 10.0 * :math.log10(3.0)

    assert_in_delta path_loss_db(path, opts), expected, 1.0e-9

    # The identity is the documented convention: a power sum of three equal
    # edge amplitudes, not an arithmetic sum and not coherent addition.
    assert_in_delta Diffraction.finite_screen_loss_db([j1, j1, j1]), expected, 1.0e-12
    assert expected < j1
  end

  test "finite_screen_loss_db is a power sum with the documented identities" do
    for loss <- [
          Diffraction.knife_edge_loss_db(0.0),
          Diffraction.knife_edge_loss_db(2.0),
          3.5
        ],
        count <- [1, 2, 3, 4, 7] do
      assert_in_delta Diffraction.finite_screen_loss_db(List.duplicate(loss, count)),
                      loss - 10.0 * :math.log10(count),
                      1.0e-12
    end

    a = 6.0
    b = 12.0

    expected =
      -10.0 * :math.log10(:math.pow(10.0, -a / 10.0) + :math.pow(10.0, -b / 10.0))

    assert_in_delta Diffraction.finite_screen_loss_db([a, b]), expected, 1.0e-12

    assert Diffraction.finite_screen_loss_db([]) == 0.0
    assert Diffraction.finite_screen_loss_db([a]) == a
  end

  test "series walls add loss (Deygout), never the parallel power sum" do
    opts = [carrier_freq_hz: 2.4e9]
    wall_a = square_wall(:wall_a, -0.5)
    wall_b = square_wall(:wall_b, 0.5)

    [single] = Diffraction.paths(tx_node(), rx_node(), [wall_a], opts)
    [series] = Diffraction.paths(tx_node(), rx_node(), [wall_a, wall_b], opts)

    single_loss = path_loss_db(single, opts)
    series_loss = path_loss_db(series, opts)

    assert series_loss >= single_loss
    assert series_loss > single_loss

    # The §5.1 power sum applied across the two walls would *reduce* the loss
    # to single_loss - 10 log10(2); series obstacles must never do that.
    refute_in_delta series_loss, single_loss - 10.0 * :math.log10(2.0), 1.0e-9
  end

  test "each successive wall in a series adds its Deygout loss" do
    opts = [carrier_freq_hz: 2.4e9]

    walls = [
      square_wall(:wall_a, -0.75),
      square_wall(:wall_b, 0.0),
      square_wall(:wall_c, 0.75)
    ]

    [one] = Diffraction.paths(tx_node(), rx_node(), Enum.take(walls, 1), opts)
    [two] = Diffraction.paths(tx_node(), rx_node(), Enum.take(walls, 2), opts)
    [three] = Diffraction.paths(tx_node(), rx_node(), walls, opts)

    assert length(three.interactions) == 3
    assert path_loss_db(two, opts) > path_loss_db(one, opts)
    assert path_loss_db(three, opts) > path_loss_db(two, opts)
  end

  test "one interaction per contributing wall, in path order, deterministically" do
    opts = [carrier_freq_hz: 2.4e9]
    wall_a = square_wall(:wall_a, -0.5)
    wall_b = square_wall(:wall_b, 0.5)

    [path] = Diffraction.paths(tx_node(), rx_node(), [wall_b, wall_a], opts)

    assert [{:diffraction, :wall_a, edge_a}, {:diffraction, :wall_b, edge_b}] =
             path.interactions

    assert path.points == [@tx_pos, edge_a, edge_b, @rx_pos]

    # Input order does not matter: walls are processed in id order.
    assert Diffraction.paths(tx_node(), rx_node(), [wall_a, wall_b], opts) == [path]
    assert Diffraction.paths(tx_node(), rx_node(), [wall_b, wall_a], opts) == [path]
  end

  test "a wall across a diffracted leg joins the series path instead of invalidating it" do
    opts = [carrier_freq_hz: 2.4e9]
    wall = blocking_wall()

    # This wall crosses both legs of every edge of the wall at x = 0. Under
    # the old independent per-wall model that rejected the path; the series
    # model must instead diffract around both walls with more total loss.
    blocker = %World.Wall{
      id: :leg_blocker,
      vertices: [{-0.5, -2.0, -2.0}, {-0.5, 2.0, -2.0}, {-0.5, 2.0, 2.0}, {-0.5, -2.0, 2.0}],
      normal: {1.0, 0.0, 0.0},
      attenuation_db: 3.0
    }

    [wall_only] = Diffraction.paths(tx_node(), rx_node(), [wall], opts)
    [blocker_only] = Diffraction.paths(tx_node(), rx_node(), [blocker], opts)
    [combined] = Diffraction.paths(tx_node(), rx_node(), [wall, blocker], opts)

    assert [_, _] = combined.interactions
    assert path_loss_db(combined, opts) > path_loss_db(wall_only, opts)
    assert path_loss_db(combined, opts) > path_loss_db(blocker_only, opts)
  end

  test "a signed obstruction below the line yields focusing gain, not phantom loss" do
    opts = [carrier_freq_hz: 2.4e9]
    # The selected edge point is (0, -0.5, 0.1): 0.5 m below the TX-RX line.
    # The x offsets are chosen so d1 = d2 = 10 m exactly.
    x = :math.sqrt(99.74)
    tx = %World.Node{id: :tx, type: :tx, pos: {-x, 0.0, 0.0}, vel: @zero_vel}
    rx = %World.Node{id: :rx, type: :rx, pos: {x, 0.0, 0.0}, vel: @zero_vel}

    # Non-convex wall: a bar below the line plus a stem that contains the
    # line. The centroid is below the y = -0.5 edge, so that edge's inward
    # direction points away from the line and its signed height is -0.5.
    wall = %World.Wall{
      id: :below_los,
      vertices: [
        {0.0, 0.5, -0.1},
        {0.0, 0.5, 0.1},
        {0.0, -0.5, 0.1},
        {0.0, -0.5, 2.0},
        {0.0, -2.0, 2.0},
        {0.0, -2.0, -0.1},
        {0.0, -0.5, -0.1}
      ],
      normal: {1.0, 0.0, 0.0}
    }

    [path] = Diffraction.paths(tx, rx, [wall], opts)
    [_tx_pos, edge_point, _rx_pos] = path.points

    assert edge_point == {0.0, -0.5, 0.1}
    distance_to_tx = Geometry.distance(tx.pos, edge_point)
    distance_to_rx = Geometry.distance(edge_point, rx.pos)
    assert_in_delta distance_to_tx, 10.0, 1.0e-9
    assert_in_delta distance_to_rx, 10.0, 1.0e-9

    # Exact perpendicular distance from edge_point (0, -0.5, 0.1) to the TX-RX x-axis
    # is sqrt(0.5^2 + 0.1^2) = sqrt(0.26), signed negative (below the line).
    fresnel_parameter =
      -:math.sqrt(0.26) *
        :math.sqrt(
          2.0 / Physics.wavelength(opts) *
            (1.0 / distance_to_tx + 1.0 / distance_to_rx)
        )

    assert_in_delta fresnel_parameter, -0.9125, 1.0e-4

    # Exact Eq. 30: negative v is the focusing region, so this is a gain.
    edge_loss_db = Diffraction.knife_edge_loss_db(fresnel_parameter)
    assert_in_delta edge_loss_db, -0.6707, 1.0e-3
    assert edge_loss_db < 0.0

    loss_db = path_loss_db(path, opts)
    assert loss_db < 0.0
    # The power sum over all edges can only be at or below the best edge.
    assert loss_db <= edge_loss_db

    # The unsigned model would report ~13.28 dB of phantom loss.
    assert_in_delta Diffraction.knife_edge_loss_db(-fresnel_parameter), 13.2813, 1.0e-3

    assert_in_delta path.gain,
                    Physics.path_gain(Physics.path_length(path.points), loss_db, opts),
                    1.0e-12
  end

  test "an edge exactly on the line is kept at the grazing floor" do
    opts = [carrier_freq_hz: 2.4e9]
    # The direct line passes through the first triangle vertex, so two edges
    # have their closest point exactly on the line (h = 0). They must not be
    # skipped: grazing costs J(0) = 6.0206 dB.
    wall = %World.Wall{
      id: :grazing_wall,
      vertices: [{0.0, 0.0, 0.0}, {0.0, 1.0, -1.0}, {0.0, 1.0, 1.0}],
      normal: {1.0, 0.0, 0.0}
    }

    assert [path] = Diffraction.paths(tx_node(), rx_node(), [wall], opts)
    assert Enum.at(path.points, 1) == {0.0, 0.0, 0.0}

    j0 = Diffraction.knife_edge_loss_db(0.0)
    wavelength = Physics.wavelength(opts)
    # The third edge is 1 m above the line with d1 = d2 = sqrt(2) m.
    j1 =
      Diffraction.knife_edge_loss_db(1.0 * :math.sqrt(2.0 / wavelength * (2.0 / :math.sqrt(2.0))))

    expected = Diffraction.finite_screen_loss_db([j0, j0, j1])

    assert_in_delta path_loss_db(path, opts), expected, 1.0e-9
    assert expected < j0
  end

  test "non-convex step edge resolves its local inward normal instead of falling back to grazing" do
    opts = [carrier_freq_hz: 2.4e9]
    # The vertex centroid (y = 1, z = 0) lies on the line of the two step
    # edges at y = 1, but local inward-normal testing keeps the true positive
    # obstruction height on that edge instead of falling back to h = 0. The
    # closest outer edge at {0.0, 0.0, -1.0} wins.
    wall = %World.Wall{
      id: :non_convex_step,
      vertices: [
        {0.0, -1.0, -1.0},
        {0.0, 1.0, -1.0},
        {0.0, 1.0, -0.5},
        {0.0, 3.0, -0.5},
        {0.0, 3.0, 0.5},
        {0.0, 1.0, 0.5},
        {0.0, 1.0, 1.0},
        {0.0, -1.0, 1.0}
      ],
      normal: {1.0, 0.0, 0.0}
    }

    assert [path] = Diffraction.paths(tx_node(), rx_node(), [wall], opts)
    assert Enum.at(path.points, 1) == {0.0, 0.0, -1.0}
  end

  test "zero-length duplicate-vertex edges and near-TX subnormal edges do not beat outer edges or crash" do
    opts = [carrier_freq_hz: 2.4e9]

    dup_wall = %{
      blocking_wall()
      | id: :dup_wall,
        vertices: [{0.0, -1.5, -1.5} | blocking_wall().vertices]
    }

    assert [dup_path] = Diffraction.paths(tx_node(), rx_node(), [dup_wall], opts)
    [clean_path] = Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], opts)
    assert_in_delta dup_path.gain, clean_path.gain, 1.0e-12

    near_tx_wall = %World.Wall{
      id: :near_tx,
      vertices: [
        {-5.0, -1.0, 1.0e-200},
        {-5.0, 1.0, 1.0e-200},
        {-5.0, 1.0, 2.0},
        {-5.0, -1.0, 2.0}
      ],
      normal: {1.0, 0.0, 0.0}
    }

    assert is_list(Diffraction.paths(tx_node(), rx_node(), [near_tx_wall], opts))
  end

  test "oblique 45-degree wall uses perpendicular obstruction height without cos foreshortening" do
    opts = [carrier_freq_hz: 2.4e9]
    # 45-degree wall x + y = 0 with vertical edges z = ±0.5, x in [-2, 2].
    tilted = %World.Wall{
      id: :tilted_wall,
      vertices: [
        {-2.0, 2.0, -0.5},
        {2.0, -2.0, -0.5},
        {2.0, -2.0, 0.5},
        {-2.0, 2.0, 0.5}
      ],
      normal: {1.0, 1.0, 0.0}
    }

    assert [path] = Diffraction.paths(tx_node(), rx_node(), [tilted], opts)
    edge_point = Enum.at(path.points, 1)
    assert edge_point == {0.0, 0.0, -0.5}
    d1 = Geometry.distance(@tx_pos, edge_point)
    d2 = Geometry.distance(edge_point, @rx_pos)
    v = 0.5 * :math.sqrt(2.0 / Physics.wavelength(opts) * (1.0 / d1 + 1.0 / d2))
    # Finite-screen loss sums all four edges of the screen, bounded above by best edge.
    best_edge_loss = Diffraction.knife_edge_loss_db(v)
    assert path_loss_db(path, opts) <= best_edge_loss
  end

  test "finite_screen_loss_db avoids overflow on huge negatives and caps focusing gains" do
    assert Diffraction.finite_screen_loss_db([-2.0, -2.0]) == -2.0
    assert Diffraction.finite_screen_loss_db([-1.0e5, 5.0]) == -1.0e5
  end

  test "touching L-corner walls do not falsely occlude diffraction along their shared edge" do
    opts = [carrier_freq_hz: 2.4e9]
    # Vertical blocking screen at x = 0 with side wing at y = 1.5 touching the edge.
    front = square_wall(:front, 0.0)

    wing = %World.Wall{
      id: :wing,
      vertices: [
        {0.0, 1.5, -1.5},
        {2.0, 1.5, -1.5},
        {2.0, 1.5, 1.5},
        {0.0, 1.5, 1.5}
      ],
      normal: {0.0, 1.0, 0.0}
    }

    [solo] = Diffraction.paths(tx_node(), rx_node(), [front], opts)
    [with_wing] = Diffraction.paths(tx_node(), rx_node(), [front, wing], opts)
    assert with_wing.interactions == solo.interactions
    assert_in_delta with_wing.gain, solo.gain, 1.0e-12
  end

  test "ties on one wall break by polygon vertex order" do
    # Every edge of the square wall is equidistant from the line; the first
    # edge in vertex order wins deterministically.
    [path] = Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], [])
    assert Enum.at(path.points, 1) == {0.0, 0.0, -1.5}
  end

  test "no diffraction path is emitted when line of sight is clear" do
    wall = %World.Wall{
      id: :clear_wall,
      vertices: [{0.0, 2.0, -1.0}, {0.0, 3.0, -1.0}, {0.0, 3.0, 1.0}, {0.0, 2.0, 1.0}],
      normal: {1.0, 0.0, 0.0},
      attenuation_db: 3.0
    }

    assert Diffraction.paths(tx_node(), rx_node(), [wall], []) == []
  end

  test "diffraction can be disabled" do
    assert Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], diffraction: false) == []
  end

  test "loss grows with carrier frequency for the same geometry" do
    [low_path] =
      Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], carrier_freq_hz: 2.4e9)

    [high_path] =
      Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], carrier_freq_hz: 60.0e9)

    assert high_path.gain < low_path.gain
    assert high_path.points == low_path.points
  end

  test "repeated calls return identical paths" do
    walls = [square_wall(:wall_b, 0.5), square_wall(:wall_a, -0.5)]

    first = Diffraction.paths(tx_node(), rx_node(), walls, carrier_freq_hz: 2.4e9)
    second = Diffraction.paths(tx_node(), rx_node(), walls, carrier_freq_hz: 2.4e9)

    assert first == second
  end

  test "degenerate inputs return no paths without raising" do
    assert Diffraction.paths(tx_node(), rx_node(), [], []) == []

    same_position_tx = %World.Node{
      id: :tx,
      type: :tx,
      pos: @tx_pos,
      vel: @zero_vel
    }

    assert Diffraction.paths(same_position_tx, same_position_tx, [blocking_wall()], []) == []
  end

  test "a wall with fewer than three vertices is skipped" do
    wall = %World.Wall{
      id: :degenerate,
      vertices: [{0.0, -1.0, 0.0}, {0.0, 1.0, 0.0}],
      normal: {1.0, 0.0, 0.0},
      attenuation_db: 3.0
    }

    assert Diffraction.paths(tx_node(), rx_node(), [wall], []) == []
  end

  test "max_paths is a hard cap" do
    assert [path] = Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], max_paths: 1)
    assert path.kind == :diffraction
  end

  test "max_paths below 1 raises" do
    assert_raise ArgumentError, ~r/max_paths/, fn ->
      Diffraction.paths(tx_node(), rx_node(), [blocking_wall()], max_paths: 0)
    end
  end

  test "negative clearance is the focusing region, not a clamp" do
    # Exact P.526 Eq. 30 has no clamp: J(-1) is a gain, and J(-5) ripples
    # near 0 dB instead of being forced to exactly zero.
    assert_in_delta Diffraction.knife_edge_loss_db(-1.0), -1.0010, 1.0e-3
    assert_in_delta Diffraction.knife_edge_loss_db(-5.0), -0.2729, 1.0e-3
    refute Diffraction.knife_edge_loss_db(-1.0) == 0.0
  end

  test "exact knife edge loss matches the ITU-R P.526 Eq. 30 reference values" do
    # Canonical exact Fresnel-integral values, including negative-v focusing.
    assert_in_delta Diffraction.knife_edge_loss_db(0.0), 6.0206, 1.0e-3
    assert_in_delta Diffraction.knife_edge_loss_db(1.0), 13.8641, 1.0e-3
    assert_in_delta Diffraction.knife_edge_loss_db(2.0), 19.0910, 1.0e-3
    assert_in_delta Diffraction.knife_edge_loss_db(-1.0), -1.0010, 1.0e-3
    assert_in_delta Diffraction.knife_edge_loss_db(-1.2), -1.3661, 1.0e-3
  end

  test "Fresnel integrals match an independent composite Simpson reference" do
    # v in [0, 6] on a 0.1 grid against composite Simpson with a fine grid,
    # computed here rather than by the implementation under test.
    for step <- 0..60 do
      v = step / 10.0
      {c, s} = Diffraction.fresnel_integrals(v)
      {reference_c, reference_s} = simpson_fresnel(v)

      assert_in_delta c, reference_c, 3.0e-9
      assert_in_delta s, reference_s, 3.0e-9
    end
  end

  test "knife edge loss is finite for every finite input" do
    for v <- [0.0, 1.0e-300, -1.0e-300, 1.0e4, -1.0e4, 1.0e200, -1.0e200, 1.7e308, -1.7e308] do
      loss = Diffraction.knife_edge_loss_db(v)
      assert is_float(loss)
      # NaN is the only float that is not equal to itself.
      assert loss == loss
    end
  end

  defp tx_node do
    %World.Node{id: :tx, type: :tx, pos: @tx_pos, vel: @zero_vel}
  end

  defp rx_node do
    %World.Node{id: :rx, type: :rx, pos: @rx_pos, vel: @zero_vel}
  end

  defp blocking_wall do
    %World.Wall{
      id: @wall_id,
      vertices: [
        {0.0, -1.5, -1.5},
        {0.0, 1.5, -1.5},
        {0.0, 1.5, 1.5},
        {0.0, -1.5, 1.5}
      ],
      normal: {1.0, 0.0, 0.0},
      attenuation_db: 3.0
    }
  end

  defp square_wall(id, x) do
    %World.Wall{
      id: id,
      vertices: [
        {x, -1.5, -1.5},
        {x, 1.5, -1.5},
        {x, 1.5, 1.5},
        {x, -1.5, 1.5}
      ],
      normal: {1.0, 0.0, 0.0}
    }
  end

  # Equilateral triangle centred on the TX-RX line whose three edges all have
  # Fresnel parameter v = 1. With d1 = d2 = sqrt(1 + r^2) for inradius r,
  # v^2 = 4 r^2 / (lambda * sqrt(1 + r^2)), which gives
  # 16 r^4 - lambda^2 r^2 - lambda^2 = 0.
  defp unit_fresnel_triangle(opts) do
    lambda = Physics.wavelength(opts)
    lambda_squared = lambda * lambda

    inradius_squared =
      (lambda_squared +
         :math.sqrt(lambda_squared * lambda_squared + 64.0 * lambda_squared)) / 32.0

    inradius = :math.sqrt(inradius_squared)
    circumradius = 2.0 * inradius

    vertices =
      for degrees <- [90.0, 210.0, 330.0] do
        angle = degrees * :math.pi() / 180.0
        {0.0, circumradius * :math.cos(angle), circumradius * :math.sin(angle)}
      end

    %World.Wall{id: :finite_screen, vertices: vertices, normal: {1.0, 0.0, 0.0}}
  end

  # Total diffraction loss of a path, recovered from its gain: the gain is the
  # free-space amplitude times 10^(-loss/20) (default global gain and tx power).
  defp path_loss_db(path, opts) do
    free_space = Physics.free_space_gain(Physics.path_length(path.points), opts)
    -20.0 * :math.log10(path.gain / free_space)
  end

  # Composite Simpson reference for C(v) and S(v), independent of the
  # implementation under test.
  defp simpson_fresnel(v, intervals \\ 20_000) do
    if v == 0.0 do
      {0.0, 0.0}
    else
      {sign, magnitude} = if v < 0.0, do: {-1.0, -v}, else: {1.0, v}
      h = magnitude / intervals

      {sum_c, sum_s} =
        Enum.reduce(0..intervals, {0.0, 0.0}, fn k, {sum_c, sum_s} ->
          t = k * h
          weight = if k == 0 or k == intervals, do: 1, else: if(rem(k, 2) == 1, do: 4, else: 2)
          argument = 0.5 * :math.pi() * t * t

          {sum_c + weight * :math.cos(argument), sum_s + weight * :math.sin(argument)}
        end)

      factor = sign * h / 3.0
      {factor * sum_c, factor * sum_s}
    end
  end
end
