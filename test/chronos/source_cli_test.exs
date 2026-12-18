defmodule Chronos.SourceCLITest do
  use ExUnit.Case, async: true

  alias Chronos.{CLI, Project}

  @fixtures Path.expand("../../examples/projects/cochannel", __DIR__)
  @project Path.join(@fixtures, "cochannel.chronos.json")
  @independent Path.join(@fixtures, "independent.experiment.json")
  @aligned Path.join(@fixtures, "independent-timing.experiment.json")
  @synchronized Path.join(@fixtures, "synchronized.experiment.json")

  @tag :tmp_dir
  test "replays the actual pair for two receivers and exports identity, units and exact samples",
       %{tmp_dir: tmp} do
    base = export(tmp, ["--receiver", "center"], "json") |> Jason.decode!()
    desk = export(tmp, ["--receiver", "desk", "--range", "7:8"], "json") |> Jason.decode!()
    assert base["format"] == "chronos-cochannel-result"
    assert base["schema_version"] == 1
    assert base["project"]["sha256"] == digest(@project)
    assert base["experiment"]["sha256"] == digest(@independent)
    assert base["experiment"]["source_policy"]["serving_source_key"] == "west"
    assert base["propagation_model"] == "chronos-propagation-2"

    assert base["settings"]["overridden_by_source_policy"] == [
             "tx_power",
             "tx_gain_dbi",
             "modulation"
           ]

    assert base["case_id"] == "quiet"

    assert [%{"tick" => 7, "receiver_id" => "center", "receiver_key" => "middle"} = middle] =
             base["observations"]

    assert [
             %{"tick" => 7, "receiver_id" => "desk", "receiver_key" => "side"} = side,
             %{"tick" => 8} = later
           ] = desk["observations"]

    assert middle["serving_transmitter_id"] == "tx-west"
    assert middle["desired_source_keys"] == ["west"]
    assert middle["metrics"]["snr_db"] == nil
    assert_in_delta middle["metrics"]["sinr_db"], 0.0, 1.0e-12
    assert side["metrics"]["sinr_db"] > 13.9
    assert side["samples"] != middle["samples"]
    assert later["samples"] != side["samples"]
    assert later["noise_seed"] != side["noise_seed"]
    assert middle["dsp_path_set"]["cap"] == 32
    assert middle["display_path_set"]["cap"] == 64
    assert Enum.map(middle["dsp_path_set"]["paths"], & &1["source_key"]) == ["east", "west"]

    samples = export(tmp, ["--receiver", "center"], "samples-csv") |> csv_rows()
    assert samples |> hd() |> Map.fetch!("experiment_sha256") == digest(@independent)

    assert Enum.map(
             samples,
             &Enum.map([&1["re"], &1["im"]], fn sample -> elem(Float.parse(sample), 0) end)
           ) == middle["samples"]

    assert [%{"snr_db" => "", "sinr_db" => "0.0", "power_unit" => "relative_linear"}] =
             export(tmp, ["--receiver", "center"], "metrics-csv") |> csv_rows()

    doc = export(tmp, ["--receiver", "center"], "markdown")
    assert doc =~ "Chronos cochannel replay"
    assert doc =~ "SNR (dB)"
    assert doc =~ "SINR (dB)"
    assert doc =~ "no_noise"
    assert doc =~ "2/32"
    assert doc =~ digest(@independent)
  end

  @tag :tmp_dir
  test "same selected quiet checkpoint contrasts interference versus coherent signal", %{
    tmp_dir: tmp
  } do
    quiet_independent = export(tmp, [], "json") |> Jason.decode!()
    quiet_coherent = export(tmp, [], "json", @synchronized) |> Jason.decode!()
    [pair] = quiet_independent["observations"]
    [common] = quiet_coherent["observations"]
    assert pair["desired_source_keys"] == ["west"]
    assert common["desired_source_keys"] == ["east", "west"]

    assert_in_delta common["metrics"]["expected_signal_power"],
                    4 * pair["metrics"]["expected_signal_power"],
                    1.0e-12

    assert common["metrics"]["expected_interference_power"] == 0.0
    assert common["metrics"]["sinr_db"] == nil
    assert common["metrics"]["sinr_state"] == "no_interference_or_noise"

    noisy = export(tmp, ["--variant", "noise"], "json") |> Jason.decode!()

    assert [
             %{
               "metrics" => %{"expected_noise_power" => 0.125, "snr_db" => snr, "sinr_db" => sinr}
             }
           ] = noisy["observations"]

    assert is_float(snr) and sinr < snr

    output = Path.join(tmp, "legacy.json")
    assert :ok = CLI.run([@project, "--output", output])
    legacy = output |> File.read!() |> Jason.decode!()
    assert legacy["experiment"] == nil

    assert [
             %{
               "frame" => %{
                 "metrics" => %{"dsp_path_set" => %{"source_policy" => "shared_demo_waveform"}}
               }
             }
           ] = legacy["observations"]

    assert {:ok, project} = Project.read(@project)
    assert {:ok, original} = Project.render(project)
    assert [old] = legacy["observations"]
    assert old["samples"] == Enum.map(original.samples, &Tuple.to_list/1)
  end

  @tag :tmp_dir
  test "takes BER only from the serving packet in a full mixed raw capture", %{tmp_dir: tmp} do
    result = export(tmp, ["--receiver", "desk"], "json", @aligned) |> Jason.decode!()

    assert result["experiment"]["receiver_policy"] == %{
             "mode" => "timing-aligned-1",
             "version" => 1
           }

    assert [run] = result["observations"]
    assert run["sample_count"] == 336
    assert length(run["samples"]) == 336
    assert run["desired_source_keys"] == ["west"]
    assert run["metrics"]["power_estimate_window"] == "full_capture_iid_reference"
    assert run["metrics"]["expected_interference_power"] > 0.0
    assert run["receiver_report"]["receiver_version"] == "timing-aligned-1"
    assert run["receiver_report"]["sync_status"] == "acquired"
    assert run["receiver_report"]["bits_evaluated"] == 128
    assert run["receiver_report"]["bit_errors"] == 0
    assert run["receiver_report"]["uncertainty"]["status"] == "insufficient_independent_trials"
    assert run["receiver_report"]["payload_offset_samples"] == 192
    assert run["samples"] |> Enum.slice(1, 15) |> Enum.any?(&(&1 != [0.0, 0.0]))

    rows = export(tmp, ["--receiver", "desk"], "samples-csv", @aligned) |> csv_rows()
    assert Enum.count(rows) == 336
    assert rows |> Enum.at(192) |> Map.fetch!("sample_index") == "192"

    assert [%{"receiver_report_json" => report}] =
             export(tmp, ["--receiver", "desk"], "metrics-csv", @aligned) |> csv_rows()

    assert Jason.decode!(report) == run["receiver_report"]

    assert export(tmp, ["--receiver", "desk"], "markdown", @aligned) =~
             "Receiver report at tick 7"
  end

  @tag :tmp_dir
  test "does not overwrite a project or sidecar, and names unsupported coexistence", %{
    tmp_dir: tmp
  } do
    edited = Path.join(tmp, "combined.json")
    valid = File.read!(@independent)

    data =
      @synchronized
      |> File.read!()
      |> Jason.decode!()
      |> Map.put("receiver_policy", %{"version" => 1, "mode" => "timing-aligned-1"})

    File.write!(edited, Jason.encode!(data))
    output = Path.join(tmp, "keep.json")
    File.write!(output, "keep")

    assert {:error, %{field: "experiment.receiver_policy", status: 2}} =
             CLI.run([@project, "--experiment", edited, "--output", output])

    assert File.read!(output) == "keep"

    File.write!(
      edited,
      String.replace(
        valid,
        ~s("format": "chronos-experiment"),
        ~s("format": "chronos-experiment", "format": "chronos-experiment")
      )
    )

    assert {:error, %{field: "experiment", status: 2}} =
             CLI.run([@project, "--experiment", edited, "--output", output])

    assert File.read!(output) == "keep"

    copied = Path.join(tmp, "policy.json")
    File.write!(copied, valid)

    for protected <- [@project, copied] do
      assert {:error, %{field: "output", status: 4}} =
               CLI.run([@project, "--experiment", copied, "--output", protected])
    end

    assert File.read!(copied) == valid
  end

  defp export(tmp, extra, format, policy \\ @independent) do
    output = Path.join(tmp, "result-#{format}")

    assert :ok =
             CLI.run(
               [@project, "--experiment", policy, "--format", format, "--output", output] ++ extra
             )

    File.read!(output)
  end

  defp digest(path), do: :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)

  defp csv_rows(csv) do
    [header | rows] = String.split(csv, "\r\n", trim: true)
    keys = String.split(header, ",")
    Enum.map(rows, fn line -> Map.new(Enum.zip(keys, scan_row(line, "", [], false))) end)
  end

  defp scan_row(<<>>, last, fields, false), do: Enum.reverse([last | fields])

  defp scan_row(<<?", ?", rest::binary>>, field, fields, true),
    do: scan_row(rest, field <> ~s("), fields, true)

  defp scan_row(<<?", rest::binary>>, field, fields, quote?),
    do: scan_row(rest, field, fields, !quote?)

  defp scan_row(<<?,, rest::binary>>, field, fields, false),
    do: scan_row(rest, "", [field | fields], false)

  defp scan_row(<<char, rest::binary>>, field, fields, quote?),
    do: scan_row(rest, field <> <<char>>, fields, quote?)
end
