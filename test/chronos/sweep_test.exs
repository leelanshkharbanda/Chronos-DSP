defmodule Chronos.SweepTest do
  use ExUnit.Case, async: false

  alias Chronos.{DSP, Project, Sweep, World}
  alias Chronos.Sweep.{Checkpoint, Plan}

  @fixture Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)

  setup do
    previous = Application.fetch_env(:chronos, :nif_loaded_override)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chronos, :nif_loaded_override, value)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)

    {:ok, project} = Project.read(@fixture)
    source = hd(project.variants)

    world =
      World.add_node(source.checkpoint.world, %World.Node{
        id: "rx2",
        type: :rx,
        pos: {2.0, 0.25, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    source = %{source | checkpoint: %{source.checkpoint | world: world}}
    project = %{project | variants: [source]}
    wall_id = source.checkpoint.world.walls |> Map.keys() |> hd()

    spec = %{
      "version" => 1,
      "case_id" => source.id,
      "wall_id" => to_string(wall_id),
      "materials" => ~w(concrete glass),
      "carrier_hz" => [2_400_000_000, 5_800_000_000],
      "ticks" => [7, 8],
      "seeds" => [1, 19],
      "receiver_ids" => ["rx2", "rx1"]
    }

    %{project: project, spec: spec, wall_id: wall_id}
  end

  test "material/carrier/receiver/tick/seed rows match standalone selected-case replay exactly",
       %{project: project, spec: spec, wall_id: wall_id} do
    backends = if DSP.nif_loaded?(), do: [:native, :reference], else: [:reference]

    for engine <- backends do
      Application.put_env(:chronos, :nif_loaded_override, engine == :native)
      assert {:ok, plan} = Plan.new(project, spec)
      assert {:ok, result} = Sweep.run(plan)

      assert %{status: :completed, progress: %{completed: 32, succeeded: 32, failed: 0}} = result
      assert result.engine["engine"] == to_string(engine)
      assert Enum.map(result.rows, & &1["id"]) == Enum.map(plan.runs, & &1.id)

      at_checkpoint =
        result.rows
        |> Enum.filter(&(&1["receiver_id"] == "rx1" and &1["tick"] == 7 and &1["seed"] == 1))
        |> Map.new(&{{&1["material"], &1["carrier_hz"]}, &1["samples"]})

      assert at_checkpoint[{"concrete", 2_400_000_000}] != at_checkpoint[{"glass", 2_400_000_000}]

      assert at_checkpoint[{"concrete", 2_400_000_000}] !=
               at_checkpoint[{"concrete", 5_800_000_000}]

      for row <- result.rows do
        source = hd(project.variants)

        {:ok, world} =
          World.set_wall_material(
            source.checkpoint.world,
            wall_id,
            String.to_existing_atom(row["material"])
          )

        modified = %{
          source
          | checkpoint: %{source.checkpoint | world: world},
            settings: %{source.settings | carrier_freq_hz: row["carrier_hz"], seed: row["seed"]}
        }

        assert {:ok, expected} =
                 Project.render(%{project | variants: [modified]}, source.id,
                   receiver_id: row["receiver_id"],
                   tick: row["tick"]
                 )

        assert row["samples"] == Enum.map(expected.samples, &Tuple.to_list/1)
        assert row["effective_noise_seed"] == expected.frame.effective_seed
        assert row["measurement"]["sample_power_linear"] == expected.frame.metrics.received_power
        assert row["measurement"]["ber"] == expected.frame.metrics.ber
        assert row["measurement"]["bits_evaluated"] == 256
      end

      assert %{
               material: "concrete",
               carrier_hz: 2_400_000_000,
               receiver_id: "rx2",
               tick: 7,
               complex_sample_count: 256,
               successful_seeds: [1, 19],
               sample_power_linear: %{n: 2, sample_sd: sd}
             } = hd(result.summaries)

      assert sd > 0
    end
  end

  test "cancels at a case boundary and keeps the one completed block", %{
    project: project,
    spec: spec
  } do
    assert {:ok, plan} = Plan.new(project, spec)
    parent = self()

    on_progress = fn
      %{completed: 0}, nil -> :ok
      %{completed: 1}, row -> send(parent, {:cancel, row["id"]})
    end

    cancelled? = fn ->
      receive do
        {:cancel, id} ->
          send(parent, {:cancel, id})
          true
      after
        0 -> false
      end
    end

    assert {:ok, result} = Sweep.run(plan, on_progress: on_progress, cancelled?: cancelled?)
    assert_receive {:cancel, id}

    assert %{status: :cancelled, rows: [%{"id" => ^id}], progress: %{completed: 1, total: 32}} =
             result

    assert hd(result.summaries).sample_power_linear.sample_sd == nil
  end

  @tag :tmp_dir
  test "resumes durable rows in order, detects altered inputs and rejects damaged rows",
       %{project: project, spec: spec, tmp_dir: tmp} do
    assert {:ok, plan} = Plan.new(project, spec)
    path = Path.join(tmp, "sweep")
    assert {:ok, uninterrupted} = Sweep.run(plan)
    parent = self()

    progress = fn counts, _row ->
      if counts.completed == 3, do: send(parent, :cancel)
    end

    cancelled? = fn ->
      receive do
        :cancel ->
          send(parent, :cancel)
          true
      after
        0 -> false
      end
    end

    assert {:ok, interrupted} =
             Sweep.run(plan,
               checkpoint: Checkpoint.new(path, :create),
               on_progress: progress,
               cancelled?: cancelled?
             )

    assert_receive :cancel
    assert %{status: :cancelled, progress: %{completed: 3}} = interrupted
    assert interrupted.rows == Enum.take(uninterrupted.rows, 3)
    assert File.ls!(path) |> Enum.sort() == ~w(case-1.json case-2.json case-3.json manifest.json)

    # A crash while staging the next record must not turn it into a completed one.
    File.write!(Path.join(path, ".pending-interrupted"), "{broken")
    before = File.read!(Path.join(path, "case-1.json"))

    assert {:ok, changed} = Plan.new(project, %{spec | "seeds" => [1, 20]})

    assert {:error, %{field: "checkpoint"}} =
             Sweep.run(changed, checkpoint: Checkpoint.new(path, :resume))

    report = fn counts, row -> send(parent, {counts.completed, row && row["index"]}) end

    assert {:ok, recovered} =
             Sweep.run(plan, checkpoint: Checkpoint.new(path, :resume), on_progress: report)

    assert_receive {3, nil}
    assert_receive {4, 4}
    refute_receive {1, 1}
    assert recovered == uninterrupted
    assert File.read!(Path.join(path, "case-1.json")) == before

    assert {:ok, again} = Sweep.run(plan, checkpoint: Checkpoint.new(path, :resume))
    assert again == recovered

    File.write!(Path.join(path, "case-2.json"), "{malformed")

    assert {:error, %{field: "checkpoint", message: message}} =
             Sweep.run(plan, checkpoint: Checkpoint.new(path, :resume))

    assert message =~ "case 2"
  end

  test "rejects concurrent sweep admission in the same VM", %{project: project, spec: spec} do
    assert {:ok, plan} = Plan.new(project, spec)
    parent = self()

    report = fn
      %{completed: 0}, nil ->
        send(parent, :started)

        receive do
          :release -> :ok
        end

      _, _ ->
        :ok
    end

    task = Task.async(fn -> Sweep.run(plan, on_progress: report, cancelled?: fn -> true end) end)
    assert_receive :started
    assert {:error, %{code: :sweep_busy}} = Sweep.run(plan)
    send(task.pid, :release)
    assert {:ok, %{status: :cancelled}} = Task.await(task)
  end

  test "records a case error and continues without mixing engines", %{
    project: project,
    spec: spec
  } do
    if DSP.nif_loaded?() do
      spec =
        Map.merge(spec, %{
          "materials" => ["glass"],
          "carrier_hz" => [2_400_000_000],
          "receiver_ids" => ["rx1"],
          "ticks" => [7],
          "seeds" => [1, 2, 3]
        })

      assert {:ok, plan} = Plan.new(project, spec)

      report = fn
        %{completed: 1}, _ -> Application.put_env(:chronos, :nif_loaded_override, false)
        %{completed: 2}, _ -> Application.put_env(:chronos, :nif_loaded_override, true)
        _, _ -> :ok
      end

      assert {:ok, result} = Sweep.run(plan, on_progress: report)

      assert %{
               status: :completed_with_errors,
               progress: %{completed: 3, failed: 1, succeeded: 2},
               rows: [
                 %{"seed" => 1, "status" => "ok"},
                 %{"seed" => 2, "status" => "error", "error" => %{"field" => "engine"}},
                 %{"seed" => 3, "status" => "ok"}
               ]
             } = result

      assert [%{successful_seeds: [1, 3], failed_seeds: [2]}] = result.summaries
    end
  end
end
