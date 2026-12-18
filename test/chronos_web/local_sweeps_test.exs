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

    assert {:ok, plan} =
             Plan.new(
               project,
               %{@specification | "seeds" => [1]} |> Map.put("tx_power_dbm", [0, 20])
             )

    [first, second] = plan.runs
    assert {:ok, src} = Project.case_for(project, "concrete-wall")
    tx_zero = %{src | settings: %{src.settings | tx_power: 0}}
    assert {:ok, absolute} = Project.render(%{project | variants: [tx_zero]}, "concrete-wall")
    normalized = %{src | settings: %{src.settings | link_budget: :normalized, tx_power: 20}}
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
    assert html =~ "TX power (dBm): 10 → 20"
    assert html =~ "TX power (dBm): 0 → 20"
  end

  test "comparison table preserves close means, known units, measured zero and missing values" do
    assert {:ok, project} = Project.read(@fixture)

    assert {:ok, plan} =
             Plan.new(
               project,
               Map.merge(@specification, %{"seeds" => [1], "ticks" => [7, 8, 9, 10]})
             )

    [first, second, third, pending] = plan.runs
    assert {:ok, observed} = Project.render(project, "concrete-wall")

    rows =
      for {run, value} <- [{first, 0.12345671}, {second, 0.12345672}, {third, 0.0}] do
        plan
        |> Results.row(run, observed)
        |> put_in(["measurement", "sample_power_linear"], value)
        |> put_in(["measurement", "ber"], value)
      end

    html = comparison_table(project, plan, rows)

    assert cell(html, first, "power", "mean") == "0.12345671"
    assert cell(html, second, "power", "mean") == "0.12345672"
    assert cell(html, third, "power", "mean") == "0.0"
    assert cell(html, pending, "power", "mean") == "Not recorded"
    assert cell(html, first, "power", "sd") == "Not recorded"
    assert cell(html, second, "ber", "mean") == "0.12345672"
    assert cell(html, third, "ber", "mean") == "0.0"
    assert cell(html, pending, "ber", "mean") == "Not recorded"

    assert Floki.text(Floki.find(html, "#sweep-summary-power-unit")) =~
             "linear, referenced to 10 mW; Raw receiver block before correction"

    assert Floki.text(Floki.find(html, "#sweep-summary-ber-unit")) =~ "fraction of evaluated bits"

    [left, right, zero] = rows
    stale = put_in(right, ["measurement", "observed_power_window"], "unrecognized_legacy_value")
    mismatched = put_in(right, ["measurement", "power_unit"], "relative_linear")

    for altered <- [stale, mismatched] do
      html = comparison_table(project, plan, [left, altered, zero])
      assert Floki.text(Floki.find(html, "#sweep-summary-power-unit")) =~ "Not comparable"

      assert Floki.text(Floki.find(html, "#sweep-group-1 [data-measure='power']")) =~
               "Not comparable"

      refute cell(html, first, "power", "mean") == "0.12345671"
      assert cell(html, first, "ber", "mean") == "0.12345671"
    end
  end

  defp comparison_table(project, plan, rows) do
    render_component(&View.ledger/1, %{
      job: %{
        id: String.duplicate("a", 64),
        project_id: "id",
        metadata: %{"revision" => 1, "model_version" => Project.model_version(project)},
        plan: plan
      },
      view: %{
        current: nil,
        status: :partial,
        progress: %{
          completed: length(rows),
          total: length(plan.runs),
          succeeded: length(rows),
          failed: 0
        },
        rows: Map.new(rows, &{&1["id"], &1}),
        message: nil
      },
      selected: hd(plan.runs).id,
      summaries: Results.summarize(plan, rows)
    })
    |> Floki.parse_fragment!()
  end

  defp cell(html, run, metric, stat) do
    Floki.text(
      Floki.find(
        html,
        "#sweep-group-#{run.index} [data-measure='#{metric}'] [data-stat='#{stat}']"
      )
    )
    |> String.trim()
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

    power = Input.form(%{"tx_power_dbm" => "0, 30", "carrier_hz" => "2400000000, 5800000000"})
    assert {:ok, power_spec} = Input.spec(item, power)
    assert {:ok, power_plan} = Plan.new(project, power_spec)

    assert %{case_count: 4, axes: %{tx_power_dbm: [0, 30]}, units: %{tx_power_dbm: "dBm"}} =
             Plan.preview(power_plan)

    assert {:error, %{field: "tx_power_dbm"}} =
             Input.spec(item, %{power | "tx_power_dbm" => "12.5"})
  end
end
