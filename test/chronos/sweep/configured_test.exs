defmodule Chronos.Sweep.ConfiguredTest do
  use ExUnit.Case, async: false

  alias Chronos.{CLI, DSP, Experiment, Project, SimServer, Sweep, World}
  alias Chronos.Sweep.{Checkpoint, Plan}

  @root Path.expand("../../..", __DIR__)
  @project Path.join(@root, "examples/projects/cochannel/cochannel.chronos.json")
  @policy Path.join(@root, "examples/projects/cochannel/independent-timing.experiment.json")
  @receiver %{"version" => 1, "mode" => "timing-aligned-1"}
  @plan %{
    "version" => 1,
    "wall_id" => "study-wall",
    "materials" => ["concrete", "glass"],
    "carrier_hz" => [2_400_000_000, 5_800_000_000],
    "receiver_ids" => ["center", "desk"],
    "ticks" => [7, 8],
    "seeds" => [91, 92]
  }

  defp fixture(kind) do
    {:ok, project} = Project.read(@project)
    source = project.baseline

    doc =
      case kind do
        :trained ->
          Experiment.document(nil, @receiver)

        :independent_trained ->
          @policy |> File.read!() |> Jason.decode!()

        :source_only ->
          @policy |> File.read!() |> Jason.decode!() |> Map.put("receiver_policy", nil)
      end

    wall = %World.Wall{
      id: "study-wall",
      normal: {1.0, 0.0, 0.0},
      vertices: [{-1.0, -1.0, -1.0}, {-1.0, 1.0, -1.0}, {-1.0, 1.0, 1.0}, {-1.0, -1.0, 1.0}],
      attenuation_db: 13.0
    }

    checkpoint = %{source.checkpoint | world: World.add_wall(source.checkpoint.world, wall)}
    %{project | baseline: %{source | experiment: doc, checkpoint: checkpoint}}
  end

  @tag :tmp_dir
  test "configured rows carry full raw capture, score only evaluated bits and match individual CLI replay",
       %{tmp_dir: tmp} do
    backends = if DSP.nif_loaded?(), do: [:native, :reference], else: [:reference]
    previous = Application.fetch_env(:chronos, :nif_loaded_override)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chronos, :nif_loaded_override, value)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)

    for engine <- backends do
      Application.put_env(:chronos, :nif_loaded_override, engine == :native)
      assert_replays(tmp, engine)
    end
  end

  defp assert_replays(tmp, engine) do
    for {kind, capture_count, calls} <- [
          {:trained, 336, 1},
          {:independent_trained, 336, 3},
          {:source_only, 128, 3}
        ] do
      project = fixture(kind)
      assert {:ok, plan} = Plan.new(project, @plan)

      assert %{
               schema_version: 2,
               case_count: 32,
               wall_reflection_override_db: 13.0,
               experiment: %{sha256: digest},
               estimate: estimate
             } =
               Plan.preview(plan)

      assert estimate.complex_samples == 32 * capture_count
      assert estimate.dsp_render_sample_bound == calls * 32 * capture_count
      assert {:ok, result} = Sweep.run(plan)
      assert result.schema_version == 2
      assert result.engine["engine"] == to_string(engine)
      assert result.status == :completed
      assert length(result.rows) == 32

      for row <- Enum.take_every(result.rows, 7) do
        assert row["experiment_sha256"] == digest
        assert length(row["samples"]) == capture_count

        source = project.baseline

        {:ok, world} =
          World.set_wall_material(
            source.checkpoint.world,
            "study-wall",
            String.to_existing_atom(row["material"])
          )

        source = %{
          source
          | checkpoint: %{source.checkpoint | world: world},
            settings: %{source.settings | seed: row["seed"], carrier_freq_hz: row["carrier_hz"]}
        }

        {:ok, pid} =
          SimServer.start_project(source.settings, source.checkpoint, source.receiver_id)

        source =
          try do
            assert {:ok, captured} =
                     Project.capture(pid, source.id, source.receiver_id, source.experiment)

            captured
          after
            Project.close_session(pid)
          end

        input = Path.join(tmp, "rerun.json")
        output = Path.join(tmp, "row.json")
        {:ok, bytes} = Project.encode(%{project | baseline: source})
        File.write!(input, bytes)

        assert :ok =
                 CLI.run([
                   input,
                   "--receiver",
                   row["receiver_id"],
                   "--tick",
                   to_string(row["tick"]),
                   "--output",
                   output
                 ])

        rerun = output |> File.read!() |> Jason.decode!()
        [observation] = rerun["observations"]
        assert digest == rerun["experiment"]["sha256"]

        case kind do
          :trained ->
            assert row["samples"] ==
                     get_in(observation, ["frame", "dsp", "raw_receiver_capture", "samples"])

            assert row["receiver_report"] == observation["frame"]["metrics"]["receiver"]
            assert row["effective_noise_seed"] == observation["effective_noise_seed"]

            assert row["measurement"]["sample_power_linear"] ==
                     observation["frame"]["metrics"]["received_power"]

          _ ->
            assert row["samples"] == observation["samples"]
            assert row["aligned_samples"] == observation["aligned_samples"]
            assert row["source_metrics"] == observation["metrics"]
            assert row["receiver_report"] == observation["receiver_report"]
            assert row["effective_noise_seed"] == observation["noise_seed"]

            for field <- ~w(receiver_key serving_source_key serving_transmitter_id) do
              assert row[field] == observation[field]
            end
        end

        if report = row["receiver_report"] do
          assert row["measurement"]["bits_evaluated"] == report["bits_evaluated"]
          assert row["measurement"]["bits_discarded"] == report["bits_discarded"]
          assert row["measurement"]["ber"] == report["ber"]
          assert row["measurement"]["bits_evaluated"] <= 256
        else
          assert row["measurement"]["ber_status"] == "unsupported"
          assert row["measurement"]["ber"] == nil
          assert row["measurement"]["bits_evaluated"] == nil
        end
      end
    end
  end

  @tag :tmp_dir
  test "durable rows preserve null BER and reject other policy identities", %{tmp_dir: tmp} do
    project = fixture(:independent_trained)
    spec = %{"version" => 1, "receiver_ids" => ["center", "desk"], "seeds" => [91, 92]}
    assert {:ok, plan} = Plan.new(project, spec)
    directory = Path.join(tmp, "checkpoint")
    assert {:ok, full} = Sweep.run(plan, checkpoint: Checkpoint.new(directory, :create))
    assert {:ok, ^full} = Sweep.inspect_checkpoint(plan, Checkpoint.new(directory, :resume))
    assert Enum.any?(full.rows, &(&1["measurement"]["sync_status"] == "failed"))
    assert Enum.any?(full.rows, &(&1["measurement"]["sync_status"] == "acquired"))

    changed = put_in(project.baseline.experiment["source_policy"]["serving_source_key"], "east")
    assert {:ok, other} = Plan.new(changed, spec)
    assert other.id != plan.id

    assert {:error, %{field: "checkpoint"}} =
             Sweep.inspect_checkpoint(other, Checkpoint.new(directory, :resume))
  end

  test "receiver axis accepts only explicitly bound node IDs" do
    project = fixture(:independent_trained)
    source = project.baseline

    world =
      World.add_node(source.checkpoint.world, %World.Node{
        id: "unbound",
        type: :rx,
        pos: {4.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    unbound = put_in(project.baseline.checkpoint.world, world)

    assert {:error, %{field: "experiment.source_policy.receivers"}} =
             Plan.new(unbound, %{"version" => 1, "receiver_ids" => ["unbound"]})

    for invalid <- ["unbound", "middle", "missing", "tx-west"] do
      assert {:error, %{field: "receiver_ids"}} =
               Plan.new(project, %{"version" => 1, "receiver_ids" => [invalid]})
    end

    bad = put_in(project.baseline.experiment["source_policy"]["serving_source_key"], "unbound")

    assert {:error, %{field: "experiment.source_policy.serving_source_key"}} =
             Plan.new(bad, %{"version" => 1})
  end

  @tag :tmp_dir
  test "an all-zero capture and an unavailable BER stay distinct in a durable row", %{
    tmp_dir: tmp
  } do
    project = fixture(:independent_trained)
    world = project.baseline.checkpoint.world
    # A synthetic transport check, not an RF range claim: neither 1 kHz
    # waveform arrives inside the 336-sample observation window.
    nodes =
      Map.new(world.nodes, fn
        {id, %{type: :tx} = node} -> {id, %{node | pos: {500_000_000.0, 0.0, 0.0}}}
        other -> other
      end)

    project = put_in(project.baseline.checkpoint.world, %{world | nodes: nodes, walls: %{}})
    assert {:ok, plan} = Plan.new(project, %{"version" => 1})
    path = Path.join(tmp, "zero")
    assert {:ok, full} = Sweep.run(plan, checkpoint: Checkpoint.new(path, :create))
    assert [row] = full.rows
    assert row["engine"] == full.engine
    assert row["engine_state"] == "rendered"
    assert row["samples"] == List.duplicate([0.0, 0.0], 336)
    assert row["measurement"]["snr_state"] == "no_desired_signal_in_retained_paths"
    assert row["measurement"]["sinr_state"] == "no_desired_signal_in_retained_paths"
    assert row["measurement"]["ber"] == nil
    assert row["measurement"]["bits_evaluated"] == 0
    assert row["measurement"]["sample_power_linear"] == 0.0
    assert {:ok, ^full} = Sweep.inspect_checkpoint(plan, Checkpoint.new(path, :resume))
  end

  test "configured preview rejects a workload the old 128-sample estimate would admit" do
    project = fixture(:independent_trained)
    source = project.baseline
    third = %World.Node{id: "tx-north", type: :tx, pos: {0.0, 2.0, 0.0}, vel: {0.0, 0.0, 0.0}}
    added = World.add_node(source.checkpoint.world, third)

    project =
      project
      |> put_in([Access.key!(:baseline), Access.key!(:checkpoint), :world], added)
      |> update_in(
        [Access.key!(:baseline), Access.key!(:experiment), "source_policy", "sources"],
        fn [template | _] = all ->
          all ++ [Map.merge(template, %{"key" => "north", "node_id" => third.id})]
        end
      )

    # 2 receivers × 4 ticks × 32 seeds = 256 legal rows. Two source
    # captures plus one AWGN render can fit; adding a third source cannot.
    spec = %{
      "version" => 1,
      "receiver_ids" => ["desk", "center"],
      "ticks" => [7, 8, 9, 10],
      "seeds" => Enum.to_list(1..32)
    }

    assert {:error, %{field: "axes", message: "Configured DSP render sample bound" <> _}} =
             Plan.new(project, spec)
  end

  @tag :tmp_dir
  test "shared-policy v2 training preserves constructive and cancelled captures through CLI sweeps",
       %{tmp_dir: tmp} do
    {:ok, unconfigured} = Project.read(@project)
    assert {:ok, pid} = Project.open_session(unconfigured, "quiet")

    [constructive, cancelled] =
      try do
        for {name, id} <- [
              {"synchronized-timing", "shared"},
              {"synchronized-timing-null", "null"}
            ] do
          path = Path.join(Path.dirname(@policy), "#{name}.experiment.json")
          doc = path |> File.read!() |> Jason.decode!()
          assert {:ok, item} = Project.capture(pid, id, "center", doc)
          item
        end
      after
        Project.close_session(pid)
      end

    assert {:ok, project} =
             Project.new(unconfigured.baseline, [constructive, cancelled], constructive.id)

    assert {:ok, bytes} = Project.encode(project)
    saved_path = Path.join(tmp, "shared.chronos.json")
    spec_path = Path.join(tmp, "shared-plan.json")
    sweep_path = Path.join(tmp, "sweep.json")
    rerun_path = Path.join(tmp, "single.json")
    File.write!(saved_path, bytes)

    for {item, state, corrected} <- [{constructive, "acquired", 128}, {cancelled, "failed", 0}] do
      spec = %{
        "version" => 1,
        "case_id" => item.id,
        "receiver_ids" => ["center"],
        "ticks" => [7, 8],
        "seeds" => [91, 92]
      }

      File.write!(spec_path, Jason.encode!(spec))
      assert :ok = CLI.run(["sweep", saved_path, "--plan", spec_path, "--output", sweep_path])
      report = sweep_path |> File.read!() |> Jason.decode!()
      assert length(report["rows"]) == 4
      preview = report["plan"]
      assert preview["experiment"]["document"]["source_policy"]["version"] == 2
      assert preview["estimate"]["complex_samples"] == 4 * 336
      assert preview["estimate"]["dsp_render_sample_bound"] == 2 * 4 * 336

      first = hd(report["rows"])
      assert first["receiver_report"]["sync_status"] == state
      assert length(first["aligned_samples"]) == corrected
      assert first["source_metrics"]["source_model"] == "cochannel_v2_shared_training"
      assert first["source_metrics"]["expected_interference_power"] == 0.0
      assert first["desired_source_keys"] == ["east", "west"]
      assert first["serving_source_key"] == "west"

      assert :ok = CLI.run([saved_path, "--variant", item.id, "--output", rerun_path])
      single = rerun_path |> File.read!() |> Jason.decode!()
      assert [observation] = single["observations"]
      assert first["experiment_sha256"] == single["experiment"]["sha256"]
      assert first["effective_noise_seed"] == observation["noise_seed"]
      assert first["samples"] == observation["samples"]
      assert first["aligned_samples"] == observation["aligned_samples"]
      assert first["receiver_report"] == observation["receiver_report"]
      assert first["source_metrics"] == observation["metrics"]
    end
  end
end
