# Regenerate the portable world. The versioned source policies remain separate.
# CHRONOS_HEADLESS=1 MIX_ENV=test mix run --no-start scripts/make_cochannel_project.exs
alias Chronos.{Project, RunState, SimServer, World}
alias Chronos.World.Node

Application.load(:chronos)
Application.ensure_all_started(:telemetry)

world =
  [
    {"tx-west", :tx, -2.0},
    {"tx-east", :tx, 2.0},
    {"center", :rx, 0.0},
    {"desk", :rx, -3.0}
  ]
  |> Enum.reduce(%{World.new() | time_s: 0.7}, fn {id, type, x}, world ->
    World.add_node(world, %Node{id: id, type: type, pos: {x, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}})
  end)

{:ok, settings} =
  RunState.resolve_settings(%{
    "scenario" => "open_field",
    "tick" => 7,
    "seed" => 91,
    "sample_rate" => 1_000,
    "link_budget" => "normalized",
    "noise_power" => 0.0
  })

{:ok, sim} = SimServer.start_link(RunState.session_opts(%{settings | world: world}))
{:ok, baseline} = Project.capture(sim, "quiet", "center")
:ok = SimServer.set_noise_power(sim, 0.125)
{:ok, variant} = Project.capture(sim, "noise", "center")
{:ok, project} = Project.new(baseline, [variant], "quiet")
{:ok, json} = Project.encode(project)
Project.close_session(sim)
IO.write(json)
