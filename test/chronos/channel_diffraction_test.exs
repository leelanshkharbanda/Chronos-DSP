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

    path_length = Physics.path_length(path.points)
    loss_db = Diffraction.knife_edge_loss_db(fresnel_parameter)

    assert_in_delta path.gain, Physics.path_gain(path_length, loss_db, opts), 1.0e-12

    # The catalogue's diffraction loss is metadata for the deferred UTD model;
    # adding it here would double count the knife-edge loss.
    material_loss = loss_db + Material.diffraction_loss_db(wall)
    refute_in_delta path.gain, Physics.path_gain(path_length, material_loss, opts), 1.0e-9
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
    loss_db = Diffraction.knife_edge_loss_db(fresnel_parameter)
    assert_in_delta loss_db, -0.6707, 1.0e-3
    assert loss_db < 0.0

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

    assert_in_delta path.gain,
                    Physics.path_gain(
                      Physics.path_length(path.points),
                      Diffraction.knife_edge_loss_db(0.0),
                      opts
                    ),
                    1.0e-12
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
    expected_gain = Physics.path_gain(d1 + d2, Diffraction.knife_edge_loss_db(v), opts)
    assert_in_delta path.gain, expected_gain, 1.0e-12
  end

  test "blocking walls are independent paths, never a combined one, with no material loss" do
    opts = [carrier_freq_hz: 2.4e9]

    # Both walls touch the origin corner of the same plane, so the direct path
    # crosses both without either wall blocking the other's legs.
    wall_a = %World.Wall{
      id: :wall_a,
      vertices: [{0.0, 0.0, 0.0}, {0.0, 1.0, 0.0}, {0.0, 1.0, 1.0}, {0.0, 0.0, 1.0}],
      normal: {1.0, 0.0, 0.0}
    }

    wall_b = %World.Wall{
      id: :wall_b,
      vertices: [{0.0, 0.0, 0.0}, {0.0, -1.0, 0.0}, {0.0, -1.0, -1.0}, {0.0, 0.0, -1.0}],
      normal: {1.0, 0.0, 0.0}
    }

    # Input order is reversed: walls are still processed in id order.
    paths = Diffraction.paths(tx_node(), rx_node(), [wall_b, wall_a], opts)

    # One path per wall -- not one combined path and not a parallel power sum,
    # which would apply P.526 §5.1 across successive obstacles.
    assert length(paths) == 2
    assert Enum.map(paths, fn path -> elem(hd(path.interactions), 1) end) == [:wall_a, :wall_b]

    walls = %{wall_a: wall_a, wall_b: wall_b}

    for path <- paths do
      wall_id = elem(hd(path.interactions), 1)
      loss_db = Diffraction.knife_edge_loss_db(0.0)
      path_length = Physics.path_length(path.points)

      assert_in_delta path.gain, Physics.path_gain(path_length, loss_db, opts), 1.0e-12

      material_loss = loss_db + Material.diffraction_loss_db(Map.fetch!(walls, wall_id))

      refute_in_delta path.gain, Physics.path_gain(path_length, material_loss, opts), 1.0e-9
    end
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

  test "a diffracted path is rejected when another wall blocks both legs" do
    blocker = %World.Wall{
      id: :leg_blocker,
      vertices: [{-0.5, -2.0, -2.0}, {-0.5, 2.0, -2.0}, {-0.5, 2.0, 2.0}, {-0.5, -2.0, 2.0}],
      normal: {1.0, 0.0, 0.0},
      attenuation_db: 3.0
    }

    assert Diffraction.paths(tx_node(), rx_node(), [blocking_wall(), blocker], []) == []
  end

  test "repeated calls return identical paths" do
    walls = [blocking_wall()]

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
