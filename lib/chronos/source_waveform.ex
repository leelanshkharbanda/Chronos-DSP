defmodule Chronos.SourceWaveform do
  @moduledoc false

  alias Chronos.{Modem, Packing}

  def shared_key, do: ":shared"

  @doc "Versioned deterministic seeded symbols; keys never come from scene labels or list order."
  def block(modulation, key, waveform_seed, run_seed, tick, sample_count) do
    count = sample_count * Modem.bits_per_symbol(modulation)
    prefix = material("symbols", key, waveform_seed, run_seed, tick)

    bits =
      0..div(count - 1, 256)
      |> Enum.map(fn i -> :crypto.hash(:sha256, [prefix, <<i::32>>]) end)
      |> IO.iodata_to_binary()
      |> then(fn bytes -> for <<bit::1 <- bytes>>, do: bit end)
      |> Enum.take(count)

    bits |> Modem.modulate(modulation) |> Packing.pack_complex()
  end

  @doc "Receiver-specific AWGN stream in a namespace separate from all symbols."
  def noise_seed(receiver_key, run_seed, tick), do: seed("awgn", receiver_key, 0, run_seed, tick)

  @doc "Timing payload stream, keyed by the desired station or the synchronized group."
  def payload_seed(key, waveform_seed, run_seed, tick),
    do: seed("timing-payload", key, waveform_seed, run_seed, tick)

  defp seed(kind, key, local_seed, run_seed, tick) do
    <<seed::53, _::bitstring>> =
      :crypto.hash(:sha256, material(kind, key, local_seed, run_seed, tick))

    seed
  end

  defp material(kind, key, local_seed, run_seed, tick) do
    "chronos-cochannel-v1:" <>
      kind <>
      ":" <>
      key <>
      ":" <>
      "#{local_seed}:#{run_seed}:#{tick}:"
  end
end
