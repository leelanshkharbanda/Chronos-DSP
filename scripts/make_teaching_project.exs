# CHRONOS_HEADLESS=1 MIX_ENV=test mix run --no-start scripts/make_teaching_project.exs
alias Chronos.{DSP, Project, RunState, SimServer, World}

Application.load(:chronos)
Application.ensure_all_started(:telemetry)

if not DSP.nif_loaded?(), do: raise("Build the native DSP before recording the teaching fixtures")

tx = %World.Node{id: "tx", type: :tx, pos: {-2.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
rx = %World.Node{id: "rx", type: :rx, pos: {2.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}

world = fn receiver, wall ->
  world = %{World.new() | time_s: 0.7} |> World.add_node(tx) |> World.add_node(receiver)
  if wall, do: World.add_wall(world, wall), else: world
end

concrete = %World.Wall{
  id: "wall",
  vertices: [{0.0, -1.0, -0.5}, {0.0, 1.0, -0.5}, {0.0, 1.0, 0.5}, {0.0, -1.0, 0.5}],
  normal: {1.0, 0.0, 0.0},
  material: :concrete
}

capture = fn id, initial_world, alterations ->
  {:ok, settings} =
    RunState.resolve_settings(
      Map.merge(
        %{
          "scenario" => "open_field",
          "tick" => 7,
          "seed" => 91,
          "sample_rate" => 1_000,
          "carrier_freq_hz" => 2_400_000_000,
          "link_budget" => "normalized",
          "modulation" => "qpsk",
          "noise_power" => 0.0
        },
        alterations
      )
    )

  {:ok, sim} =
    SimServer.start_link(
      RunState.session_opts(%{
        settings
        | world: initial_world,
          model_version: "chronos-propagation-2"
      })
    )

  try do
    {:ok, item} = Project.capture(sim, id, "rx")
    item
  after
    Project.close_session(sim)
  end
end

base = capture.("open-4m", world.(rx, nil), %{})

variants = [
  capture.("open-2m", world.(%{rx | pos: {0.0, 0.0, 0.0}}, nil), %{}),
  capture.("receding", world.(%{rx | vel: {1.0, 0.0, 0.0}}, nil), %{}),
  capture.("approaching", world.(%{rx | vel: {-1.0, 0.0, 0.0}}, nil), %{}),
  capture.("transverse", world.(%{rx | vel: {0.0, 1.0, 0.0}}, nil), %{}),
  capture.("noise", world.(rx, nil), %{"noise_power" => 0.125}),
  capture.("wall-low", world.(rx, concrete), %{}),
  capture.("wall-high", world.(%{rx | pos: {2.0, 0.0, 1.5}}, concrete), %{}),
  capture.("glass-low", world.(rx, %{concrete | material: :glass}), %{}),
  capture.("timing-low-rate", world.(%{rx | pos: {510.0, 0.0, 0.0}}, nil), %{}),
  capture.("timing-high-rate", world.(%{rx | pos: {510.0, 0.0, 0.0}}, nil), %{
    "sample_rate" => 100_000_000
  })
]

{:ok, project} = Project.new(base, variants, base.id)
{:ok, json} = Project.encode(project)
# Keep the native checkpoint and expected samples; collapse only scalar pair/vector
# arrays to make the committed fixture easier to inspect.
IO.write(Regex.replace(~r/\[\s+([-+0-9.eE]+),\s+([-+0-9.eE]+)\s*\]/, json, "[\\1, \\2]"))
