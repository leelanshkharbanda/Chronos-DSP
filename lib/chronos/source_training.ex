defmodule Chronos.SourceTraining do
  @moduledoc false

  alias Chronos.{SourcePolicy, SourceWaveform}
  alias Chronos.Receiver.{Packet, Report}

  def prepare(:block, _policy, _run_seed, _tick, payload_count),
    do: {:ok, %{count: payload_count}}

  def prepare(:timing_aligned, %{mode: :independent} = policy, run_seed, tick, payload_count) do
    source = Enum.find(policy.sources, &(&1.key == policy.serving_source_key))
    seed = SourceWaveform.payload_seed(source.key, source.seed, run_seed, tick)
    {bits, block} = Packet.encode(source.modulation, payload_count, seed)

    {:ok,
     %{
       count: Packet.capture_length(payload_count),
       desired_key: source.key,
       modulation: source.modulation,
       payload_seed: seed,
       bits: bits,
       block: block
     }}
  end

  def prepare(_mode, _policy, _run_seed, _tick, _count) do
    {:error,
     %SourcePolicy.Error{
       field: "receiver_mode",
       message: "Timing alignment with source policy v1 requires independent sources."
     }}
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
        seed_policy: "cochannel_v1_source_receiver_keys_run_seed_tick"
      }),
      symbols
    }
  end

  def readings(_training, _samples, _noise_seed), do: {nil, []}
end
