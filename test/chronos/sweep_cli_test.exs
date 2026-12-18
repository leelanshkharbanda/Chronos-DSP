defmodule Chronos.SweepCLITest do
  use ExUnit.Case, async: false

  alias Chronos.CLI

  @project Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)
  @specification Path.expand("../../examples/sweeps/wall-material-carrier.json", __DIR__)

  @tag :tmp_dir
  test "previews without side effects and rejects unsafe output/plan operands", %{tmp_dir: tmp} do
    preview = Path.join(tmp, "preview.json")
    args = ["sweep", @project, "--plan", @specification]

    assert :ok = CLI.run(args ++ ["--dry-run", "--output", preview])

    assert %{"case_count" => 24, "estimate" => %{"world_tick_steps" => 12}} =
             preview |> File.read!() |> Jason.decode!()

    assert {:error, %{status: 2, field: "checkpoint"}} = CLI.run(args ++ ["--resume"])

    assert {:error, %{status: 2, field: "options"}} =
             CLI.run(args ++ ["--plan", @specification])

    project_bytes = File.read!(@project)
    plan_bytes = File.read!(@specification)

    for protected <- [@project, @specification] do
      assert {:error, %{status: 4, field: "output"}} =
               CLI.run(args ++ ["--dry-run", "--output", protected])
    end

    assert File.read!(@project) == project_bytes
    assert File.read!(@specification) == plan_bytes

    checkpoint = Path.join(tmp, "checkpoint")

    assert {:error, %{status: 4, field: "output"}} =
             CLI.run(
               args ++
                 ["--checkpoint", checkpoint, "--output", Path.join(checkpoint, "result.json")]
             )

    refute File.exists?(checkpoint)
  end

  @tag :tmp_dir
  test "named power CLI writes distinct policy groups and cold resume keeps completed rows", %{
    tmp_dir: tmp
  } do
    project = Path.expand("../../examples/sweeps/configured-rf.chronos.json", __DIR__)
    spec = Path.join(tmp, "power.json")

    File.write!(
      spec,
      ~s({"version":1,"case_id":"configured-wall","tx_source_key":"west","tx_power_dbm":[0,25],"seeds":[91,92]})
    )

    checkpoint = Path.join(tmp, "points")
    output = Path.join(tmp, "result")
    File.write!(output, "previous result")
    args = ["sweep", project, "--plan", spec, "--checkpoint", checkpoint, "--output", output]
    completed = fn -> Path.wildcard(Path.join(checkpoint, "case-*.json")) end

    assert {:error, %{status: 130}} =
             CLI.run(args, cancelled?: fn -> length(completed.()) == 2 end)

    assert File.read!(output) == "previous result"
    originals = Map.new(completed.(), &{&1, File.read!(&1)})
    assert map_size(originals) == 2

    assert :ok = CLI.run(args ++ ["--resume"])
    assert %{"rows" => rows, "summaries" => summaries} = output |> File.read!() |> Jason.decode!()

    assert Enum.map(rows, &{&1["index"], &1["tx_power_dbm"], &1["seed"]}) ==
             [{1, 0, 91}, {2, 0, 92}, {3, 25, 91}, {4, 25, 92}]

    assert Enum.all?(originals, fn {name, bytes} -> File.read!(name) == bytes end)

    assert Enum.map(
             summaries,
             &{&1["tx_power_dbm"], &1["successful_seeds"], &1["complex_sample_count"]}
           ) ==
             [{0, [91, 92], 672}, {25, [91, 92], 672}]

    [low, high] = Enum.map(summaries, & &1["experiment_sha256"])
    assert Enum.map(rows, & &1["experiment_sha256"]) == [low, low, high, high]
    assert low != high

    for {format, digests} <- [{"rows-csv", [low, low, high, high]}, {"summary-csv", [low, high]}] do
      assert :ok = CLI.run(args ++ ["--inspect", "--format", format])
      [header | lines] = File.read!(output) |> String.split("\r\n", trim: true)
      assert String.ends_with?(header, ",tx_power_dbm,tx_source_key_json")
      assert length(lines) == length(digests)

      for {line, digest} <- Enum.zip(lines, digests) do
        assert line =~ ",#{digest},"
        assert String.ends_with?(line, ~s(,"""west"""))
      end
    end
  end
end
