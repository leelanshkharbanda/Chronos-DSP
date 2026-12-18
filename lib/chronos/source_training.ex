defmodule Chronos.SourceTraining do
  @moduledoc false

  alias Chronos.SourceWaveform
  alias Chronos.Receiver.{Packet, Report}

  def prepare(:block, _policy, _run_seed, _tick, payload_count),
    do: %{count: payload_count}

  def prepare(:timing_aligned, %{mode: :independent} = policy, run_seed, tick, payload_count) do
    source = Enum.find(policy.sources, &(&1.key == policy.serving_source_key))
    seed = SourceWaveform.payload_seed(source.key, source.seed, run_seed, tick)

    packet(
      source.key,
      source.modulation,
      seed,
      payload_count,
      "cochannel_v1_source_receiver_keys_run_seed_tick"
    )
  end

  def prepare(
        :timing_aligned,
        %{mode: :synchronized_shared} = policy,
        run_seed,
        tick,
        payload_count
      ) do
    key = SourceWaveform.shared_key()
    seed = SourceWaveform.payload_seed(key, policy.shared_waveform_seed, run_seed, tick)
    modulation = hd(policy.sources).modulation

    packet(
      key,
      modulation,
      seed,
      payload_count,
      "cochannel_v2_shared_seed_receiver_key_run_seed_tick"
    )
  end

  defp packet(key, modulation, seed, payload_count, seed_policy) do
    {bits, block} = Packet.encode(modulation, payload_count, seed)

    %{
      count: Packet.capture_length(payload_count),
      desired_key: key,
      modulation: modulation,
      payload_seed: seed,
      seed_policy: seed_policy,
      bits: bits,
      block: block
    }
  end

  def readings(%{bits: bits} = training, samples, noise_seed) do
    # Payload truth scores the decisions but does not participate in acquisition.
    {report, symbols} =
      Report.aligned_with_symbols(samples, training.modulation, bits, noise_seed)

    {
      Map.merge(report, %{
        payload_seed: training.payload_seed,
        payload_offset_samples: Packet.payload_offset(),
        capture_samples: training.count,
        seed_policy: training.seed_policy
      }),
      symbols
    }
  end

  def readings(_training, _samples, _noise_seed), do: {nil, []}
end
