# Regenerates a teaching fixture using the same paused sidebar edit as the studio.
# Run: MIX_ENV=test mix run --no-start scripts/make_wall_project.exs > /tmp/open-field-wall.chronos.json
alias Chronos.{PanelEdit, Project, RunState, SimServer}
alias Chronos.Channel.Version

Application.load(:chronos)
Application.ensure_all_started(:telemetry)

{:ok, settings} =
  RunState.resolve_settings(%{"scenario" => "open_field", "tick" => 7, "seed" => 1})

settings = %{settings | model_version: Version.legacy()}
{:ok, sim} = SimServer.start_link(RunState.session_opts(settings))
{:ok, baseline} = Project.capture(sim, "baseline", "rx1")
{:ok, world, bounds} = SimServer.get_world(sim)
{:ok, edited} = PanelEdit.add_wall(world, bounds)
:ok = SimServer.update_world(sim, edited, keep_bounds: true)
{:ok, variant} = Project.capture(sim, "concrete-wall", "rx1")
{:ok, project} = Project.new(baseline, [variant], "concrete-wall")
{:ok, json} = Project.encode(project)
Project.close_session(sim)

IO.write(json)
