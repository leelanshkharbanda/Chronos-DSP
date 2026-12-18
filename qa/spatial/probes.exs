# mix run qa/spatial/probes.exs > /tmp/chronos-spatial-probes.json
alias Chronos.{DSP, RunState, SimFrame, SpatialProbe, World}

tx = %World.Node{id: :tx_west, type: :tx, pos: {-2.0, -0.5, 0.65}, vel: {0.0, 0.0, 0.0}}
east = %{tx | id: :tx_east, pos: {0.7, 1.15, 0.3}}
rx = %{tx | id: :rx, type: :rx, pos: {1.3, 1.1, 0.0}}
world = World.new() |> World.add_node(tx) |> World.add_node(rx)
bounds = %{min: {-3.0, -3.0}, max: {4.0, 3.0}}
opts = RunState.render_opts(RunState.new()) |> Keyword.merge(tick: 7, bounds: bounds)

wall = %World.Wall{
  id: :wall,
  vertices: [{0.0, -1.6, -0.4}, {0.0, 0.4, -0.4}, {0.0, 0.4, 1.0}, {0.0, -1.6, 1.0}],
  normal: {1.0, 0.0, 0.0}
}

elevated = %{wall | vertices: Enum.map(wall.vertices, fn {x, y, z} -> {x, y, z + 1.2} end)}
with_wall = World.add_wall(world, wall)
open_dual = World.add_node(world, east)
wall_dual = World.add_node(with_wall, east)

examples = [
  {"free-space", world, [2.0, -0.5, 0.0], nil, opts},
  {"through-concrete", with_wall, [2.0, -0.5, 0.0], nil, opts},
  {"under-elevated-wall", World.add_wall(world, elevated), [2.0, -0.5, 0.0], nil, opts},
  {"above-partial-wall", with_wall, [1.5, -0.5, 1.5], nil, opts},
  {"clear-beside-wall", with_wall, [2.0, 2.0, 0.0], nil, opts},
  {"independent-serving-not-strongest", wall_dual, [1.35, 1.15, 0.0], "independent", opts},
  {"synchronized-shared", open_dual, [1.35, 1.15, 0.0], "synchronized_shared", opts},
  {"relative-independent-no-noise", open_dual, [1.35, 1.15, 0.0], "independent",
   Keyword.merge(opts, link_budget: :physical, noise_power: 0.0)}
]

if !DSP.nif_loaded?(), do: raise("An actual native build is required for this evidence")

rows =
  for {id, world, point, mode, opts} <- examples do
    {:ok, policy} =
      if mode, do: SpatialProbe.studio_policy(world, mode, "tx_west", opts), else: {:ok, nil}

    frame =
      world
      |> SimFrame.from_world(opts)
      |> Map.merge(%{
        spatial_source_policy: policy,
        spatial_receiver_id: "rx",
        spatial_noise_power: Keyword.fetch!(opts, :noise_power)
      })
      |> Map.take([
        :bounds,
        :nodes,
        :walls,
        :metrics,
        :spatial_source_policy,
        :spatial_receiver_id,
        :spatial_noise_power
      ])

    {:ok, native} = SpatialProbe.render(world, :rx, point, policy, opts)
    Application.put_env(:chronos, :nif_loaded_override, false)
    {:ok, reference} = SpatialProbe.render(world, :rx, point, policy, opts)
    Application.delete_env(:chronos, :nif_loaded_override)

    %{id: id, point_m: point, frame: frame, native: native, reference: reference}
  end

File.write!(System.fetch_env!("SPATIAL_EVIDENCE_JSON"), Jason.encode!(rows) <> "\n")
