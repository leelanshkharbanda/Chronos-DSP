defmodule Chronos.Scenario do
  @moduledoc """
  Built-in demo scenes and their kinematics.

  A scenario owns both a world and an optional per-tick update. The dashboard
  uses `:orbit` by default: a receiver circles a transmitter in front of two
  planar walls, so line-of-sight, reflections, path loss and Doppler all change
  over time. `:open_field` uses the same motion without walls.
  `:statistical_tdl` uses the same motion with the ITU-R M.1225 statistical TDL
  channel (Indoor A) instead of geometric multipath; its delay scaling is
  illustrative, not a calibration.
  """

  alias Chronos.Timestep
  alias Chronos.World

  # The receiver orbits on an ellipse in front of the transmitter. The walls sit
  # behind the transmitter (lower-left) so they add reflections without ever
  # cutting the receiver off from every path.
  @orbit_center {2.4, 0.0}
  @orbit_rx 1.6
  @orbit_ry 1.8
  # Slow angular rate: at 0.1 s/tick the receiver moves ~2 mm per tick, so
  # consecutive frames stay in the same multipath geometry. The earlier
  # 0.55 rad/s swept the geometry fast enough that first-paint BER jumped
  # between clean and fully scrambled frames.
  @orbit_omega 0.02
  @orbit_phase 0.0
  # Showcase scenarios reuse the orbit angular rate/phase with their own
  # ellipse; each stays inside @default_bounds for its whole revolution.
  @corridor_center {2.15, 1.3}
  @corridor_rx 1.15
  @corridor_ry 1.15
  @office_glass_center {2.0, 0.6}
  @office_glass_rx 1.5
  @office_glass_ry 1.7
  @urban_canyon_center {1.1, 0.0}
  @urban_canyon_rx 1.8
  @urban_canyon_ry 0.85
  @warehouse_center {1.2, 0.0}
  @warehouse_rx 1.6
  @warehouse_ry 1.5
  # Absolute-mode receiver noise terms for the first-paint operating point:
  # a 100 MHz noise bandwidth at a 40 dB noise figure puts the thermal floor
  # at -54 dBm, roughly 10 dB below the orbit receiver's ~-43 dBm, so BER
  # lands in a readable band instead of pinned at zero. Illustrative
  # instrument settings, not a receiver specification.
  @absolute_noise_figure_db 40.0
  @absolute_bandwidth_hz 100_000_000.0
  @default_bounds %{min: {-3.0, -3.0}, max: {4.4, 3.0}}
  # The one M.1225 profile the statistical scenario exposes (#65). The profile
  # catalogue lives in Chronos.Channel.StatisticalTDL.
  @statistical_profile :indoor_a

  @scenarios [
    %{
      id: "orbit",
      name: "Orbit + corner walls",
      description: "A receiver orbits in front of two reflective walls.",
      cue: "Receiver orbits behind two walls; watch reflected paths shift BER and Doppler."
    },
    %{
      id: "open_field",
      name: "Open field",
      description: "Line-of-sight only; useful as a clean baseline.",
      cue: "Unobstructed line of sight; distance alone sets free-space path loss."
    },
    %{
      id: "statistical_tdl",
      name: "Statistical TDL (Indoor A)",
      description:
        "ITU-R M.1225 statistical tapped-delay-line channel; delay scaling is illustrative, not a calibration.",
      cue: "ITU-R M.1225 Indoor A tapped delay line; raise sample rate to resolve taps."
    },
    %{
      id: "corridor",
      name: "L-corridor",
      description: "Concrete L-corridor with corner occlusion and hallway reflections.",
      cue: "Receiver orbits the corridor corner; watch line of sight break behind the divider."
    },
    %{
      id: "office_glass",
      name: "Glass partition",
      description:
        "Glass partition vs concrete pillar contrasting transmission loss and RF shadow zones.",
      cue: "Receiver crosses the glass shadow; compare the concrete pillar's deeper fade."
    },
    %{
      id: "urban_canyon",
      name: "Urban canyon",
      description:
        "Parallel reinforced-concrete and brick street facades creating strong canyon reflections.",
      cue:
        "Receiver travels down the street canyon; watch multipath reflections and delay spread spike behind building corners."
    },
    %{
      id: "warehouse",
      name: "Metal warehouse",
      description:
        "Metallic racking aisles (40 dB blocking) causing sharp LOS-to-NLOS shadow cliffs.",
      cue:
        "Receiver rounds a metal racking aisle (40 dB transmission loss per rack); watch direct transmission vanish while reflections and diffraction carry the link."
    }
  ]

  @type id :: String.t()

  @doc "Returns the scenario catalogue used by the UI."
  @spec list() :: [%{id: id(), name: String.t(), description: String.t(), cue: String.t()}]
  def list, do: @scenarios

  @doc "Returns the observation cue for a scenario id."
  @spec cue(id() | atom()) :: String.t()
  def cue(id) do
    Enum.find_value(@scenarios, fn scenario ->
      if scenario.id == normalize(id), do: scenario.cue
    end) || ""
  end

  @doc "Returns the default scenario id."
  @spec default_id() :: id()
  def default_id, do: "orbit"

  @doc "Returns all valid scenario ids."
  @spec ids() :: [id()]
  def ids, do: Enum.map(@scenarios, & &1.id)

  @doc "The M.1225 profile used by the `statistical_tdl` scenario."
  @spec statistical_profile() :: atom()
  def statistical_profile, do: @statistical_profile

  @doc """
  The absolute-mode receiver noise terms the default surfaces render with.

  The `orbit` scenario is the first paint, so its noise figure and noise
  bandwidth are part of its tuning: callers merge these under any explicit
  `:noise_figure_db` / `:bandwidth_hz` option, so an explicit request (the
  JSON API, a test) still wins.
  """
  @spec absolute_noise_opts() :: keyword()
  def absolute_noise_opts do
    [noise_figure_db: @absolute_noise_figure_db, bandwidth_hz: @absolute_bandwidth_hz]
  end

  @doc """
  Returns the channel options a scenario implies.

  `statistical_tdl` selects the statistical TDL channel with
  `statistical_profile/0`; every other scenario keeps the geometric default
  (an empty option list). Callers append render options such as
  `:delay_scale`, which is validated by `Chronos.Channel.StatisticalTDL`.
  """
  @spec channel_opts(id() | atom()) :: keyword()
  def channel_opts(id) do
    if normalize(id) == "statistical_tdl" do
      [channel_model: {:statistical, @statistical_profile}]
    else
      []
    end
  end

  @doc "Returns a human-readable scenario name."
  @spec name(id()) :: String.t()
  def name(id) do
    Enum.find_value(@scenarios, fn scenario ->
      if scenario.id == normalize(id), do: scenario.name
    end) || normalize(id)
  end

  @doc "Builds a fresh world for the given scenario."
  @spec world(id() | atom()) :: World.t()
  def world(id \\ default_id())

  def world("orbit"), do: base_world() |> add_orbit_walls()
  def world("open_field"), do: base_world()
  def world("statistical_tdl"), do: base_world()

  def world("corridor"),
    do: showcase_world({-1.8, 0.0, 0.0}, corridor_ellipse()) |> add_corridor_walls()

  def world("office_glass"),
    do: showcase_world({-2.2, 0.0, 0.0}, office_glass_ellipse()) |> add_office_glass_walls()

  def world("urban_canyon"),
    do:
      showcase_world({-2.0, -0.2, 0.0}, urban_canyon_ellipse())
      |> add_urban_canyon_walls()

  def world("warehouse"),
    do: showcase_world({-2.1, 1.5, 0.0}, warehouse_ellipse()) |> add_warehouse_walls()

  def world(other) when is_atom(other), do: world(Atom.to_string(other))
  def world(_other), do: world(default_id())

  @doc "Returns the fixed viewport bounds for a scenario."
  @spec bounds(id() | atom()) :: Chronos.Scene.bounds()
  def bounds(_id \\ default_id()), do: @default_bounds

  @doc "Advances a world by one fixed tick. A nil scenario uses linear motion."
  @spec advance_tick(World.t(), id() | atom() | nil) :: World.t()
  def advance_tick(%World{} = world, nil), do: World.step(world, Timestep.dt_seconds())
  def advance_tick(%World{} = world, scenario), do: step(world, scenario, Timestep.dt_seconds())

  @doc "Advances by repeated fixed ticks, with the same trajectory as a live session."
  @spec advance_ticks(World.t(), id() | atom() | nil, non_neg_integer()) :: World.t()
  def advance_ticks(%World{} = world, _scenario, 0), do: world

  def advance_ticks(%World{} = world, scenario, count) when is_integer(count) and count > 0 do
    world |> advance_tick(scenario) |> advance_ticks(scenario, count - 1)
  end

  @doc """
  Advances a scenario by `dt` seconds.

  Unknown/custom scenarios fall back to `Chronos.World.step/2`, which applies
  each node's velocity linearly.
  """
  @spec step(World.t(), id() | atom(), float()) :: World.t()
  def step(%World{} = world, id, dt) when is_number(dt) and dt >= 0.0 do
    case normalize(id) do
      "orbit" -> step_orbit(world, dt)
      "open_field" -> step_orbit(world, dt)
      "statistical_tdl" -> step_orbit(world, dt)
      "corridor" -> step_ellipse(world, dt, corridor_ellipse())
      "office_glass" -> step_ellipse(world, dt, office_glass_ellipse())
      "urban_canyon" -> step_ellipse(world, dt, urban_canyon_ellipse())
      "warehouse" -> step_ellipse(world, dt, warehouse_ellipse())
      _other -> World.step(world, dt)
    end
  end

  defp step_orbit(%World{} = world, dt) do
    time_s = world.time_s + dt
    angle = @orbit_phase + time_s * @orbit_omega

    z =
      case World.node(world, :rx1) do
        %World.Node{pos: {_x, _y, z}} -> z
        _ -> 0.0
      end

    case World.move_node(world, :rx1, orbit_position(angle, z), orbit_velocity(angle)) do
      {:ok, moved} -> %{moved | time_s: time_s}
      {:error, :unknown_node} -> World.step(world, dt)
    end
  end

  defp base_world do
    angle = @orbit_phase

    World.new()
    |> World.add_node(%World.Node{
      id: :tx1,
      type: :tx,
      pos: {0.0, 0.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
    |> World.add_node(%World.Node{
      id: :rx1,
      type: :rx,
      pos: orbit_position(angle),
      vel: orbit_velocity(angle)
    })
  end

  defp corridor_ellipse, do: {@corridor_center, @corridor_rx, @corridor_ry}
  defp office_glass_ellipse, do: {@office_glass_center, @office_glass_rx, @office_glass_ry}

  @doc "Returns the receiver ellipse (`{center, rx, ry}`) for the `urban_canyon` scenario."
  @spec urban_canyon_ellipse() :: {{float(), float()}, float(), float()}
  def urban_canyon_ellipse, do: {@urban_canyon_center, @urban_canyon_rx, @urban_canyon_ry}

  @doc "Returns the receiver ellipse (`{center, rx, ry}`) for the `warehouse` scenario."
  @spec warehouse_ellipse() :: {{float(), float()}, float(), float()}
  def warehouse_ellipse, do: {@warehouse_center, @warehouse_rx, @warehouse_ry}

  # Same ellipse kinematics as the orbit receiver, parameterised per scenario;
  # step_orbit/2 above is the orbit special case and stays untouched.
  defp step_ellipse(%World{} = world, dt, {{cx, cy}, rx, ry}) do
    time_s = world.time_s + dt
    angle = @orbit_phase + time_s * @orbit_omega

    z =
      case World.node(world, :rx1) do
        %World.Node{pos: {_x, _y, z}} -> z
        _ -> 0.0
      end

    pos = {cx + rx * :math.cos(angle), cy + ry * :math.sin(angle), z}

    vel =
      {-rx * @orbit_omega * :math.sin(angle), ry * @orbit_omega * :math.cos(angle), 0.0}

    case World.move_node(world, :rx1, pos, vel) do
      {:ok, moved} -> %{moved | time_s: time_s}
      {:error, :unknown_node} -> World.step(world, dt)
    end
  end

  # Showcase worlds mirror base_world/0 but with the scenario's own
  # transmitter spot and receiver ellipse (phase 0, same angular rate).
  defp showcase_world(tx_pos, {{cx, cy}, rx, ry}) do
    angle = @orbit_phase

    World.new()
    |> World.add_node(%World.Node{id: :tx1, type: :tx, pos: tx_pos, vel: {0.0, 0.0, 0.0}})
    |> World.add_node(%World.Node{
      id: :rx1,
      type: :rx,
      pos: {cx + rx * :math.cos(angle), cy + ry * :math.sin(angle), 0.0},
      vel: {-rx * @orbit_omega * :math.sin(angle), ry * @orbit_omega * :math.cos(angle), 0.0}
    })
  end

  defp add_corridor_walls(world) do
    world
    |> World.add_wall(%World.Wall{
      id: :corridor_divider,
      vertices: [{0.9, 0.6, 0.0}, {0.9, 2.8, 0.0}, {0.9, 2.8, 2.4}, {0.9, 0.6, 2.4}],
      normal: {1.0, 0.0, 0.0},
      material: :concrete
    })
    |> World.add_wall(%World.Wall{
      id: :corridor_north,
      vertices: [{-2.8, 0.6, 0.0}, {0.9, 0.6, 0.0}, {0.9, 0.6, 2.4}, {-2.8, 0.6, 2.4}],
      normal: {0.0, 1.0, 0.0},
      material: :concrete
    })
    |> World.add_wall(%World.Wall{
      id: :corridor_east,
      vertices: [{3.4, 0.6, 0.0}, {3.4, 2.8, 0.0}, {3.4, 2.8, 2.4}, {3.4, 0.6, 2.4}],
      normal: {1.0, 0.0, 0.0},
      material: :concrete
    })
  end

  defp add_office_glass_walls(world) do
    world
    |> World.add_wall(%World.Wall{
      id: :glass_wall,
      vertices: [{0.2, -2.0, 0.0}, {0.2, 1.2, 0.0}, {0.2, 1.2, 2.4}, {0.2, -2.0, 2.4}],
      normal: {1.0, 0.0, 0.0},
      material: :glass
    })
    |> World.add_wall(%World.Wall{
      id: :concrete_pillar,
      vertices: [{1.2, 1.2, 0.0}, {1.2, 2.7, 0.0}, {1.2, 2.7, 2.4}, {1.2, 1.2, 2.4}],
      normal: {1.0, 0.0, 0.0},
      material: :concrete
    })
  end

  defp add_urban_canyon_walls(world) do
    world
    |> World.add_wall(%World.Wall{
      id: :urban_canyon_north,
      vertices: [{-2.2, 1.4, -1.0}, {3.4, 1.4, -1.0}, {3.4, 1.4, 2.2}, {-2.2, 1.4, 2.2}],
      normal: {0.0, 1.0, 0.0},
      material: :reinforced_concrete
    })
    |> World.add_wall(%World.Wall{
      id: :urban_canyon_south,
      vertices: [{-2.2, -1.4, -1.0}, {3.4, -1.4, -1.0}, {3.4, -1.4, 2.2}, {-2.2, -1.4, 2.2}],
      normal: {0.0, 1.0, 0.0},
      material: :brick
    })
    |> World.add_wall(%World.Wall{
      id: :urban_canyon_corner,
      vertices: [{0.2, -1.4, -1.0}, {0.2, -0.3, -1.0}, {0.2, -0.3, 2.2}, {0.2, -1.4, 2.2}],
      normal: {1.0, 0.0, 0.0},
      material: :reinforced_concrete
    })
  end

  defp add_warehouse_walls(world) do
    world
    |> World.add_wall(%World.Wall{
      id: :warehouse_aisle_west,
      vertices: [{-0.6, -1.8, -1.0}, {-0.6, 0.6, -1.0}, {-0.6, 0.6, 1.8}, {-0.6, -1.8, 1.8}],
      normal: {1.0, 0.0, 0.0},
      material: :metal
    })
    |> World.add_wall(%World.Wall{
      id: :warehouse_aisle_east,
      vertices: [{1.1, -0.4, -1.0}, {1.1, 1.9, -1.0}, {1.1, 1.9, 1.8}, {1.1, -0.4, 1.8}],
      normal: {1.0, 0.0, 0.0},
      material: :metal
    })
    |> World.add_wall(%World.Wall{
      id: :warehouse_partition,
      vertices: [{2.8, -1.8, -1.0}, {2.8, 0.2, -1.0}, {2.8, 0.2, 1.8}, {2.8, -1.8, 1.8}],
      normal: {1.0, 0.0, 0.0},
      material: :drywall
    })
  end

  defp add_orbit_walls(world) do
    world
    |> World.add_wall(%World.Wall{
      id: :wall_x,
      vertices: [
        {-1.2, -2.6, -1.0},
        {-1.2, 2.6, -1.0},
        {-1.2, 2.6, 1.0},
        {-1.2, -2.6, 1.0}
      ],
      normal: {1.0, 0.0, 0.0},
      material: :brick
    })
    |> World.add_wall(%World.Wall{
      id: :wall_y,
      vertices: [
        {-2.6, -1.2, -1.0},
        {1.0, -1.2, -1.0},
        {1.0, -1.2, 1.0},
        {-2.6, -1.2, 1.0}
      ],
      normal: {0.0, 1.0, 0.0},
      material: :concrete
    })
  end

  defp orbit_position(angle, z \\ 0.0) do
    {cx, cy} = @orbit_center
    {cx + @orbit_rx * :math.cos(angle), cy + @orbit_ry * :math.sin(angle), z}
  end

  defp orbit_velocity(angle) do
    {
      -@orbit_rx * @orbit_omega * :math.sin(angle),
      @orbit_ry * @orbit_omega * :math.cos(angle),
      0.0
    }
  end

  defp normalize(id) when is_atom(id), do: Atom.to_string(id)
  defp normalize(id) when is_binary(id), do: id
  defp normalize(id), do: to_string(id)
end
