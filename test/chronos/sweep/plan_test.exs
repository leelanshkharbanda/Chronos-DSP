defmodule Chronos.Sweep.PlanTest do
  use ExUnit.Case, async: true

  alias Chronos.{Project, SimServer}
  alias Chronos.Sweep.{Checkpoint, Plan}

  @fixture Path.expand("../../../examples/projects/open-field-wall.chronos.json", __DIR__)

  setup do
    {:ok, project} = Project.read(@fixture)
    %{project: project}
  end

  test "expands axes in the stated order and estimates only the frozen checkpoint work", %{
    project: project
  } do
    wall_id =
      project.variants
      |> hd()
      |> then(&Map.keys(&1.checkpoint.world.walls))
      |> hd()
      |> to_string()

    spec = %{
      "version" => 1,
      "case_id" => "concrete-wall",
      "wall_id" => wall_id,
      "materials" => ~w(glass concrete),
      "carrier_hz" => [5_800_000_000, 2_400_000_000],
      "receiver_ids" => ["rx1"],
      "ticks" => [9, 7],
      "seeds" => [6, 0]
    }

    assert {:ok, plan} = Plan.new(project, spec)
    assert {:ok, %{id: id, runs: runs}} = Plan.new(project, spec)
    assert plan.id == id
    assert plan.runs == runs

    assert Enum.map(runs, &{&1.material, &1.carrier_hz, &1.receiver_id, &1.tick, &1.seed}) ==
             for(
               material <- ~w(glass concrete),
               hz <- [5_800_000_000, 2_400_000_000],
               tick <- [9, 7],
               seed <- [6, 0],
               do: {material, hz, "rx1", tick, seed}
             )

    assert Enum.map(runs, & &1.id) == Enum.map(1..16, &"#{id}:#{&1}")

    assert %{
             case_count: 16,
             estimate: %{receiver_blocks: 16, complex_samples: 2048, world_tick_steps: 16},
             source_checkpoint_tick: 7,
             wall_id: ^wall_id,
             source_material: "concrete"
           } = Plan.preview(plan)
  end

  @tag :tmp_dir
  test "legacy and current source versions stay distinct in preview and durable manifests", %{
    project: legacy,
    tmp_dir: tmp
  } do
    source = legacy.baseline
    settings = %{source.settings | model_version: "chronos-propagation-2"}
    assert {:ok, pid} = SimServer.start_project(settings, source.checkpoint, source.receiver_id)

    current =
      try do
        assert {:ok, v2} = Project.capture(pid, "baseline", source.receiver_id)
        assert {:ok, variant} = Project.capture(pid, "comparison", source.receiver_id)
        assert {:ok, project} = Project.new(v2, [variant], "baseline")
        project
      after
        Project.close_session(pid)
      end

    for {project, version} <- [
          {legacy, "chronos-propagation-1"},
          {current, "chronos-propagation-2"}
        ] do
      assert {:ok, plan} = Plan.new(project, %{"version" => 1, "case_id" => "baseline"})
      assert Plan.preview(plan).model_version == version
      engine = Project.engine_provenance()
      path = Path.join(tmp, version)
      assert {:ok, %{}} = Checkpoint.open(Checkpoint.new(path, :create), plan, engine)
      manifest = path |> Path.join("manifest.json") |> File.read!() |> Jason.decode!()
      assert manifest["model_version"] == version
      assert {:ok, %{}} = Checkpoint.open(Checkpoint.new(path, :resume), plan, engine)
    end
  end

  test "keeps saved values for omissions and rejects ambiguous or oversized axes", %{
    project: project
  } do
    spec = %{"version" => 1}
    assert {:ok, plan} = Plan.new(project, spec)

    assert [%{seed: 1, tick: 7, receiver_id: "rx1", carrier_hz: 2_400_000_000, material: nil}] =
             plan.runs

    for {params, field} <- [
          {%{"version" => 2}, "version"},
          {%{"case_id" => nil}, "case_id"},
          {%{"path" => "/fake/path"}, "sweep"},
          {%{"materials" => ["glass"]}, "wall_id"},
          {%{"wall_id" => "missing"}, "wall_id"},
          {%{"receiver_ids" => ["tx1"]}, "receiver_ids"},
          {%{"carrier_hz" => [2.4]}, "carrier_hz"},
          {%{"ticks" => [6]}, "ticks"},
          {%{"seeds" => [1, 1]}, "seeds"},
          {%{"seeds" => [4_294_967_296]}, "seeds"},
          {%{"ticks" => [100_000]}, "ticks"},
          {%{"seeds" => Enum.to_list(1..16), "ticks" => Enum.to_list(7..23)}, "axes"}
        ] do
      assert {:error, %{field: ^field}} = Plan.new(project, Map.merge(spec, params))
    end

    assert {:error, %{field: "sweep"}} = Plan.decode_spec(~s({"version":1,"version":1}))

    assert {:error, %{field: "sweep"}} =
             Plan.decode_spec(String.duplicate(" ", Plan.max_spec_bytes() + 1))
  end
end
