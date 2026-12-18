# CHRONOS_CREATE_WORKLOADS_DIR=examples/projects/workloads CHRONOS_HEADLESS=1 MIX_ENV=test mix run --no-start scripts/make_workload_projects.exs
alias Chronos.{Project, RunState, SimServer, World}
alias Chronos.World.{Node, Wall}

Application.load(:chronos)
Application.ensure_all_started(:telemetry)
target = System.fetch_env!("CHRONOS_CREATE_WORKLOADS_DIR")
File.mkdir_p!(target)

# One bounded 10 m x 10 m teaching floor, not field or customer geometry.
partitions =
  for {x, col} <- Enum.with_index([-3.0, -1.0, 1.0, 3.0], 1),
      {y, row} <- Enum.with_index([-3.5, -1.5, 0.5, 2.5], 1) do
    {x, y} = {x + (row - 1) * 0.17, y + rem(col, 2) * 0.42}

    {
      "partition-#{col}-#{row}",
      {x, y},
      {x + if(rem(row, 2) == 0, do: 0.0, else: 1.0), y + 1.2},
      if(rem(col + row, 3) == 0, do: :glass, else: :drywall)
    }
  end

walls =
  partitions ++
    [
      {"core-north", {-4.0, 4.0}, {4.0, 4.0}, :concrete},
      {"core-south", {-4.0, -4.0}, {4.0, -4.0}, :concrete},
      {"core-east", {4.0, -4.0}, {4.0, 4.0}, :concrete},
      {"core-west", {-4.0, -4.0}, {-4.0, 4.0}, :concrete}
    ]

tx = {"tx1", :tx, {-4.5, -1.0, 1.4}, {0.0, 0.0, 0.0}}
rx = {"rx1", :rx, {3.8, 1.8, 0.9}, {-0.035, 0.038, 0.0}}

additional = [
  {"tx2", :tx, {2.8, -3.1, 1.7}, {0.0, 0.0, 0.0}},
  {"rx2", :rx, {-2.3, 0.8, 0.9}, {0.0, 0.0, 0.0}},
  {"rx3", :rx, {0.8, -3.2, 1.1}, {0.0, 0.0, 0.0}},
  {"rx4", :rx, {1.3, 3.4, 1.4}, {0.0, 0.0, 0.0}}
]

for {id, nodes, walls} <- [
      {"tiny-open", [tx, rx], []},
      {"dense-wall", [tx, rx], walls},
      {"multi-receiver", [tx, rx | additional], Enum.take_every(walls, 2)}
    ] do
  world =
    Enum.reduce(nodes, %{World.new() | time_s: 0.7}, fn {id, kind, pos, vel}, world ->
      World.add_node(world, %Node{id: id, type: kind, pos: pos, vel: vel})
    end)

  world =
    Enum.reduce(walls, world, fn {id, {x1, y1}, {x2, y2}, material}, world ->
      nx = y2 - y1
      ny = x1 - x2
      length = :math.sqrt(nx * nx + ny * ny)

      World.add_wall(world, %Wall{
        id: id,
        vertices: [{x1, y1, 0.0}, {x1, y1, 2.5}, {x2, y2, 2.5}, {x2, y2, 0.0}],
        normal: {-nx / length, -ny / length, 0.0},
        material: material
      })
    end)

  {:ok, settings} =
    RunState.resolve_settings(%{
      "scenario" => "open_field",
      "tick" => 7,
      "seed" => 271,
      "sample_rate" => 10_000_000,
      "max_bounces" => 2
    })

  {:ok, sim} = SimServer.start_link(RunState.session_opts(%{settings | world: world}))
  {:ok, baseline} = Project.capture(sim, "baseline", "rx1")
  Project.close_session(sim)

  batch_world =
    if id == "dense-wall" do
      walls = world.walls |> Enum.sort_by(&elem(&1, 0)) |> Enum.take(12) |> Map.new()
      %{world | walls: walls}
    else
      world
    end

  batch = %{settings | world: batch_world, max_bounces: 1}
  {:ok, sim} = SimServer.start_link(RunState.session_opts(batch))
  {:ok, variant} = Project.capture(sim, "bounded-sweep", "rx1")
  {:ok, project} = Project.new(baseline, [variant], "baseline")
  {:ok, json} = Project.encode(project)
  Project.close_session(sim)
  File.write!(Path.join(target, "#{id}.chronos.json"), String.trim_trailing(json, "\n") <> "\n")
end
