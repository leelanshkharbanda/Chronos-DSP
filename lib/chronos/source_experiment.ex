defmodule Chronos.SourceExperiment do
  @moduledoc """
  Renders an explicit, bounded multi-source cochannel experiment at one receiver.
  The existing v1 shared demonstration does not call this module.
  """

  alias Chronos.{
    DSP,
    LinkMeasurement,
    Metrics,
    Packing,
    SampleRate,
    SourcePaths,
    SourcePolicy,
    SourceTraining,
    SourceWaveform
  }

  alias Chronos.Channel.Physics

  @sample_count 128

  @doc """
  Renders 128 complex samples by default. `receiver_mode: :timing_aligned`
  renders a 336-sample training capture for the serving station in independent
  mode or the common waveform in source policy v2.

  `receiver_id` names the scene node. The explicit policy binds that name to a
  stable physical key for seed streams, attribution and replay.
  """
  def render(world, receiver_id, input, opts) do
    receiver_mode = Keyword.get(opts, :receiver_mode, :block)

    with {:ok, policy} <- SourcePolicy.parse(input, world),
         {:ok, receiver} <- select_receiver(policy.receivers, receiver_id),
         :ok <- geometric(opts),
         :ok <- SourcePolicy.validate_receiver(policy, receiver_mode) do
      training =
        SourceTraining.prepare(
          receiver_mode,
          policy,
          Keyword.get(opts, :seed, Chronos.RunState.Options.default_seed()),
          Keyword.fetch!(opts, :tick),
          @sample_count
        )

      {:ok, render_receiver(world, receiver, policy, training, opts)}
    end
  end

  defp select_receiver(receivers, id) when is_binary(id) or is_atom(id) do
    case Enum.find(receivers, &(to_string(&1.node_id) == to_string(id))) do
      nil ->
        {:error, %SourcePolicy.Error{field: "receiver_id", message: "Choose a bound receiver."}}

      item ->
        {:ok, item}
    end
  end

  defp select_receiver(_receivers, _id), do: select_receiver([], nil)

  defp geometric(opts) do
    if Keyword.get(opts, :channel_model, :geometric) == :geometric do
      :ok
    else
      {:error,
       %SourcePolicy.Error{
         field: "channel_model",
         message: "Explicit source policies support the geometric channel only."
       }}
    end
  end

  defp render_receiver(world, receiver, policy, training, opts) do
    opts = opts |> Keyword.put_new(:link_budget, :absolute) |> Physics.validate_opts!()

    sample_rate =
      opts |> Keyword.get(:sample_rate, SampleRate.default()) |> SampleRate.validate!()

    tick = Keyword.fetch!(opts, :tick)
    run_seed = Keyword.get(opts, :seed, Chronos.RunState.Options.default_seed())
    noise_power = Physics.render_noise_power(opts)
    noise_seed = SourceWaveform.noise_seed(receiver.key, run_seed, tick)
    selection = SourcePaths.select(world, receiver, policy.sources, opts, :dsp)
    policy_name = to_string(policy.mode)

    desired_sources =
      case policy.mode do
        :synchronized_shared -> Enum.map(policy.sources, & &1.key)
        :independent -> [policy.serving_source_key]
      end

    waves = waveform_groups(policy, selection.entries)

    {clean, source_powers, engines} =
      Enum.reduce(waves, {zero_samples(training.count), [], []}, fn {key, seed, modulation,
                                                                     entries},
                                                                    {block, powers, engines} ->
        if entries == [] do
          {block, [{key, 0.0} | powers], engines}
        else
          paths = Enum.map(entries, & &1.path)
          packed = Packing.pack_paths(paths)
          tx = transmit_block(training, key, seed, modulation, run_seed, tick)
          {rendered, engine} = DSP.render_rx_block_with_engine(tx, packed, sample_rate, 0.0, 0)

          {sum(block, Packing.unpack_complex!(rendered)),
           [{key, expected_power(packed, sample_rate, training.count)} | powers],
           [engine | engines]}
        end
      end)

    {samples, engines} = add_noise(clean, noise_power, sample_rate, noise_seed, engines)

    engine =
      case Enum.uniq(engines) do
        [] -> nil
        [one] -> to_string(one)
        _ -> "mixed"
      end

    observed_power = Metrics.received_power(samples)
    {receiver_report, aligned_symbols} = SourceTraining.readings(training, samples, noise_seed)
    {signal, interference} = totals(policy, source_powers)

    %{
      receiver_id: to_string(receiver.node_id),
      receiver_key: receiver.key,
      serving_source_key: policy.serving_source_key,
      serving_transmitter_id:
        policy.sources
        |> Enum.find(&(&1.key == policy.serving_source_key))
        |> Map.fetch!(:node_id)
        |> to_string(),
      serving_policy: "explicit_no_handoff",
      desired_source_keys: desired_sources,
      policy: SourcePolicy.encode(policy),
      tick: tick,
      run_seed: run_seed,
      noise_seed: noise_seed,
      sample_count: training.count,
      sample_rate_hz: sample_rate,
      carrier_freq_hz: Physics.carrier_freq_hz(opts),
      engine: engine,
      receiver_report: receiver_report,
      metrics:
        describe(
          signal,
          interference,
          noise_power,
          observed_power,
          source_powers,
          selection,
          receiver_report,
          SourcePolicy.model(policy),
          opts
        ),
      dsp_path_set: SourcePaths.rendered(selection, receiver, policy_name),
      display: display(world, receiver, policy.sources, opts),
      samples: samples
    }
    |> maybe_aligned_symbols(opts, aligned_symbols)
  end

  defp maybe_aligned_symbols(reading, opts, symbols) do
    if Keyword.get(opts, :include_aligned_symbols, false),
      do: Map.put(reading, :aligned_samples, symbols),
      else: reading
  end

  defp waveform_groups(%{mode: :synchronized_shared} = policy, entries) do
    [
      {SourceWaveform.shared_key(), policy.shared_waveform_seed, hd(policy.sources).modulation,
       entries}
    ]
  end

  defp waveform_groups(%{mode: :independent} = policy, entries) do
    grouped = Enum.group_by(entries, & &1.source.key)
    Enum.map(policy.sources, &{&1.key, &1.seed, &1.modulation, Map.get(grouped, &1.key, [])})
  end

  defp transmit_block(%{desired_key: key, block: block}, key, _seed, _scheme, _run_seed, _tick),
    do: block

  defp transmit_block(training, key, seed, scheme, run_seed, tick),
    do: SourceWaveform.block(scheme, key, seed, run_seed, tick, training.count)

  # Estimate from the actual packed gain/delay/phase (after calibration), so
  # the estimator uses sample-domain amplitudes and does not apply loss twice.
  defp expected_power(packed, sample_rate, count) do
    estimate =
      packed
      |> Packing.unpack_paths!()
      |> LinkMeasurement.estimate(count,
        sample_rate: sample_rate,
        link_budget: :normalized
      )

    estimate.clean
  end

  defp totals(%{mode: :synchronized_shared}, [{_key, power}]), do: {power, 0.0}

  defp totals(%{mode: :independent} = policy, powers) do
    Enum.reduce(powers, {0.0, 0.0}, fn
      {key, power}, {_signal, interference} when key == policy.serving_source_key ->
        {power, interference}

      {_key, power}, {signal, interference} ->
        {signal, interference + power}
    end)
  end

  defp add_noise(clean, noise, _sample_rate, _seed, engines) when noise == 0.0,
    do: {requantize(clean), engines}

  defp add_noise(clean, noise_power, sample_rate, seed, engines) do
    zero = :binary.copy(<<0::64>>, length(clean))
    {noise, engine} = DSP.render_rx_block_with_engine(zero, <<>>, sample_rate, noise_power, seed)
    {requantize(sum(clean, Packing.unpack_complex!(noise))), [engine | engines]}
  end

  defp requantize(samples), do: samples |> Packing.pack_complex() |> Packing.unpack_complex!()

  defp zero_samples(count), do: List.duplicate({0.0, 0.0}, count)
  defp sum(a, b), do: Enum.zip_with(a, b, fn {ar, ai}, {br, bi} -> {ar + br, ai + bi} end)

  defp describe(
         signal,
         interference,
         noise,
         observed,
         source_powers,
         selection,
         report,
         model,
         opts
       ) do
    absolute? = Physics.link_budget_mode(opts) == :absolute
    power = if absolute?, do: &Physics.sample_power_dbm/1, else: & &1
    {snr_state, snr_db} = ratio(signal, noise, "no_noise")
    {sinr_state, sinr_db} = ratio(signal, interference + noise, "no_interference_or_noise")

    %{
      expected_signal_power: power.(signal),
      expected_interference_power: power.(interference),
      expected_noise_power: power.(noise),
      observed_block_power: power.(observed),
      coherent_group_and_independent_powers:
        source_powers
        |> Enum.reverse()
        |> Enum.map(fn {key, value} -> %{waveform_key: key, expected_power: power.(value)} end),
      power_unit: if(absolute?, do: "dBm", else: "relative_linear"),
      ratio_unit: "dB",
      snr_db: snr_db,
      snr_state: snr_state,
      sinr_db: sinr_db,
      sinr_state: sinr_state,
      full_scene_ratio_state:
        if(selection.truncation == "complete",
          do: "complete_search",
          else: "unknown_omitted_paths"
        ),
      estimator: "finite_block_iid_v1",
      source_model: model,
      noise_model: if(absolute?, do: "thermal_290k_plus_noise_figure", else: "configured_awgn"),
      power_estimate_window:
        if(report, do: "full_capture_iid_reference", else: "raw_block_iid_reference"),
      receiver_model:
        if(report, do: report.receiver_version, else: "baseband_block_without_acquisition"),
      ber: if(report, do: report.ber)
    }
  end

  defp ratio(signal, _denominator, _zero_status) when signal == 0.0,
    do: {"no_desired_signal_in_retained_paths", nil}

  defp ratio(_signal, denominator, zero_status) when denominator == 0.0, do: {zero_status, nil}

  defp ratio(signal, denominator, _zero_status),
    do: {"finite", 10.0 * (:math.log10(signal) - :math.log10(denominator))}

  defp display(world, receiver, sources, opts) do
    if Keyword.get(opts, :display_paths, true) do
      selection = SourcePaths.select(world, receiver, sources, opts, :display)

      %{
        path_set: SourcePaths.display(selection, receiver),
        paths: Enum.map(selection.entries, & &1.path)
      }
    end
  end
end
