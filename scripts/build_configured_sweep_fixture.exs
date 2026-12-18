# Run from the repository root with MIX_ENV=test mix run --no-start scripts/build_configured_sweep_fixture.exs.
alias Chronos.{Project, SimServer, World}

{:ok, _} = Application.ensure_all_started(:telemetry)

{:ok, unconfigured} = Project.read("examples/projects/cochannel/cochannel.chronos.json")
source = unconfigured.baseline

policy =
  "examples/projects/cochannel/independent-timing.experiment.json"
  |> File.read!()
  |> Jason.decode!()

wall = %World.Wall{
  id: "study-wall",
  normal: {1.0, 0.0, 0.0},
  vertices: [{-1.0, -1.0, -1.0}, {-1.0, 1.0, -1.0}, {-1.0, 1.0, 1.0}, {-1.0, -1.0, 1.0}],
  attenuation_db: 13.0
}

checkpoint = %{source.checkpoint | world: World.add_wall(source.checkpoint.world, wall)}
{:ok, pid} = SimServer.start_project(source.settings, checkpoint, source.receiver_id)
{:ok, configured} = Project.capture(pid, "configured-wall", source.receiver_id, policy)
:ok = Project.close_session(pid)
{:ok, project} = Project.new(source, [configured], configured.id)
{:ok, bytes} = Project.encode(project)
File.write!("examples/sweeps/configured-rf.chronos.json", bytes)
