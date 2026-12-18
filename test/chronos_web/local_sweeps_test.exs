defmodule ChronosWeb.LocalSweepsTest do
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest, only: [render_component: 2]
  alias Chronos.{Project, Sweep}
  alias Chronos.Project.Store, as: Projects
  alias Chronos.Sweep.{Checkpoint, Plan, Results}
  alias ChronosWeb.LocalSweeps.{Input, Store, View}

  @fixture Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)
  @specification %{"version" => 1, "case_id" => "concrete-wall", "seeds" => [1, 2]}

  @tag :tmp_dir
  test "freezes exact CAS-saved bytes and keeps old source after a new manual save", %{
    tmp_dir: tmp
  } do
    assert {:ok, project} = Project.read(@fixture)
    assert {:ok, projects} = Projects.open(Path.join(tmp, "projects"))
    assert {:ok, draft} = Projects.new(project, "Starting notebook")
    assert {:ok, draft} = Projects.save(projects, draft)
    assert {:ok, shown} = Store.source(projects, draft.id)
    assert shown.revision == draft.saved_revision
    assert shown.generation == draft.generation
    assert {:ok, plan} = Plan.new(shown.project, @specification)
    assert {:ok, job} = Store.create(projects, shown, @specification, plan)
    assert {:ok, frozen} = Store.frozen_source(job)
    assert frozen == shown.bytes
    assert Base.encode16(:crypto.hash(:sha256, frozen), case: :lower) == shown.snapshot_sha256

    assert {:ok, edited} = Projects.edit(draft, draft.revision, %{name: "Second revision"})
    assert {:ok, newer} = Projects.save(projects, edited)
    assert newer.saved_revision > draft.saved_revision

    assert {:error, %{code: :conflict, field: "revision"}} =
             Store.create(projects, shown, @specification, plan)

    assert {:ok, reopened} = Store.open(projects, draft.id, job.id)
    assert reopened.plan.id == plan.id
    assert reopened.metadata["model_version"] == Project.model_version(project)
    assert {:ok, ^frozen} = Store.frozen_source(reopened)

    assert {:error, %{code: :not_found}} = Store.open(projects, draft.id, "../study.json")
    assert {:error, _} = Store.open(projects, "../projects", job.id)

    assert {:error, %{field: "variant"}} =
             Plan.new(project, %{@specification | "case_id" => "not-the-saved-case"})
  end

  @tag :tmp_dir
  test "recovers independent verified rows if output is damaged; retries only failures", %{
    tmp_dir: tmp
  } do
    assert {:ok, project} = Project.read(@fixture)
    assert {:ok, plan} = Plan.new(project, %{@specification | "seeds" => [1, 2, 3]})
    path = Path.join(tmp, "checkpoint")
    created = Checkpoint.new(path, :create)
    resumed = Checkpoint.new(path, :resume)
    assert {:ok, _} = Checkpoint.open(created, plan, Project.engine_provenance())
    [first, second, third] = plan.runs

    assert {:ok, observation} = Project.render(project, "concrete-wall")
    good = Results.row(plan, first, observation)
    assert {:ok, ^good} = Checkpoint.save(created, first, good, Project.engine_provenance())
    failure = %{code: :run_failed, field: "receiver", message: "scratch renderer error"}
    failed = Results.failed_row(plan, second, failure)
    assert {:ok, ^failed} = Checkpoint.save(created, second, failed, Project.engine_provenance())
    assert :ok = File.write(Path.join(path, "case-3.json"), "{interrupted")
    assert {:ok, result, [issue]} = Sweep.inspect_partial(plan, resumed)
    assert result.rows == [good, failed]
    assert issue.message =~ "case 3"
    assert {:error, %{field: "checkpoint"}} = Sweep.run(plan, checkpoint: resumed)

    assert :ok = File.rm(Path.join(path, "case-3.json"))
    assert {:ok, retried} = Sweep.run(plan, checkpoint: resumed, retry_failed?: true)
    assert %{status: :partial, progress: %{completed: 2, succeeded: 2, failed: 0}} = retried
    assert [^good, %{"id" => second_id, "status" => "ok"}] = retried.rows
    assert second_id == second.id
    refute File.exists?(Path.join(path, "case-#{third.index}.json"))

    assert {:ok, complete} = Sweep.run(plan, checkpoint: resumed)
    assert Enum.map(complete.rows, & &1["id"]) == Enum.map(plan.runs, & &1.id)
    assert Enum.take(complete.rows, 2) == retried.rows
  end

  test "unit-labelled ledger does not subtract absolute and relative powers" do
    assert {:ok, project} = Project.read(@fixture)
    assert {:ok, plan} = Plan.new(project, @specification)
    [first, second] = plan.runs
    assert {:ok, absolute} = Project.render(project, "concrete-wall")
    assert {:ok, src} = Project.case_for(project, "concrete-wall")
    normalized = %{src | settings: %{src.settings | link_budget: :normalized, seed: 2}}
    assert {:ok, relative} = Project.render(%{project | variants: [normalized]}, "concrete-wall")

    rows = [Results.row(plan, first, absolute), Results.row(plan, second, relative)]

    html =
      render_component(
        &View.ledger/1,
        %{
          job: %{
            id: String.duplicate("a", 64),
            project_id: "id",
            metadata: %{"revision" => 1, "model_version" => Project.model_version(project)},
            plan: plan
          },
          view: %{
            current: nil,
            status: :completed,
            progress: %{completed: 2, total: 2, succeeded: 2, failed: 0},
            rows: Map.new(rows, &{&1["id"], &1}),
            message: nil
          },
          selected: second.id,
          summaries: Results.summarize(plan, rows)
        }
      )

    assert html =~ "Incomparable units (relative_linear / dBm)"
    assert html =~ ~s(data-unit="relative_linear")
    assert html =~ "never dBm"
  end

  test "interprets blank as one saved trial and rejects mixing explicit seeds and repetition" do
    assert {:ok, project} = Project.read(@fixture)
    assert {:ok, item} = Project.case_for(project, "concrete-wall")
    blank = Input.for_case(item)
    assert {:ok, spec} = Input.spec(item, blank)
    assert {:ok, plan} = Plan.new(project, spec)
    assert length(plan.runs) == 1

    assert {:error, %{field: "repetitions"}} =
             Input.spec(item, %{blank | "seeds" => "1, 8", "repetitions" => "2"})
  end
end
