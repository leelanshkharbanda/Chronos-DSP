defmodule ChronosWeb.LocalSweeps.Live do
  @moduledoc false
  use ChronosWeb, :live_view

  alias Chronos.Project
  alias Chronos.Sweep.{Plan, Results}
  alias ChronosWeb.LocalProjects
  alias ChronosWeb.LocalSweeps.{Input, Runner, Store, View}

  @refresh_ms 250

  @impl true
  def mount(%{"project_id" => id} = params, session, socket) do
    with {:ok, projects} <- LocalProjects.store(session),
         {:ok, id} <- LocalProjects.id(id) do
      socket =
        assign(socket,
          project_id: id,
          projects: projects,
          session: session,
          source: nil,
          job: nil,
          error: nil
        )

      {:ok, open(socket, params)}
    else
      _ -> {:ok, redirect(socket, to: "/studio")}
    end
  end

  defp open(socket, %{"study_id" => id}) do
    case Store.open(socket.assigns.projects, socket.assigns.project_id, id) do
      {:ok, job} ->
        if connected?(socket), do: poll()
        socket |> assign(job: job, view: nil, selected: hd(job.plan.runs).id) |> refresh()

      {:error, error} ->
        assign(socket, error: error)
    end
  end

  defp open(socket, params) do
    projects = socket.assigns.projects
    id = socket.assigns.project_id

    case Store.source(projects, id) do
      {:ok, source} ->
        requested = params["case"]
        {:ok, default} = Project.case_for(source.project, nil)
        item = Enum.find(Input.cases(source.project), &(&1.id == requested)) || default

        assign(socket,
          source: source,
          item: item,
          form: Input.for_case(item),
          preview: nil,
          recent: Store.recent(projects, id),
          materials: Input.materials()
        )

      {:error, error} ->
        assign(socket, error: error)
    end
  end

  @impl true
  def handle_event(event, params, socket) do
    if LocalProjects.enabled?(socket.assigns.session) do
      {:noreply, change(socket, event, params)}
    else
      {:noreply, redirect(socket, to: "/studio")}
    end
  end

  defp change(%{assigns: %{source: source}} = socket, "case", %{"case_id" => id})
       when not is_nil(source) and is_binary(id) do
    case Project.case_for(source.project, id) do
      {:ok, item} ->
        assign(socket, item: item, form: Input.for_case(item), preview: nil, error: nil)

      {:error, issue} ->
        assign(socket, preview: nil, error: issue)
    end
  end

  defp change(%{assigns: %{source: source, item: item}} = socket, event, %{"sweep" => raw})
       when event in ["edit", "preview"] and not is_nil(source) and is_map(raw) do
    form = Input.form(raw)
    socket = assign(socket, form: form, preview: nil, error: nil)

    if event == "preview" do
      with {:ok, spec} <- Input.spec(item, form),
           {:ok, plan} <- Plan.new(source.project, spec) do
        assign(socket, preview: %{plan: plan, spec: spec, details: Plan.preview(plan)})
      else
        {:error, issue} -> assign(socket, error: issue)
      end
    else
      socket
    end
  end

  defp change(
         %{assigns: %{source: source, preview: %{spec: spec, plan: plan}}} = socket,
         "start",
         _
       ) do
    case Store.create(socket.assigns.projects, source, spec, plan) do
      {:ok, job} ->
        socket =
          case Runner.start(job, :missing) do
            :ok -> socket
            {:error, %{code: :invalid_input}} -> socket
            {:error, issue} -> put_flash(socket, :error, issue.message)
          end

        push_navigate(socket, to: Store.path(job.project_id, job.id))

      {:error, issue} ->
        assign(socket, preview: nil, error: issue)
    end
  end

  defp change(%{assigns: %{job: job}} = socket, "select", %{"id" => id}) when not is_nil(job) do
    if Enum.any?(job.plan.runs, &(&1.id == id)), do: assign(socket, selected: id), else: socket
  end

  defp change(%{assigns: %{job: job}} = socket, event, _)
       when not is_nil(job) and event in ~w(stop resume retry) do
    outcome =
      case event do
        "stop" -> Runner.stop(job)
        "resume" -> Runner.start(job, :missing)
        "retry" -> Runner.start(job, :failed)
      end

    case outcome do
      :ok -> socket |> assign(error: nil) |> refresh()
      {:error, issue} -> assign(socket, error: issue)
    end
  end

  defp change(socket, _, _), do: socket

  @impl true
  def handle_info(:poll_sweep, socket) do
    if LocalProjects.enabled?(socket.assigns.session) do
      poll()
      {:noreply, refresh(socket)}
    else
      {:noreply, redirect(socket, to: "/studio")}
    end
  end

  defp poll(), do: Process.send_after(self(), :poll_sweep, @refresh_ms)

  defp refresh(%{assigns: %{job: job, view: previous}} = socket) do
    view = Runner.snapshot(job)

    cond do
      view ->
        put_view(socket, view)

      previous && previous.status not in [:running, :stopping] ->
        socket

      true ->
        case Runner.read(job) do
          {:ok, snapshot, _result} -> put_view(socket, Runner.slim(snapshot))
          {:error, issue} -> assign(socket, error: issue, view: nil)
        end
    end
  end

  defp put_view(%{assigns: %{view: view}} = socket, view), do: socket

  defp put_view(socket, view) do
    summaries = Results.summarize(socket.assigns.job.plan, Map.values(view.rows))
    assign(socket, view: view, summaries: summaries)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main class="project-page sweep-page" id="local-sweeps">
      <nav class="project-site-header sweep-site-header" aria-label="Studio">
        <a href="/studio">Chronos Studio</a>
        <a href="/studio/projects">Projects</a>
        <a href={"/studio/projects/#{@project_id}/bench"}>Measurement bench</a>
        <a :if={@job} href={Store.path(@project_id)}>Sweeps</a>
        <span>Private · on this computer</span>
      </nav>
      <div class="project-main sweep-main">
        <p :if={msg = Phoenix.Flash.get(@flash, :error)} class="project-warning" role="alert"><%= msg %></p>
        <p :if={@error} class="project-warning" id="sweep-error" role="alert"><%= @error.message %></p>
        <View.builder :if={@source} source={@source} item={@item} form={@form} preview={@preview} recent={@recent} materials={@materials} />
        <View.ledger :if={@job && @view} job={@job} view={@view} selected={@selected} summaries={@summaries} />
        <h1 :if={!@source && (!@job || !@view)}>Sweep unavailable</h1>
      </div>
    </main>
    """
  end
end
