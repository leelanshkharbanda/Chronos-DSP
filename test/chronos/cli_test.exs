defmodule Chronos.CLITest do
  use ExUnit.Case, async: true

  alias Chronos.{CLI, Project, RunState, Scenario, SimServer, World}

  @fixture Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)

  @tag :tmp_dir
  test "replays both saved wall cases at the selected tick and writes all four formats", %{
    tmp_dir: tmp
  } do
    assert {:ok, project} = Project.read(@fixture)

    input_hash =
      @fixture |> File.read!() |> then(&:crypto.hash(:sha256, &1)) |> Base.encode16(case: :lower)

    result = fn variant, format ->
      export(tmp, [@fixture, "--variant", variant], format)
    end

    base = result.("baseline", "json") |> Jason.decode!()
    wall = result.("concrete-wall", "json") |> Jason.decode!()
    assert base["project"]["sha256"] == input_hash
    assert base["project"]["case_ids"] == ["baseline", "concrete-wall"]
    assert base["schema_version"] == 1
    assert base["project"]["schema_version"] == 1
    assert base["case"]["settings"]["values"]["seed"] == 1

    assert [%{"tick" => 7, "receiver_id" => "rx1", "source_ids" => ["tx1"]} = before] =
             base["observations"]

    assert [%{"tick" => 7, "receiver_id" => "rx1", "source_ids" => ["tx1"]} = after_wall] =
             wall["observations"]

    assert before["effective_noise_seed"] == 8
    assert after_wall["effective_noise_seed"] == 8
    assert Enum.map(before["frame"]["paths"], & &1["kind"]) == ["los"]

    assert after_wall["frame"]["paths"] |> Enum.map(& &1["kind"]) |> Enum.sort() ==
             ["diffraction", "transmission"]

    assert before["frame"]["nodes"] == after_wall["frame"]["nodes"]
    assert after_wall["engine"]["engine"] == after_wall["frame"]["metrics"]["radio"]["engine"]
    assert after_wall["engine"]["engine_version"] not in ["", nil]
    assert wall["model_version"] == Project.model_version()
    assert wall["model_version"] == after_wall["frame"]["model_version"]

    assert %{
             "receiver_id" => "rx1",
             "cap" => 32,
             "paths" => [first, second],
             "omitted_count" => 0,
             "source_policy" => "shared_demo_waveform"
           } = after_wall["frame"]["metrics"]["dsp_path_set"]

    assert [display] = after_wall["frame"]["display_path_sets"]
    assert display["cap"] == 64
    assert display["path_ids"] == [first["id"], second["id"]]
    assert after_wall["samples"] != before["samples"]
    assert {:ok, expected} = Project.render(project, "concrete-wall")
    assert after_wall["samples"] == Enum.map(expected.samples, &Tuple.to_list/1)
    assert sample_csv(result.("concrete-wall", "samples-csv")) == expected.samples

    metrics = result.("concrete-wall", "metrics-csv")
    assert metrics =~ "expected_clean_signal_power"
    assert metrics =~ "observed_block_power"
    assert metrics =~ "display_path_count"
    assert metrics =~ "finite_block_iid_v1"
    assert metrics =~ ",dBm,"
    assert metrics =~ "dsp_path_set_json"
    assert metrics =~ "display_path_sets_json"
    assert metrics =~ first["id"]

    markdown = result.("concrete-wall", "markdown")
    assert markdown =~ "Clean signal estimate"
    assert markdown =~ "Noisy block power"
    assert markdown =~ "finite_block_iid_v1"
    assert markdown =~ "| dBm |"
    assert markdown =~ "## Path attribution"
    assert markdown =~ "2/32 (complete; 0 omitted)"
    assert markdown =~ "2/64 (complete; 0 omitted)"
    assert markdown =~ first["id"]
  end

  @tag :tmp_dir
  test "preserves nondefault QAM samples at tick zero, fractional delays and a later range for another receiver",
       %{tmp_dir: tmp} do
    {input, project} = statistical_fixture(tmp)
    options = [input, "--receiver", "RX.Second", "--tick", "0"]
    zero = export(tmp, options, "json") |> Jason.decode!()
    settings = zero["case"]["settings"]["values"]
    assert settings["modulation"] == "qam64"
    assert settings["carrier_freq_hz"] == 5_800_000_000
    assert settings["delay_scale"] == 8.75
    assert [sample] = zero["observations"]
    assert sample["tick"] == 0
    assert sample["frame"]["metrics"]["modulation"] == "qam64"
    assert sample["frame"]["metrics"]["radio"]["power_unit"] == "relative_linear"
    assert zero["case"]["id"] == "=run, one"

    metrics = export(tmp, options, "metrics-csv")
    assert metrics =~ "case_id_json"
    assert metrics =~ ~s("""=run, one""")
    assert metrics =~ "relative_linear"
    refute metrics =~ ",dBm,"
    assert sample["frame"]["metrics"]["radio"]["channel_model"]["name"] == "statistical"

    assert Enum.any?(sample["frame"]["paths"], fn path ->
             delay = path["delay_s"] * settings["sample_rate"]
             delay != floor(delay)
           end)

    options = [input, "--receiver", "RX.Second", "--range", "7:9"]
    range = export(tmp, options, "json") |> Jason.decode!()
    assert Enum.map(range["observations"], & &1["tick"]) == [7, 8, 9]
    assert Enum.map(range["observations"], & &1["effective_noise_seed"]) == [30, 31, 32]

    expected =
      for tick <- 7..9 do
        assert {:ok, result} = Project.render(project, nil, receiver_id: "RX.Second", tick: tick)
        result.samples
      end

    assert Enum.map(range["observations"], & &1["receiver_id"]) == List.duplicate("RX.Second", 3)

    assert Enum.map(range["observations"], & &1["samples"]) ==
             Enum.map(expected, fn samples -> Enum.map(samples, &Tuple.to_list/1) end)

    sample_bytes = export(tmp, options, "samples-csv")
    assert sample_bytes =~ "finite_block_iid_v1"
    assert sample_bytes =~ "statistical"
    assert sample_csv(sample_bytes) == List.flatten(expected)
  end

  @tag :tmp_dir
  test "distinguishes invalid input, incompatible schema, and output errors without truncation",
       %{tmp_dir: tmp} do
    valid = Path.join(tmp, "result.json")
    assert :ok = CLI.run([@fixture, "--output", valid])
    good = File.read!(valid)

    for flags <- [
          ~w(--variant nonexistent),
          ~w(--receiver nonexistent),
          ~w(--tick 6),
          ~w(--range 7:71),
          ~w(--tick 7 --range 7:9),
          ~w(--tick 7 --tick 8),
          ~w(--wat)
        ] do
      assert {:error, %{status: 2}} = CLI.run([@fixture, "--output", valid] ++ flags)
      assert File.read!(valid) == good
    end

    assert {:error, %{status: 2, field: "tick", message: message}} =
             CLI.run([@fixture, "--tick", "6"])

    assert message =~ "saved tick 7"

    incompatible = Path.join(tmp, "future.json")
    future = @fixture |> File.read!() |> Jason.decode!() |> Map.put("version", 9_999)
    File.write!(incompatible, Jason.encode!(future))

    assert {:error, %{code: :incompatible_version, status: 3}} =
             CLI.run([incompatible, "--output", valid])

    malformed = Path.join(tmp, "invalid.json")
    File.write!(malformed, "{")

    assert {:error, %{code: :invalid_input, status: 2}} =
             CLI.run([malformed, "--output", valid])

    assert {:error, %{code: :output_failed, status: 4}} =
             CLI.run([@fixture, "--output", Path.join(tmp, "missing/subdir/result.json")])

    assert {:error, %{code: :output_failed, status: 4}} =
             CLI.run([@fixture, "--output", @fixture])

    assert File.read!(valid) == good

    {:ok, read_only} = File.open(valid, [:read, :binary])

    assert {:error, %{code: :output_failed, status: 4}} =
             CLI.run([@fixture], stdout: read_only)

    assert :ok = File.close(read_only)
  end

  @tag :tmp_dir
  test "cancelling a range or a staged write leaves the previous file intact", %{tmp_dir: tmp} do
    output = Path.join(tmp, "result.json")
    File.write!(output, "previous output")

    {:ok, counter} = Agent.start_link(fn -> 0 end)
    cancelled? = fn -> Agent.get_and_update(counter, &{&1 >= 14, &1 + 1}) end

    assert {:error, %{code: :cancelled, status: 130}} =
             CLI.run([@fixture, "--range", "7:70", "--output", output], cancelled?: cancelled?)

    assert File.read!(output) == "previous output"

    assert {:error, %{code: :cancelled, status: 130}} =
             CLI.Output.write(output, @fixture, "staged data", fn -> true end, :stdio)

    assert File.read!(output) == "previous output"
    assert File.ls!(tmp) == ["result.json"]
  end

  defp export(tmp, args, format) do
    output = Path.join(tmp, "#{format} with spaces")
    assert :ok = CLI.run(args ++ ["--format", format, "--output", output])
    File.read!(output)
  end

  defp sample_csv(bytes) do
    [_header | rows] = String.split(bytes, "\r\n", trim: true)

    Enum.map(rows, fn row ->
      [_, im, re | _] = row |> String.split(",") |> Enum.reverse()
      {String.to_float(re), String.to_float(im)}
    end)
  end

  defp statistical_fixture(tmp) do
    assert {:ok, settings} =
             RunState.resolve_settings(%{
               "scenario" => "statistical_tdl",
               "tick" => 0,
               "seed" => 23,
               "link_budget" => "normalized",
               "modulation" => "qam64",
               "carrier_freq_hz" => 5_800_000_000,
               "sample_rate" => 2_400_000.0,
               "delay_scale" => 8.75
             })

    other = %World.Node{
      id: "RX.Second",
      type: :rx,
      pos: {3.0, 0.3, 0.5},
      vel: {0.0, 0.05, 0.0}
    }

    world = settings.scenario |> Scenario.world() |> World.add_node(other)
    {:ok, pid} = SimServer.start_link(RunState.session_opts(%{settings | world: world}))
    assert {:ok, baseline} = Project.capture(pid, "=run, one", "rx1")
    assert {:ok, variant} = Project.capture(pid, "edited", "rx1")
    assert {:ok, project} = Project.new(baseline, [variant], "=run, one")
    assert {:ok, bytes} = Project.encode(project)
    Project.close_session(pid)
    path = Path.join(tmp, "statistical case.chronos.json")
    File.write!(path, bytes)
    {path, project}
  end
end
