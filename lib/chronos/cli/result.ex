defmodule Chronos.CLI.Result do
  @moduledoc false

  alias Chronos.{DSP, Export, Project, RunState}

  @schema_version 1
  @aligned_schema_version 2
  @aligned_fields ~w(receiver_version sync_status sync_failure trials symbols_evaluated symbols_discarded bits_evaluated bits_discarded bit_errors first_significant_lag_samples dominant_lag_samples fractional_delay_samples phase_rad)a
  @aligned_limitations [
    "Illustrative propagation and noise models, not field calibration.",
    "Raw I/Q uses renderer amplitude units, not dBm. The nominal payload window is not timing-corrected.",
    "One preamble-trained static, uncoded demonstration per tick; one block cannot establish an underlying error probability.",
    "Empty BER means payload symbols could not be evaluated. It does not mean zero errors.",
    "Frame paths are for display; the radio measurements use the selected receiver's bounded DSP path set."
  ]
  @limitations [
    "Illustrative propagation and noise models, not field calibration.",
    "Raw I/Q uses renderer amplitude units in every link-budget mode; it is not dBm.",
    "Bit error rate describes this finite test block and receiver, not a coded or synchronized radio.",
    "Frame paths are for display; the radio measurements use the receiver's bounded DSP path set."
  ]
  @identity_columns ~w(result_schema_version project_schema_version project_sha256 case_id_json receiver_id_json tick time_s base_seed effective_noise_seed model_version app_version engine engine_version source_ids_json channel_model_json estimator)
  @radio_fields [
    :modulation,
    :path_count,
    :ber,
    :power_unit,
    :path_power_sum,
    :expected_clean_signal_power,
    :observed_block_power,
    :expected_noise_power,
    :noise_model,
    :estimated_snr_db,
    :selection_snr_db,
    :snr_state,
    :sample_count,
    :sample_rate_hz,
    :interval_s
  ]

  def new(project, digest, selected, observations) do
    observations = Enum.map(observations, &observation/1)
    aligned = Enum.any?(observations, &aligned?/1)

    %{
      schema_version: if(aligned, do: @aligned_schema_version, else: @schema_version),
      project: %{
        schema_version: Project.schema_version(project),
        sha256: digest,
        active_case_id: project.active_variant,
        case_ids: Enum.map([project.baseline | project.variants], & &1.id)
      },
      case: %{
        id: selected.id,
        checkpoint_tick: selected.settings.tick,
        provenance: selected.provenance,
        settings: RunState.effective_settings(selected.settings)
      },
      model_version: Project.model_version(project),
      precision: %{
        replay: Project.precision(),
        sample_serialization: "round-trip decimal numbers"
      },
      units: %{time_s: "s", ber: "fraction", sample_amplitude: "renderer_amplitude"},
      limitations: if(aligned, do: @aligned_limitations, else: @limitations),
      observations: observations
    }
  end

  defp observation(%{frame: frame, samples: samples}) do
    %{
      tick: frame.tick,
      receiver_id: frame.metrics.rx_id,
      effective_noise_seed: frame.effective_seed,
      source_ids: for(%{type: "tx", id: id} <- frame.nodes, do: id),
      engine: DSP.provenance(frame.metrics.radio.engine),
      frame: frame,
      samples: samples
    }
  end

  def encode(result, :json) do
    data =
      update_in(result.observations, fn observations ->
        Enum.map(observations, fn observation ->
          Map.update!(observation, :samples, fn samples ->
            Enum.map(samples, fn {re, im} -> [re, im] end)
          end)
        end)
      end)

    [Jason.encode!(data), "\n"]
  end

  def encode(result, :metrics_csv) do
    header =
      @identity_columns ++
        Enum.map(@radio_fields, &to_string/1) ++
        ~w(display_path_count link_budget_mode checkpoint_tick settings_json limitations_json dsp_path_set_json display_path_sets_json)

    header =
      if aligned_result?(result) do
        header ++
          Enum.map(@aligned_fields, &to_string/1) ++ ~w(receiver_report_json experiment_sha256)
      else
        header
      end

    limitations = Jason.encode!(result.limitations)

    [
      csv_row(header),
      for run <- result.observations do
        metrics = run.frame.metrics
        radio = metrics.radio
        settings = put_in(result.case.settings, [:values, :tick], run.tick)

        csv_row(
          identity(result, run) ++
            Enum.map(@radio_fields, fn field -> Map.get(radio, field, Map.get(metrics, field)) end) ++
            [
              length(run.frame.paths),
              metrics.link_budget_mode,
              result.case.checkpoint_tick,
              Jason.encode!(settings),
              limitations,
              Jason.encode!(metrics.dsp_path_set),
              Jason.encode!(run.frame.display_path_sets)
            ] ++ aligned_metrics(result, run)
        )
      end
    ]
  end

  def encode(result, :samples_csv) do
    aligned = aligned_result?(result)
    header = @identity_columns ++ ~w(sample_index re im amplitude_unit)

    header =
      if aligned,
        do: header ++ ~w(receiver_version nominal_payload_offset_samples experiment_sha256),
        else: header

    [
      csv_row(header),
      for run <- result.observations do
        identity = identity(result, run)

        if aligned do
          capture = run.frame.dsp.raw_receiver_capture

          for {[re, im], index} <- Enum.with_index(capture.samples) do
            csv_row(
              identity ++
                [
                  index,
                  re,
                  im,
                  capture.amplitude_unit,
                  run.frame.metrics.receiver.receiver_version,
                  capture.payload_offset_samples,
                  experiment_digest(result)
                ]
            )
          end
        else
          for {{re, im}, index} <- Enum.with_index(run.samples) do
            csv_row(identity ++ [index, re, im, "renderer_amplitude"])
          end
        end
      end
    ]
  end

  def encode(result, :markdown) do
    first = hd(result.observations)

    [
      "# Chronos replay\n\n",
      "- Result schema: ",
      to_string(result.schema_version),
      "\n",
      "- Project schema: ",
      to_string(result.project.schema_version),
      "\n",
      "- Project SHA-256: `",
      result.project.sha256,
      "`\n",
      "- Case: ",
      inline(result.case.id),
      "\n",
      "- Saved tick: ",
      to_string(result.case.checkpoint_tick),
      "\n",
      "- Receiver: ",
      inline(first.receiver_id),
      "\n",
      receiver_model_line(first),
      "- Transmitters: ",
      Enum.map_intersperse(first.source_ids, ", ", &inline/1),
      "\n",
      "- Model: ",
      inline(result.model_version),
      "\n",
      "- Channel: ",
      inline(Jason.encode!(first.frame.metrics.radio.channel_model)),
      "\n",
      "- Estimate algorithm: ",
      inline(first.frame.metrics.radio.estimator),
      "\n",
      "- App: ",
      inline(first.engine["app_version"]),
      "\n",
      "- DSP: ",
      inline(first.engine["engine"]),
      " ",
      inline(first.engine["engine_version"]),
      "\n",
      "- Base seed: ",
      to_string(result.case.settings.values.seed),
      "\n\n",
      "| Tick | Time (s) | Noise seed | DSP paths | Display paths | Modulation | BER (fraction) | Path power sum | Clean signal estimate | Noisy block power | Noise reference | Power unit | Estimated SNR (dB) | Auto selection SNR (dB) | SNR state |\n",
      "|---:|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---:|---|\n",
      Enum.map(result.observations, &markdown_observation/1),
      aligned_markdown(result),
      "\n## Path attribution\n\n",
      "DSP paths below are in render order. Paths are from the shared demo waveform, not independently configured interferers. ",
      "The display search uses a separate cap. Unknown means the search stopped before it could count all omissions.\n\n",
      Enum.map(result.observations, &markdown_path_set/1),
      "\n## Effective settings at the saved tick\n\n",
      "| Setting | Value | Unit |\n|---|---|---|\n",
      for(
        {key, value} <- Enum.sort(result.case.settings.values),
        do: md_row([key, inline(value), Map.get(result.case.settings.units, key)])
      ),
      "\n## Limitations\n\n",
      Enum.map(result.limitations, &["- ", &1, "\n"]),
      "\nUse the JSON or samples CSV export for exact I/Q values. Blank cells are unavailable.\n"
    ]
  end

  defp receiver_model_line(%{frame: %{metrics: %{receiver: %{receiver_version: version}}}}),
    do: ["- Receiver model: ", inline(version), "\n"]

  defp receiver_model_line(_run), do: []

  defp aligned_result?(result), do: result.schema_version == @aligned_schema_version

  defp aligned?(%{frame: %{metrics: %{receiver: %{receiver_version: version}}}}),
    do: version == Chronos.Receiver.Aligned.version()

  defp aligned?(_run), do: false

  defp experiment_digest(result), do: get_in(result, [:experiment, :sha256])

  defp aligned_metrics(result, run) do
    if aligned_result?(result) do
      receiver = run.frame.metrics.receiver

      Enum.map(@aligned_fields, &Map.get(receiver, &1)) ++
        [Jason.encode!(receiver), experiment_digest(result)]
    else
      []
    end
  end

  defp aligned_markdown(result) do
    if aligned_result?(result) do
      [
        "\n## Timing-aligned receiver\n\n",
        if(digest = experiment_digest(result),
          do: ["- Experiment policy SHA-256: ", inline(digest), "\n"],
          else: []
        ),
        "- One trial per selected tick (effective noise seed = base seed + tick). ",
        "Do not combine different worlds/ticks into one confidence interval.\n",
        "- Full pre-correction I/Q is in the samples CSV and JSON raw receiver capture. ",
        "The ordinary I/Q view is the uncorrected nominal payload window.\n\n",
        "| Tick | Sync | Reason | Trials | Symbols evaluated | Symbols discarded | Bits evaluated | Bit errors | First lag (samples) | Fractional estimate (samples) | Phase (rad) | Timing fit | Uncertainty |\n",
        "|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---|\n",
        for run <- result.observations do
          receiver = run.frame.metrics.receiver

          md_row([
            run.tick,
            receiver.sync_status,
            receiver.sync_failure,
            receiver.trials,
            receiver.symbols_evaluated,
            receiver.symbols_discarded,
            receiver.bits_evaluated,
            receiver.bit_errors,
            Map.get(receiver, :first_significant_lag_samples),
            Map.get(receiver, :fractional_delay_samples),
            Map.get(receiver, :phase_rad),
            Map.get(receiver, :timing_model),
            receiver.uncertainty.status
          ])
        end
      ]
    else
      []
    end
  end

  defp identity(result, run) do
    [
      result.schema_version,
      result.project.schema_version,
      result.project.sha256,
      Jason.encode!(result.case.id),
      Jason.encode!(run.receiver_id),
      run.tick,
      run.frame.time_s,
      result.case.settings.values.seed,
      run.effective_noise_seed,
      result.model_version,
      run.engine["app_version"],
      run.engine["engine"],
      run.engine["engine_version"],
      Jason.encode!(run.source_ids),
      Jason.encode!(run.frame.metrics.radio.channel_model),
      run.frame.metrics.radio.estimator
    ]
  end

  defp csv_row(fields), do: [Enum.map_intersperse(fields, ",", &csv_field/1), "\r\n"]
  defp csv_field(value) when is_float(value), do: number(value)
  defp csv_field(value), do: Export.escape_field(value)

  defp markdown_observation(run) do
    metrics = run.frame.metrics
    radio = metrics.radio

    md_row([
      run.tick,
      run.frame.time_s,
      run.effective_noise_seed,
      metrics.path_count,
      length(run.frame.paths),
      metrics.modulation,
      metrics.ber,
      radio.path_power_sum,
      radio.expected_clean_signal_power,
      radio.observed_block_power,
      radio.expected_noise_power,
      radio.power_unit,
      radio.estimated_snr_db,
      radio.selection_snr_db,
      radio.snr_state
    ])
  end

  defp markdown_path_set(run) do
    set = run.frame.metrics.dsp_path_set

    [
      "### Tick ",
      to_string(run.tick),
      "\n\n",
      "- DSP: ",
      path_summary(set),
      "\n",
      for(
        display <- run.frame.display_path_sets,
        do: ["- Display ", inline(display.receiver_id), ": ", path_summary(display), "\n"]
      ),
      "\n| Path ID | Source | Receiver | Kind | Delay (s) | Gain (linear) | Doppler (Hz) | Phase (rad) |\n",
      "|---|---|---|---|---:|---:|---:|---:|\n",
      for path <- set.paths do
        md_row([
          inline(path.id),
          inline(path.tx_id),
          inline(path.rx_id),
          path.kind,
          path.delay_s,
          path.gain,
          path.doppler_hz,
          path.phase_rad
        ])
      end,
      "\n"
    ]
  end

  defp path_summary(set) do
    omitted = if is_nil(set.omitted_count), do: "unknown", else: to_string(set.omitted_count)
    "#{set.count}/#{set.cap} (#{set.truncation}; #{omitted} omitted)"
  end

  defp md_row(values), do: ["| ", Enum.map_intersperse(values, " | ", &md_cell/1), " |\n"]
  defp md_cell(value) when is_float(value), do: number(value)
  defp md_cell(nil), do: ""
  defp md_cell(value), do: value |> to_string() |> String.replace("|", "&#124;")

  defp inline(value) do
    value =
      value
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
      |> String.replace("`", "&#96;")
      |> String.replace(~r/[\r\n]/, " ")

    "<code>" <> value <> "</code>"
  end

  defp number(value), do: :erlang.float_to_binary(value, [:short])
end
