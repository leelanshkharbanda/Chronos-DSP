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
end
