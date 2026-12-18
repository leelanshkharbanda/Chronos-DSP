defmodule Chronos.Sweep.Results do
  @moduledoc """
  Ordered raw rows and descriptive across-seed summaries. Raw sample power
  is summarized in linear units; no dBm values are averaged.
  """

  alias Chronos.{Export, Modem, Project}
  alias Chronos.Sweep.Plan

  @axes [:material, :carrier_hz, :receiver_id, :tick]
  @radio_fields ~w(power_unit path_power_sum expected_clean_signal_power observed_block_power
                   expected_noise_power estimated_snr_db selection_snr_db snr_state path_count
                   sample_rate_hz interval_s estimator)a

  def new(plan, engine, status, progress, rows) do
    %{
      schema_version: 1,
      plan: Plan.preview(plan),
      engine: engine,
      status: status,
      progress: progress,
      rows: rows,
      summaries: summarize(plan, rows),
      limitations: [
        "Illustrative teaching model; not field calibration.",
        "Block BER is not a probability claim. Zero observed errors do not establish zero error probability.",
        "Across-seed sample standard deviations are descriptive, not confidence intervals. Fewer than two successful seeds give no spread estimate."
      ]
    }
  end

  def row(plan, input, %{frame: frame, samples: samples}) do
    metrics = frame.metrics
    radio = metrics.radio
    sample_count = length(samples)

    bits =
      sample_count *
        Enum.find_value(Modem.schemes(), 0, fn scheme ->
          if to_string(scheme) == metrics.modulation, do: Modem.bits_per_symbol(scheme)
        end)

    row_header(plan, input)
    |> Map.merge(%{
      "status" => "ok",
      "effective_noise_seed" => frame.effective_seed,
      "time_s" => frame.time_s,
      "engine" => Project.engine_provenance(radio.engine),
      "source_ids" => for(%{type: "tx", id: id} <- frame.nodes, do: id),
      "measurement" =>
        Map.take(Map.merge(radio, %{path_count: metrics.path_count}), @radio_fields)
        |> stringify_keys()
        |> Map.merge(%{
          "sample_power_linear" => metrics.received_power,
          "ber" => metrics.ber,
          "modulation" => metrics.modulation,
          "complex_sample_count" => sample_count,
          "bits_evaluated" => bits,
          "bit_errors" => round(metrics.ber * bits)
        }),
      "samples" => Enum.map(samples, &Tuple.to_list/1)
    })
  end

  def failed_row(plan, input, error) do
    Map.merge(row_header(plan, input), %{
      "status" => "error",
      "error" => %{
        "code" => to_string(error.code),
        "field" => error.field,
        "message" => String.slice(error.message, 0, 512)
      }
    })
  end

  def encode(result, :json), do: [Jason.encode!(result), "\n"]

  def encode(result, :rows_csv) do
    fields =
      ~w(index id material carrier_hz receiver_id tick seed effective_noise_seed time_s status)

    measures =
      ~w(sample_power_linear observed_block_power power_unit ber modulation complex_sample_count bits_evaluated bit_errors)

    prefix = [
      result.plan.plan_id,
      Jason.encode!(result.plan.source_case_id),
      result.status,
      result.engine["engine"]
    ]

    [
      csv(
        ~w(plan_id source_case_id_json sweep_status engine) ++
          List.replace_at(fields, 4, "receiver_id_json") ++
          measures ++ ~w(differences_json error_json) ++ studio_headers(result)
      ),
      for row <- result.rows do
        values =
          Enum.map(fields, fn
            "receiver_id" -> Jason.encode!(row["receiver_id"])
            field -> row[field]
          end)

        csv(
          prefix ++
            values ++
            Enum.map(measures, &get_in(row, ["measurement", &1])) ++
            [
              Jason.encode!(row["differences_from_source"]),
              if(row["error"], do: Jason.encode!(row["error"]))
            ] ++ studio_values(result)
        )
      end
    ]
  end

  def encode(result, :summary_csv) do
    [
      csv(
        ~w(plan_id sweep_status engine material carrier_hz receiver_id_json tick requested_seeds_json
        successful_seeds_json failed_seeds_json complex_sample_count sample_power_linear_mean
        sample_power_linear_sample_sd block_ber_mean block_ber_sample_sd) ++
          studio_headers(result)
      ),
      for row <- result.summaries do
        csv(
          [
            result.plan.plan_id,
            result.status,
            result.engine["engine"],
            row.material,
            row.carrier_hz,
            Jason.encode!(row.receiver_id),
            row.tick,
            Jason.encode!(row.requested_seeds),
            Jason.encode!(row.successful_seeds),
            Jason.encode!(row.failed_seeds),
            row.complex_sample_count,
            row.sample_power_linear.mean,
            row.sample_power_linear.sample_sd,
            row.block_ber.mean,
            row.block_ber.sample_sd
          ] ++ studio_values(result)
        )
      end
    ]
  end

  @studio_fields ~w(project_id revision generation snapshot_sha256)

  defp studio_headers(%{studio_snapshot: _}), do: @studio_fields ++ ["model_version"]
  defp studio_headers(_), do: []

  defp studio_values(%{studio_snapshot: snapshot, plan: plan}),
    do: Enum.map(@studio_fields, &Map.fetch!(snapshot, &1)) ++ [plan.model_version]

  defp studio_values(_), do: []

  defp csv(fields), do: [Enum.map_intersperse(fields, ",", &Export.escape_field/1), "\r\n"]

  defp row_header(plan, input) do
    plan_inputs = %{
      carrier_hz: plan.source.settings.carrier_freq_hz,
      receiver_id: plan.source.receiver_id,
      tick: plan.source.settings.tick,
      seed: plan.source.settings.seed,
      material: plan.wall && to_string(plan.wall.material)
    }

    differences =
      for {key, source_value} <- plan_inputs,
          next = Map.fetch!(input, key),
          source_value !== next,
          into: %{},
          do: {to_string(key), %{"from" => source_value, "to" => next}}

    input |> stringify_keys() |> Map.put("differences_from_source", differences)
  end

  @doc "Summarizes matched groups from the supplied measured rows."
  def summarize(plan, rows) do
    completed = Map.new(rows, &{&1["id"], &1})
    group = &Map.take(&1, @axes)
    groups = Enum.group_by(plan.runs, group)

    for identity <- plan.runs |> Enum.map(group) |> Enum.uniq(),
        runs = Map.fetch!(groups, identity) do
      seen = runs |> Enum.map(&completed[&1.id]) |> Enum.reject(&is_nil/1)
      good = Enum.filter(seen, &(&1["status"] == "ok"))
      samples = Enum.sum(Enum.map(good, & &1["measurement"]["complex_sample_count"]))

      Map.merge(identity, %{
        requested_seeds: Enum.map(runs, & &1.seed),
        successful_seeds: Enum.map(good, & &1["seed"]),
        failed_seeds: for(%{"status" => "error", "seed" => seed} <- seen, do: seed),
        complex_sample_count: samples,
        sample_power_linear: stats(good, "sample_power_linear"),
        block_ber: stats(good, "ber")
      })
    end
  end

  defp stats([], _key), do: %{n: 0, mean: nil, sample_sd: nil}

  defp stats(rows, key) do
    values = Enum.map(rows, & &1["measurement"][key])
    n = length(values)
    # Update the mean before the sum of squared deviations to avoid subtracting
    # nearly equal powers, including when repeated seeds produce identical data.
    {mean, m2, _} =
      Enum.reduce(values, {0.0, 0.0, 0}, fn value, {mean, m2, i} ->
        delta = value - mean
        next_mean = mean + delta / (i + 1)
        {next_mean, m2 + delta * (value - next_mean), i + 1}
      end)

    %{n: n, mean: mean, sample_sd: if(n > 1, do: :math.sqrt(max(0.0, m2) / (n - 1)))}
  end

  defp stringify_keys(map), do: Map.new(map, fn {key, value} -> {Atom.to_string(key), value} end)
end
