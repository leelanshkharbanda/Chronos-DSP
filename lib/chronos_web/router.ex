defmodule ChronosWeb.Router do
  use ChronosWeb, :router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
  end

  pipeline :local_projects do
    plug(ChronosWeb.LocalProjects)
  end

  pipeline :api do
    plug(:accepts, ["json"])
  end

  pipeline :export do
    plug(:accepts, ["csv"])
  end

  scope "/", ChronosWeb do
    pipe_through(:api)
    get("/healthz", HealthController, :health)
    get("/readyz", HealthController, :ready)
    post("/api/simulate", SimulationController, :simulate)

    get("/api/scenes", SceneController, :index)
    post("/api/scenes", SceneController, :create)
    get("/api/scenes/:name", SceneController, :show)
    delete("/api/scenes/:name", SceneController, :delete)
  end

  scope "/api", ChronosWeb do
    pipe_through(:export)
    get("/export/metrics", ExportController, :metrics)
    get("/export/history", ExportController, :history)
    get("/export/samples", ExportController, :samples)
  end

  scope "/studio/projects", ChronosWeb do
    pipe_through([:local_projects, :browser])
    get("/", LocalProjectsController, :index)
    live("/new", SimLive, :local_project_new)
    post("/import", LocalProjectsController, :import)
    get("/:project_id/export", LocalProjectsController, :export)
    post("/:project_id/recover", LocalProjectsController, :recover)
    live("/:project_id/sweeps", LocalSweeps.Live, :new, as: :local_sweep)
    live("/:project_id/sweeps/:study_id", LocalSweeps.Live, :study, as: :local_sweep)
    get("/:project_id/sweeps/:study_id/download/:format", LocalSweeps.Download, :show)
    live("/:project_id/bench", SimLive, :local_project)
    get("/:project_id", LocalProjectsController, :open)
  end

  scope "/studio/labs", ChronosWeb do
    get("/manifest", TeachingLabsController, :manifest)
    get("/files/:asset", TeachingLabsController, :asset)
    get("/:lab_id/replay/:run_id/:kind", TeachingLabsController, :export)
  end

  scope "/", ChronosWeb do
    pipe_through(:browser)
    get("/studio", StudioController, :show)
    get("/studio/labs", TeachingLabsController, :index)
    live("/studio/labs/one-wall", SimLive, :wall_lab)
    live("/studio/labs/:lab_id", SimLive, :teaching_lab)
    live("/", SimLive, :index)
  end
end
