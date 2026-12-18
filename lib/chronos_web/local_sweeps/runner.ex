defmodule ChronosWeb.LocalSweeps.Runner do
  @moduledoc false
  use GenServer

  alias Chronos.{Project, Sweep}
  alias Chronos.Sweep.Results
  alias ChronosWeb.LocalSweeps.Store

  @tasks __MODULE__.Tasks

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def snapshot(job) do
    GenServer.call(__MODULE__, {:snapshot, job.id})
  end

  def stop(job), do: GenServer.call(__MODULE__, {:stop, job.id})

  def start(job, action) when action in [:missing, :failed] do
    with {:ok, checkpoint} <- Store.checkpoint(job),
         {:ok, result} <- durable_result(job, checkpoint),
         :ok <- work_left(result, action) do
      GenServer.call(__MODULE__, {:start, job, checkpoint, slim(result), action})
    end
  end

  def read(job) do
    with {:ok, checkpoint} <- Store.checkpoint(job),
         {:ok, result} <- durable_result(job, checkpoint) do
      persisted = Store.status(job.directory)

      snapshot = %{
        status: disk_status(persisted["state"], result),
        progress: result.progress,
        rows: Map.new(result.rows, &{&1["id"], &1}),
        message: result[:checkpoint_issue] || persisted["message"],
        current: nil
      }

      local = Map.take(job.metadata, ~w(project_id revision generation snapshot_sha256))
      {:ok, snapshot, Map.merge(result, %{studio_snapshot: local, status: snapshot.status})}
    end
  end

  def slim(%{rows: rows} = state) when is_map(rows) do
    %{state | rows: Map.new(rows, fn {id, row} -> {id, slim_row(row)} end)}
  end

  def slim(%{rows: rows} = result) when is_list(rows) do
    %{
      status: result.status,
      progress: result.progress,
      rows: Map.new(rows, &{&1["id"], slim_row(&1)}),
      message: result[:checkpoint_issue],
      current: nil
    }
  end

  defp slim_row(row), do: Map.drop(row, ["samples"])

  defp durable_result(%{plan: plan}, %{mode: :create}) do
    progress = %{total: length(plan.runs), completed: 0, succeeded: 0, failed: 0}
    {:ok, Results.new(plan, Project.engine_provenance(), :ready, progress, [])}
  end

  defp durable_result(%{plan: plan}, checkpoint) do
    with {:ok, result, issues} <- Sweep.inspect_partial(plan, checkpoint) do
      issue =
        if issues != [] do
          first = hd(issues)
          "#{first.message} Other verified rows are still available."
        end

      {:ok, Map.put(result, :checkpoint_issue, issue)}
    end
  end

  defp work_left(%{checkpoint_issue: issue}, _) when is_binary(issue),
    do: Sweep.error(:output_failed, "checkpoint", issue)

  defp work_left(%{progress: %{failed: count}}, :failed) when count > 0, do: :ok

  defp work_left(%{progress: %{completed: done, total: total}}, :missing) when done < total,
    do: :ok

  defp work_left(_, _),
    do: Sweep.error(:invalid_input, "sweep", "No cases are eligible for this action.")

  defp disk_status(_, %{checkpoint_issue: issue}) when is_binary(issue), do: :failed
  defp disk_status("failed", _), do: :failed
  defp disk_status("cancelled", %{status: status}) when status != :completed, do: :cancelled

  defp disk_status(_, %{status: status}) when status in [:completed, :completed_with_errors],
    do: status

  defp disk_status(state, _) when state in ~w(running stopping), do: :partial
  defp disk_status(_, %{status: status}), do: status

  @impl true
  def init(_), do: {:ok, %{active: nil, last: nil}}

  @impl true
  def handle_call({:snapshot, id}, _from, state) do
    snapshot =
      case state do
        %{active: %{job: %{id: ^id}, view: view}} -> view
        %{last: {^id, view}} -> view
        _ -> nil
      end

    {:reply, snapshot, state}
  end

  def handle_call({:start, _job, _store, _view, _action}, _from, %{active: active} = state)
      when not is_nil(active) do
    {:reply,
     Sweep.error(:sweep_busy, "sweep", "Another study is running. Wait or stop it first."), state}
  end

  def handle_call({:start, job, checkpoint, view, action}, _from, state) do
    case Store.write_status(job, :running) do
      :ok ->
        owner = self()
        token = make_ref()
        stop = :atomics.new(1, signed: false)

        task =
          Task.Supervisor.async_nolink(@tasks, fn ->
            Sweep.run(job.plan,
              checkpoint: checkpoint,
              retry_failed?: action == :failed,
              cancelled?: fn -> :atomics.get(stop, 1) == 1 end,
              on_case: &send(owner, {token, :case_started, &1}),
              on_progress: &send(owner, {token, :progress, &1, &2})
            )
          end)

        active = %{
          task: task,
          job: job,
          token: token,
          stop: stop,
          view: %{view | status: :running, message: nil}
        }

        {:reply, :ok, %{state | active: active, last: nil}}

      {:error, _} ->
        issue =
          Sweep.error(
            :output_failed,
            "sweep",
            "Could not write sweep status. Saved rows were kept."
          )

        {:reply, issue, state}
    end
  end

  def handle_call({:stop, id}, _from, %{active: %{job: %{id: id}} = active} = state) do
    :atomics.put(active.stop, 1, 1)
    active = put_in(active.view.status, :stopping)
    {:reply, :ok, %{state | active: active}}
  end

  def handle_call({:stop, _}, _from, state),
    do: {:reply, Sweep.error(:invalid_input, "sweep", "This sweep is not running."), state}

  @impl true
  def handle_info({token, :case_started, id}, %{active: %{token: token}} = state) do
    {:noreply, put_in(state.active.view.current, id)}
  end

  def handle_info({token, :progress, progress, row}, %{active: %{token: token}} = state) do
    view = state.active.view
    rows = if row, do: Map.put(view.rows, row["id"], slim_row(row)), else: view.rows
    {:noreply, put_in(state.active.view, %{view | progress: progress, rows: rows, current: nil})}
  end

  def handle_info({ref, result}, %{active: %{task: %{ref: ref}} = active} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, active, result)}
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, _reason},
        %{active: %{task: %{ref: ref}} = active} = state
      ) do
    failure = Sweep.error(:run_failed, "sweep", "The sweep worker stopped. Saved rows were kept.")
    {:noreply, finish(state, active, failure)}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp finish(state, active, result) do
    {view, issue} =
      case result do
        {:ok, result} ->
          {slim(result), nil}

        {:error, issue} ->
          {%{active.view | status: :failed, message: issue.message, current: nil}, issue}
      end

    view =
      case Store.write_status(active.job, view.status, issue) do
        :ok ->
          view

        {:error, _} ->
          %{
            view
            | status: :failed,
              message: "Could not write sweep status. Saved rows were kept."
          }
      end

    %{state | active: nil, last: {active.job.id, view}}
  end
end

defmodule ChronosWeb.LocalSweeps.Runtime do
  @moduledoc false
  use Supervisor

  alias ChronosWeb.LocalSweeps.Runner

  def start_link(_), do: Supervisor.start_link(__MODULE__, [], name: __MODULE__)

  @impl true
  def init(_) do
    Supervisor.init([{Task.Supervisor, name: Runner.Tasks, max_children: 1}, Runner],
      strategy: :one_for_all
    )
  end
end
