defmodule Chronos.RFPortableTest do
  use ExUnit.Case, async: true

  alias Chronos.{CLI, Experiment, Project, World}
  alias Chronos.Project.{Error, Store}
  alias Chronos.Sweep.Plan
  alias ChronosWeb.RFConfiguration

  @fixtures Path.expand("../../examples/projects/cochannel", __DIR__)
  @project Path.join(@fixtures, "cochannel.chronos.json")
  @policy Path.join(@fixtures, "independent-timing.experiment.json")
  @raw Path.join(@fixtures, "independent.experiment.json")

  test "source fields preserve stable IDs when a world is reordered or a binding is explicitly repaired" do
    {:ok, project} = Project.read(@project)
    {:ok, item} = Project.case_for(project, "quiet")
    document = Jason.decode!(File.read!(@policy))
    world = item.checkpoint.world
    params = fn doc -> Experiment.parse(doc, world, item.settings.channel_model) end

    assert {:ok, configured} = params.(document)
    reordered = update_in(document, ["source_policy", "sources"], &Enum.reverse/1)
    assert {:ok, ^configured} = params.(reordered)

    unknown = put_in(document, ["source_policy", "serving_source_key"], "ghost")

    assert {:error, %Error{field: "experiment.source_policy.serving_source_key"}} =
             params.(unknown)

    assert {:ok, no_west} = World.remove_node(world, "tx-west")

    assert {:error, %Error{field: "experiment.source_policy.sources"}} =
             Experiment.parse(document, no_west, item.settings.channel_model)

    draft = RFConfiguration.restore(%{item | experiment: document})
    nodes = Enum.map(no_west.nodes, fn {id, node} -> %{id: id, type: to_string(node.type)} end)
    refute RFConfiguration.bound?(draft, nodes)
    refreshed = RFConfiguration.bind(Enum.reverse(nodes), item.settings, draft)
    assert RFConfiguration.bound?(refreshed, nodes)
    assert [%{id: "tx-east", key: "east", values: %{"waveform_seed" => "11"}}] = refreshed.sources
    assert {:error, %{control: "serving"}} = RFConfiguration.document(refreshed)
    draft = RFConfiguration.update(refreshed, %{"serving" => "east"})
    assert {:ok, configured} = RFConfiguration.document(draft)

    assert {:ok, %{canonical: %{"serving_source_key" => "east"}}} =
             Experiment.parse(configured, no_west, item.settings.channel_model)
  end

  @tag :tmp_dir
  test "one file restores raw and trained readings, with honest failure on a second physical receiver",
       %{tmp_dir: tmp} do
    {:ok, project} = Project.read(@project)
    {:ok, pid} = Project.open_session(project, "quiet")
    on_exit(fn -> Project.close_session(pid) end)
    raw = Jason.decode!(File.read!(@raw))
    trained = Jason.decode!(File.read!(@policy))

    assert {:ok, desk_raw} = Project.capture(pid, "desk-raw", "desk", raw)
    assert {:ok, desk} = Project.capture(pid, "desk-aligned", "desk", trained)
    assert {:ok, center} = Project.capture(pid, "center-aligned", "center", trained)
    {:ok, noisy} = Project.open_session(project, "noise")
    on_exit(fn -> Project.close_session(noisy) end)

    weak =
      update_in(trained, ["source_policy", "sources"], fn sources ->
        Enum.map(sources, fn source ->
          special =
            if source["key"] == "west",
              do: %{"tx_power_dbm" => 0, "tx_gain_dbi" => -10.0},
              else: %{"tx_power_dbm" => 30, "tx_gain_dbi" => 30.0}

          Map.merge(source, special)
        end)
      end)

    assert {:ok, failed} = Project.capture(noisy, "center-failed", "center", weak)
    assert desk_raw.experiment_evidence["sample_count"] == 128
    assert desk_raw.experiment_evidence["receiver_report"] == nil
    assert desk.experiment_evidence["sample_count"] == 336
    assert length(desk.experiment_evidence["aligned_samples"]) == 128
    assert desk.experiment_evidence["receiver_report"]["bits_evaluated"] == 128
    assert center.experiment_evidence["sample_count"] == 336
    assert failed.experiment_evidence["raw_samples"] != []
    assert failed.experiment_evidence["aligned_samples"] == []
    assert failed.experiment_evidence["receiver_report"]["sync_status"] == "failed"
    assert failed.experiment_evidence["receiver_report"]["bits_evaluated"] == 0
    assert failed.experiment_evidence["receiver_report"]["ber"] == nil

    assert failed.experiment_evidence["metrics"]["sinr_db"] <
             failed.experiment_evidence["metrics"]["snr_db"]

    assert center.experiment_evidence["noise_seed"] != desk.experiment_evidence["noise_seed"]
    assert center.experiment_evidence["metrics"]["snr_db"] == nil
    assert center.experiment_evidence["metrics"]["snr_state"] == "no_noise"
    assert is_float(center.experiment_evidence["metrics"]["sinr_db"])

    assert {:ok, configured} =
             Project.new(project.baseline, [desk_raw, desk, center, failed], desk.id)

    assert {:ok, bytes} = Project.encode(configured)
    input = Path.join(tmp, "portable.chronos.json")
    output = Path.join(tmp, "result.json")
    File.write!(input, bytes)

    assert {:ok, read} = Project.read(input)
    assert read === configured
    assert {:ok, actual} = Project.render(read)
    assert actual.samples |> Enum.map(&Tuple.to_list/1) == desk.experiment_evidence["raw_samples"]

    assert {:ok, sweep_plan} = Plan.new(read, %{"version" => 1})

    assert %{
             schema_version: 2,
             source_case_id: "desk-aligned",
             experiment: %{sha256: study_policy},
             estimate: %{capture_samples_per_case: 336}
           } = Plan.preview(sweep_plan)

    assert study_policy == desk.experiment_evidence["sha256"]

    assert {:ok, legacy_plan} =
             Plan.new(read, %{"version" => 1, "case_id" => project.baseline.id})

    assert %{schema_version: 1, estimate: %{complex_samples: 128}} = Plan.preview(legacy_plan)

    assert :ok = CLI.run([input, "--output", output])
    result = output |> File.read!() |> Jason.decode!()
    assert result["project"]["schema_version"] == 2
    assert result["project"]["sha256"] == Experiment.digest(bytes)
    assert result["experiment"]["sha256"] == desk.experiment_evidence["sha256"]
    assert result["experiment"]["digest_basis"] == "canonical_embedded_experiment_json"
    assert [replay] = result["observations"]
    assert replay["samples"] == desk.experiment_evidence["raw_samples"]
    assert replay["aligned_samples"] == desk.experiment_evidence["aligned_samples"]
    assert replay["receiver_report"] == desk.experiment_evidence["receiver_report"]

    assert :ok = CLI.run([input, "--receiver", "center", "--output", output])
    assert %{"observations" => [overridden]} = output |> File.read!() |> Jason.decode!()
    assert overridden["samples"] == center.experiment_evidence["raw_samples"]

    assert {:error, %{field: "--experiment"}} = CLI.run([input, "--experiment", @raw])
    assert {:error, %{field: "receiver"}} = CLI.run([input, "--receiver", "ghost"])

    false_tick =
      bytes
      |> Jason.decode!()
      |> update_in(["variants", Access.at(1), "experiment_evidence", "tick"], &(&1 + 1))

    assert {:error, %Error{field: "variants[1].experiment_evidence.tick"}} =
             Project.decode(Jason.encode!(false_tick))
  end

  @tag :tmp_dir
  test "Save As upgrades only a copy; a failed publication leaves the original v1 snapshot byte-for-byte",
       %{tmp_dir: tmp} do
    root = Path.join(tmp, "projects")
    {:ok, store} = Store.open(root)
    legacy_bytes = File.read!(@project)
    {:ok, original} = Store.import(store, legacy_bytes, "Control")
    {:ok, pid} = Project.open_session(original.snapshot.project, nil)
    on_exit(fn -> Project.close_session(pid) end)

    {:ok, experiment} =
      Project.capture(pid, "measurement", "desk", Jason.decode!(File.read!(@policy)))

    previous = original.snapshot.project

    {:ok, upgraded} =
      Project.new(previous.baseline, previous.variants ++ [experiment], "measurement")

    {:ok, draft} = Store.edit(original, original.revision, %{project: upgraded})
    {:ok, old_bytes} = Project.encode(previous)

    failing = %{
      store
      | before_write: fn
          :publish -> {:error, :enospc}
          _ -> :ok
        end
    }

    assert {:error, %Error{code: :write_failed}} =
             Store.save_as(failing, draft, "Interrupted RF migration")

    assert {:ok, ^original} = Store.open_project(store, original.id)
    assert {:ok, ^old_bytes} = Project.encode(original.snapshot.project)
    assert File.read!(@project) == legacy_bytes

    assert {:ok, copy} = Store.save_as(store, draft, "RF experiment v2")
    assert copy.id != original.id
    assert {:ok, reopened} = Store.open_project(store, copy.id)
    assert Project.schema_version(reopened.snapshot.project) == 2
    assert {:ok, ^experiment} = Project.case_for(reopened.snapshot.project, nil)
    assert {:ok, ^original} = Store.open_project(store, original.id)
    assert %{"version" => 1} = Jason.decode!(old_bytes)
  end
end
