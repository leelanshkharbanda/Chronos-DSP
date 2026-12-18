defmodule Chronos.Sweep.PowerTest do
  use ExUnit.Case, async: false

  alias Chronos.{DSP, Experiment, Project, Sweep}
  alias Chronos.Sweep.Plan

  @example Path.expand("../../../examples/projects/open-field-wall.chronos.json", __DIR__)
  @configured Path.expand("../../../examples/sweeps/configured-rf.chronos.json", __DIR__)

  test "absolute power sweep grows clean LOS power by 20 dB and matches native individual replays" do
    assert DSP.nif_loaded?(), "This parity test needs the actual native DSP library."
    assert {:ok, project} = Project.read(@example)
    assert {:ok, source} = Project.case_for(project, "baseline")

    spec = %{
      "version" => 1,
      "case_id" => "baseline",
      "tx_power_dbm" => [0, 20],
      "seeds" => [1, 19]
    }

    assert {:ok, plan} = Plan.new(project, spec)
    assert {:ok, %{status: :completed, rows: rows, summaries: summaries}} = Sweep.run(plan)

    assert Enum.map(rows, &{&1["tx_power_dbm"], &1["seed"]}) == [
             {0, 1},
             {0, 19},
             {20, 1},
             {20, 19}
           ]

    {low, high} = {Enum.at(rows, 0), Enum.at(rows, 2)}
    assert low["measurement"]["power_unit"] == "dBm"

    assert_in_delta high["measurement"]["expected_clean_signal_power"] -
                      low["measurement"]["expected_clean_signal_power"],
                    20.0,
                    0.0001

    assert low["differences_from_source"]["tx_power_dbm"] == %{"from" => 10, "to" => 0}
    assert high["effective_noise_seed"] == low["effective_noise_seed"]

    for row <- rows do
      settings = %{source.settings | tx_power: row["tx_power_dbm"], seed: row["seed"]}

      assert {:ok, expected} =
               Project.render(%{project | baseline: %{source | settings: settings}}, "baseline")

      assert row["samples"] == Enum.map(expected.samples, &Tuple.to_list/1)
      assert row["measurement"]["sample_power_linear"] == expected.frame.metrics.received_power
      assert row["engine"]["engine"] == "native"
    end

    assert Enum.map(summaries, &{&1.tx_power_dbm, &1.successful_seeds, &1.sample_power_linear.n}) ==
             [{0, [1, 19], 2}, {20, [1, 19], 2}]
  end

  test "named RF power changes only its bound source and records the effective experiment" do
    assert DSP.nif_loaded?(), "This parity test needs the actual native DSP library."
    assert {:ok, project} = Project.read(@configured)
    assert {:ok, source} = Project.case_for(project, "configured-wall")

    spec = %{
      "version" => 1,
      "case_id" => source.id,
      "tx_source_key" => "west",
      "tx_power_dbm" => [0, 25]
    }

    assert {:ok, plan} = Plan.new(project, spec)
    assert {:ok, %{status: :completed, rows: [low, high] = rows, plan: details}} = Sweep.run(plan)
    assert low["samples"] != high["samples"]
    assert low["serving_source_key"] == "west"
    assert high["serving_source_key"] == "west"
    assert low["effective_noise_seed"] == high["effective_noise_seed"]
    assert low["experiment_sha256"] != high["experiment_sha256"]

    for row <- rows do
      power = row["tx_power_dbm"]
      assert row["tx_source_key"] == "west"

      document =
        update_in(source.experiment, ["source_policy", "sources"], fn sources ->
          Enum.map(sources, fn
            %{"key" => "west"} = item -> Map.put(item, "tx_power_dbm", power)
            other -> other
          end)
        end)

      assert {:ok, expected_policy} =
               Experiment.parse(document, source.checkpoint.world, source.settings.channel_model)

      changed = %{project | variants: [%{source | experiment: document}]}
      assert {:ok, expected} = Project.render(changed, source.id)
      assert row["experiment_sha256"] == expected_policy.sha256
      assert row["samples"] == Enum.map(expected.samples, &Tuple.to_list/1)
      assert row["engine"]["engine"] == "native"

      assert get_in(details.experiment.document, ["source_policy", "sources"]) ==
               get_in(source.experiment, ["source_policy", "sources"])
    end
  end

  test "rejects unbound targets, noninteger and out-of-range power without rendering" do
    assert {:ok, legacy} = Project.read(@example)
    assert {:ok, configured} = Project.read(@configured)
    shared = %{"version" => 1, "case_id" => "baseline"}
    named = %{"version" => 1, "case_id" => "configured-wall"}

    for {project, spec, bad, field} <- [
          {legacy, shared, %{"tx_power_dbm" => [10.5]}, "tx_power_dbm"},
          {legacy, shared, %{"tx_power_dbm" => [31]}, "tx_power_dbm"},
          {legacy, shared, %{"tx_power_dbm" => [10, 10]}, "tx_power_dbm"},
          {legacy, shared, %{"tx_power_dbm" => [10], "tx_source_key" => "west"}, "tx_source_key"},
          {configured, named, %{"tx_power_dbm" => [10]}, "tx_source_key"},
          {configured, named, %{"tx_power_dbm" => [10], "tx_source_key" => "tx-west"},
           "tx_source_key"},
          {configured, named, %{"tx_source_key" => "west"}, "tx_source_key"}
        ] do
      assert {:error, %{field: ^field}} = Plan.new(project, Map.merge(spec, bad))
    end
  end
end
