defmodule Chronos.Sweep.RFResult do
  @moduledoc false

  alias Chronos.{Metrics, Project}

  def engine(%{frame: frame}), do: frame.metrics.radio.engine
  def engine(%{engine: engine}), do: engine

  def row(%{frame: frame, samples: samples}) do
    radio = frame.metrics.radio
    capture = frame.dsp.raw_receiver_capture

    measurement =
      radio
      |> Map.take(~w(power_unit path_power_sum expected_clean_signal_power observed_block_power
                    expected_noise_power estimated_snr_db selection_snr_db snr_state
                    sample_rate_hz interval_s estimator)a)
      |> Map.merge(%{
        path_count: frame.metrics.path_count,
        sample_power_linear: frame.metrics.received_power,
        observed_power_window: "nominal_payload_before_correction",
        payload_offset_samples: capture.payload_offset_samples,
        receiver_model: frame.metrics.receiver.receiver_version,
        modulation: frame.metrics.modulation,
        snr_db: radio.estimated_snr_db,
        sinr_db: nil,
        sinr_state: "unsupported"
      })
      |> score(frame.metrics.receiver, length(capture.samples))

    %{
      time_s: frame.time_s,
      effective_noise_seed: frame.effective_seed,
      engine: Project.engine_provenance(radio.engine),
      engine_state: "rendered",
      source_ids: for(%{type: "tx", id: id} <- frame.nodes, do: id),
      measurement: measurement,
      receiver_report: frame.metrics.receiver,
      samples: capture.samples,
      payload_window_samples: Enum.map(samples, &Tuple.to_list/1)
    }
    |> json()
  end

  def row(observation) do
    metrics = observation.metrics
    policy = observation.policy
    serving = Enum.find(policy["sources"], &(&1["key"] == observation.serving_source_key))

    measurement =
      metrics
      |> Map.take(~w(power_unit expected_signal_power expected_interference_power
                    expected_noise_power observed_block_power snr_db snr_state sinr_db sinr_state
                    ratio_unit estimator full_scene_ratio_state)a)
      |> Map.merge(%{
        path_count: observation.dsp_path_set.count,
        sample_rate_hz: observation.sample_rate_hz,
        sample_power_linear: Metrics.received_power(observation.samples),
        observed_power_window: "full_capture_before_correction",
        receiver_model: metrics.receiver_model,
        modulation: serving["modulation"]
      })
      |> score(observation.receiver_report, observation.sample_count)

    %{
      time_s: observation.time_s,
      effective_noise_seed: observation.noise_seed,
      engine: if(observation.engine, do: Project.engine_provenance(observation.engine)),
      engine_state: if(observation.engine, do: "rendered", else: "not_exercised"),
      source_ids: Enum.map(policy["sources"], & &1["node_id"]),
      desired_source_keys: observation.desired_source_keys,
      serving_policy: observation.serving_policy,
      measurement: measurement,
      source_metrics: metrics,
      receiver_report: observation.receiver_report,
      samples: Enum.map(observation.samples, &Tuple.to_list/1),
      aligned_samples: Enum.map(observation.aligned_samples, &Tuple.to_list/1)
    }
    |> json()
  end

  defp score(metrics, nil, count) do
    Map.merge(metrics, %{
      complex_sample_count: count,
      ber_status: "unsupported",
      ber: nil,
      sync_status: "not_supported",
      trials: 0,
      bits_evaluated: nil,
      bit_errors: nil,
      bits_discarded: nil,
      symbols_evaluated: nil,
      symbols_discarded: nil
    })
  end

  defp score(metrics, report, count) do
    score = Map.take(report, ~w(ber sync_status sync_failure trials bits_evaluated bit_errors
                                bits_discarded symbols_evaluated symbols_discarded)a)

    metrics
    |> Map.merge(score)
    |> Map.put(:complex_sample_count, count)
    |> Map.put(:ber_status, if(is_number(report.ber), do: "evaluated", else: "unavailable"))
  end

  def summary(rows) do
    measurements = Enum.map(rows, & &1["measurement"])

    %{
      acquired_seeds: seeds(rows, "acquired"),
      failed_sync_seeds: seeds(rows, "failed"),
      ber_unavailable_seeds:
        for(row <- rows, row["measurement"]["ber_status"] != "evaluated", do: row["seed"]),
      bits_evaluated: sum_present(measurements, "bits_evaluated"),
      bits_discarded: sum_present(measurements, "bits_discarded"),
      bit_errors: sum_present(measurements, "bit_errors")
    }
  end

  defp seeds(rows, status) do
    for row <- rows, row["measurement"]["sync_status"] == status, do: row["seed"]
  end

  defp sum_present(rows, key) do
    case for(row <- rows, is_integer(row[key]), do: row[key]) do
      [] -> nil
      numbers -> Enum.sum(numbers)
    end
  end

  defp json(document), do: document |> Jason.encode!() |> Jason.decode!()
end
