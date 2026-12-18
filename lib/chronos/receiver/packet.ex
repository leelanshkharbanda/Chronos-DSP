defmodule Chronos.Receiver.Packet do
  @moduledoc """
  Wire layout for the offline trained receiver. One complex sample per symbol.

  Zero guards separate the fixed BPSK training from the payload. The trailing
  guard lets the renderer capture the last payload symbol at supported delays.
  Only the transmitter gets the payload seed; acquisition needs the layout,
  not the transmitted payload.
  """

  alias Chronos.{Modem, Packing}

  @guard 16
  @training_symbols 160
  @sync_symbols 96
  @max_payload 1024
  @zero {0.0, 0.0}

  def max_lag, do: @guard
  def sync_symbols, do: @sync_symbols
  def training_symbols, do: @training_symbols
  def payload_offset, do: @training_symbols + 2 * @guard
  def capture_length(payload_symbols), do: payload_offset() + payload_symbols + @guard

  def training do
    for <<bit::1 <- :crypto.hash(:sha256, "Chronos offline preamble v1")>>,
      reduce: [] do
      symbols -> [{2.0 * bit - 1.0, 0.0} | symbols]
    end
    |> Enum.reverse()
    |> Enum.take(@training_symbols)
  end

  def encode(scheme, payload_symbols, seed)
      when payload_symbols in 1..@max_payload and is_integer(seed) and seed >= 0 do
    count = payload_symbols * Modem.bits_per_symbol(scheme)

    bits =
      Stream.iterate(0, &(&1 + 1))
      |> Stream.flat_map(fn block ->
        bytes = :crypto.hash(:sha256, ["Chronos offline payload v1:", "#{seed}:#{block}"])
        for <<bit::1 <- bytes>>, do: bit
      end)
      |> Enum.take(count)

    {bits, samples(bits, scheme) |> Packing.pack_complex()}
  end

  def samples(bits, scheme) do
    guard = List.duplicate(@zero, @guard)
    guard ++ training() ++ guard ++ Modem.modulate(bits, scheme) ++ guard
  end

  def payload_window(samples, payload_symbols),
    do: Enum.slice(samples, payload_offset(), payload_symbols)
end
