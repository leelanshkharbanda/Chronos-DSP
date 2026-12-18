defmodule Chronos.CLI.SourceResult do
  @moduledoc false

  alias Chronos.{DSP, Export, Project, RunState, SourcePolicy}

  @schema_version 1
  @format "chronos-cochannel-result"
  @identity ~w(result_format result_schema_version project_schema_version project_sha256 experiment_schema_version experiment_sha256 propagation_model case_id_json receiver_id_json receiver_key serving_source_key serving_transmitter_id_json tick time_s run_seed noise_seed engine engine_version sample_count sample_rate_hz carrier_freq_hz source_policy_json receiver_policy_json)
  @metrics ~w(expected_signal_power expected_interference_power expected_noise_power observed_block_power power_unit snr_db snr_state sinr_db sinr_state ratio_unit full_scene_ratio_state power_estimate_window)a
  @limitations [
    "Cochannel geometric baseband at one common carrier and one sample per symbol.",
    "Powers and ratios estimate the retained paths for unit-energy, zero-mean IID symbols over this finite block. Observed I/Q power is separate.",
    "Absolute power is illustrative calibrated dBm; relative power is not dBm. A blank ratio is not 0 dB.",
    "No handoff, filtering, coding or field-accuracy claim."
  ]

  def new(project, digest, selected, frames, experiment) do
    effective = RunState.effective_settings(selected.settings)

    %{
      format: @format,
      schema_version: @schema_version,
      project: %{schema_version: Project.schema_version(project), sha256: digest},
      experiment: experiment_identity(experiment),
      propagation_model: Project.model_version(project),
      case_id: selected.id,
      checkpoint_tick: selected.settings.tick,
      settings:
        Map.put(effective, :overridden_by_source_policy, ~w(tx_power tx_gain_dbi modulation)),
      units: %{
        time_s: "s",
        carrier_freq_hz: "Hz",
        sample_rate_hz: "samples/s",
        sample_amplitude: "renderer_amplitude",
        snr: "dB",
        sinr: "dB"
      },
      limitations: @limitations ++ receiver_limitations(experiment),
      observations: Enum.map(frames, &observation/1)
    }
  end

  defp experiment_identity(experiment) do
    identity = %{
      schema_version: 1,
      sha256: experiment.sha256,
      source_policy: experiment.canonical,
      receiver_policy: experiment.receiver_policy
    }

    if experiment[:embedded],
      do: Map.put(identity, :digest_basis, "canonical_embedded_experiment_json"),
      else: identity
  end

  defp receiver_limitations(%{mode: :timing_aligned, canonical: source}) do
    packet =
      if SourcePolicy.shared_timing?(source) do
        "All synchronized sources transmit the same fixed training and seeded payload. Their retained paths add coherently; AWGN is added once at the receiver."
      else
        "Only the serving source sends the fixed training packet. Independent interferers and AWGN are present in the raw capture."
      end

    [
      "SNR and SINR are unit-energy IID reference estimates, not measurements of the packet, training window or post-equalization quality.",
      packet,
      "This timing receiver assumes stationary residuals and a locally static channel over lags 0 through 16. Weak or ambiguous training may yield no decisions.",
      "BER describes the evaluated bits in this capture, not an error probability."
    ]
  end

  defp receiver_limitations(_experiment),
    do: ["No receiver acquisition, equalization or BER in source-only mode."]

  defp observation(frame) do
    frame
    |> Map.drop([:policy, :display])
    |> Map.put(:display_path_set, frame.display.path_set)
    |> Map.update!(:engine, fn
      "mixed" -> %{engine: "mixed"}
      engine -> DSP.provenance(engine)
    end)
  end

  def encode(result, :json) do
    data =
      update_in(result.observations, fn observations ->
        Enum.map(observations, fn observation ->
          observation = Map.update!(observation, :samples, &json_samples/1)

          if Map.has_key?(observation, :aligned_samples),
            do: Map.update!(observation, :aligned_samples, &json_samples/1),
            else: observation
        end)
      end)

    [Jason.encode!(data), "\n"]
  end

  def encode(result, :metrics_csv) do
    header =
      @identity ++
        Enum.map(@metrics, &to_string/1) ++
        ~w(receiver_report_json dsp_path_set_json display_path_set_json settings_json limitations_json)

    [
      csv_row(header),
      for run <- result.observations do
        settings = put_in(result.settings, [:values, :tick], run.tick)

        csv_row(
          identity(result, run) ++
            Enum.map(@metrics, &Map.fetch!(run.metrics, &1)) ++
            [
              Jason.encode!(run.receiver_report),
              Jason.encode!(run.dsp_path_set),
              Jason.encode!(run.display_path_set),
              Jason.encode!(settings),
              Jason.encode!(result.limitations)
            ]
        )
      end
    ]
  end

  def encode(result, :samples_csv) do
    [
      csv_row(@identity ++ ~w(sample_index re im amplitude_unit)),
      for run <- result.observations do
        identity = identity(result, run)

        for {{re, im}, index} <- Enum.with_index(run.samples) do
          csv_row(identity ++ [index, re, im, "renderer_amplitude"])
        end
      end
    ]
  end

  def encode(result, :markdown) do
    first = hd(result.observations)

    [
      "# Chronos cochannel replay\n\n",
      "- Result: ",
      code(result.format),
      " v",
      to_string(result.schema_version),
      "\n",
      "- Project v",
      to_string(result.project.schema_version),
      " SHA-256: ",
      code(result.project.sha256),
      "\n",
      "- Experiment v",
      to_string(result.experiment.schema_version),
      " SHA-256: ",
      code(result.experiment.sha256),
      "\n",
      "- Propagation: ",
      code(result.propagation_model),
      "\n",
      "- Case: ",
      code(result.case_id),
      "\n",
      "- Receiver: ",
      code(first.receiver_id),
      " (key ",
      code(first.receiver_key),
      ")\n",
      "- Serving source: ",
      code(first.serving_transmitter_id),
      " (key ",
      code(first.serving_source_key),
      ", explicitly selected)\n",
      "- Source policy: ",
      code(Jason.encode!(result.experiment.source_policy)),
      "\n",
      "- Receiver policy: ",
      code(Jason.encode!(result.experiment.receiver_policy)),
      "\n",
      "- Receiver/DSP settings: ",
      code(Jason.encode!(result.settings)),
      "\n\n",
      "| Tick | Noise seed | Engine | DSP paths | Display paths | Expected signal | Expected interference | Expected noise | Observed block | Power unit | SNR (dB) | SNR state | SINR (dB) | SINR state | Full scene | Power estimate window |\n",
      "|---:|---:|---|---|---|---:|---:|---:|---:|---|---:|---|---:|---|---|---|\n",
      for run <- result.observations do
        cells =
          [
            run.tick,
            run.noise_seed,
            run.engine && run.engine["engine"],
            path_summary(run.dsp_path_set),
            path_summary(run.display_path_set)
          ] ++
            Enum.map(@metrics -- [:ratio_unit], &Map.fetch!(run.metrics, &1))

        ["| ", Enum.map_intersperse(cells, " | ", &cell/1), " |\n"]
      end,
      for run <- result.observations, run.receiver_report do
        [
          "\n- Receiver report at tick ",
          to_string(run.tick),
          ": ",
          code(Jason.encode!(run.receiver_report)),
          "\n"
        ]
      end,
      "\n## Limits\n\n",
      Enum.map(result.limitations, &["- ", &1, "\n"])
    ]
  end

  defp json_samples(samples), do: Enum.map(samples, &Tuple.to_list/1)

  defp path_summary(set) do
    omitted = if is_nil(set.omitted_count), do: "unknown", else: to_string(set.omitted_count)
    "#{set.count}/#{set.cap} (#{set.truncation}; #{omitted} omitted)"
  end

  defp identity(result, run) do
    [
      result.format,
      result.schema_version,
      result.project.schema_version,
      result.project.sha256,
      result.experiment.schema_version,
      result.experiment.sha256,
      result.propagation_model,
      Jason.encode!(result.case_id),
      Jason.encode!(run.receiver_id),
      run.receiver_key,
      run.serving_source_key,
      Jason.encode!(run.serving_transmitter_id),
      run.tick,
      run.time_s,
      run.run_seed,
      run.noise_seed,
      run.engine && run.engine["engine"],
      run.engine && run.engine["engine_version"],
      run.sample_count,
      run.sample_rate_hz,
      run.carrier_freq_hz,
      Jason.encode!(result.experiment.source_policy),
      Jason.encode!(result.experiment.receiver_policy)
    ]
  end

  defp csv_row(fields), do: [Enum.map_intersperse(fields, ",", &csv_field/1), "\r\n"]
  defp csv_field(value) when is_float(value), do: :erlang.float_to_binary(value, [:short])
  defp csv_field(value), do: Export.escape_field(value)

  defp cell(nil), do: ""
  defp cell(value) when is_float(value), do: :erlang.float_to_binary(value, [:short])
  defp cell(value), do: value |> to_string() |> String.replace("|", "&#124;")

  defp code(value) do
    escaped =
      value
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
      |> String.replace(~r/[\r\n]/, " ")

    "<code>" <> escaped <> "</code>"
  end
end
