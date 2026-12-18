defmodule Chronos.Modem do
  @moduledoc """
  Bit-to-symbol modulation schemes and bit-error-rate measurement.

  Four schemes are supported, each normalized to unit average symbol energy
  (`E[|s|^2] == 1.0`) so received-power and SNR readouts stay comparable
  across schemes:

    * `:bpsk` — 1 bit/symbol on the real axis (`0 -> -1`, `1 -> +1`);
    * `:qpsk` — 2 bits/symbol (the original `qpsk_modulate/1` /
      `qpsk_demodulate/1` constellation);
    * `:qam16` — 4 bits/symbol, Gray-coded 4-PAM on each axis, levels
      `{-3, -1, 1, 3} / sqrt(10)`;
    * `:qam64` — 6 bits/symbol, Gray-coded 8-PAM on each axis, levels
      `{-7, -5, -3, -1, 1, 3, 5, 7} / sqrt(42)`.

  `qpsk_modulate/1`, `qpsk_demodulate/1` and `ber/2` are kept
  backwards-compatible; `modulate/2` / `demodulate/2` dispatch on the scheme
  (`:qpsk` delegates to the original pair).
  """

  @type scheme :: :bpsk | :qpsk | :qam16 | :qam64

  @schemes [:bpsk, :qpsk, :qam16, :qam64]

  @doc "The supported modulation schemes, in increasing spectral efficiency."
  @spec schemes() :: [scheme()]
  def schemes, do: @schemes

  @doc "Bits carried by one symbol of each scheme."
  @spec bits_per_symbol(scheme()) :: pos_integer()
  def bits_per_symbol(:bpsk), do: 1
  def bits_per_symbol(:qpsk), do: 2
  def bits_per_symbol(:qam16), do: 4
  def bits_per_symbol(:qam64), do: 6

  @doc "The display label of each scheme (e.g. `\"16-QAM\"`)."
  @spec label(scheme() | :auto) :: String.t()
  def label(:auto), do: "Auto (AMC)"
  def label(:bpsk), do: "BPSK"
  def label(:qpsk), do: "QPSK"
  def label(:qam16), do: "16-QAM"
  def label(:qam64), do: "64-QAM"

  @doc """
  Selects the concrete scheme for Adaptive Modulation & Coding (AMC)
  from an estimated SNR in dB: `>= 22.5` dB picks `:qam64`, `>= 16.5`
  picks `:qam16`, `>= 10.0` picks `:qpsk`. BPSK is the fallback below 10 dB or when the SNR is
  unavailable. This fallback can be below the BPSK guidance threshold.
  """
  @spec select_amc(number() | nil) :: scheme()
  def select_amc(snr_db) when is_number(snr_db) do
    cond do
      snr_db >= 22.5 -> :qam64
      snr_db >= 16.5 -> :qam16
      snr_db >= 10.0 -> :qpsk
      true -> :bpsk
    end
  end

  def select_amc(_), do: :bpsk

  @doc "Selects the highest supported scheme when signal is present without noise."
  @spec select_amc_unbounded() :: scheme()
  def select_amc_unbounded, do: List.last(@schemes)

  @doc """
  The approximate SNR (dB) each scheme needs for a usable BER, for
  display/readout purposes: higher-order schemes trade sensitivity for
  throughput.
  """
  @spec required_snr_db(scheme()) :: float()
  def required_snr_db(:bpsk), do: 7.0
  def required_snr_db(:qpsk), do: 10.0
  def required_snr_db(:qam16), do: 16.5
  def required_snr_db(:qam64), do: 22.5

  @doc """
  Modulates `bits` (each `0` or `1`) into `{re, im}` symbols under `scheme`.

  The bit stream is consumed `bits_per_symbol(scheme)` at a time: for QAM
  the first half of each group drives the I axis and the second half the Q
  axis. Raises `ArgumentError` when the bit count is not a multiple of the
  scheme's bits-per-symbol. Average symbol energy is `1.0` for every scheme.
  """
  @spec modulate(list(0 | 1), scheme()) :: list({float(), float()})
  def modulate(bits, :bpsk), do: Enum.map(bits, &bpsk_symbol/1)
  def modulate(bits, :qpsk), do: qpsk_modulate(bits)

  def modulate(bits, :qam16) do
    check_symbol_bits!(bits, 4, :qam16)
    scale = 1.0 / :math.sqrt(10.0)

    Enum.chunk_every(bits, 4)
    |> Enum.map(fn [i1, i2, q1, q2] ->
      {pam16_level(i1, i2) * scale, pam16_level(q1, q2) * scale}
    end)
  end

  def modulate(bits, :qam64) do
    check_symbol_bits!(bits, 6, :qam64)
    scale = 1.0 / :math.sqrt(42.0)

    Enum.chunk_every(bits, 6)
    |> Enum.map(fn [i1, i2, i3, q1, q2, q3] ->
      {pam64_level(i1, i2, i3) * scale, pam64_level(q1, q2, q3) * scale}
    end)
  end

  def modulate(_bits, scheme) do
    raise ArgumentError, "unknown modulation scheme: #{inspect(scheme)}"
  end

  @doc """
  Demodulates `{re, im}` symbols back into bits under `scheme`, slicing each
  axis at the midpoints between constellation levels (hard decisions).
  """
  @spec demodulate(list({float(), float()}), scheme()) :: list(0 | 1)
  def demodulate(symbols, :bpsk) do
    Enum.map(symbols, fn {re, _im} -> if re >= 0.0, do: 1, else: 0 end)
  end

  def demodulate(symbols, :qpsk), do: qpsk_demodulate(symbols)

  def demodulate(symbols, :qam16) do
    scale = :math.sqrt(10.0)

    Enum.flat_map(symbols, fn {re, im} ->
      pam16_bits(re * scale) ++ pam16_bits(im * scale)
    end)
  end

  def demodulate(symbols, :qam64) do
    scale = :math.sqrt(42.0)

    Enum.flat_map(symbols, fn {re, im} ->
      pam64_bits(re * scale) ++ pam64_bits(im * scale)
    end)
  end

  def demodulate(_symbols, scheme) do
    raise ArgumentError, "unknown modulation scheme: #{inspect(scheme)}"
  end

  @spec qpsk_modulate(list(0 | 1)) :: list({float(), float()})
  def qpsk_modulate(bits) do
    if rem(length(bits), 2) != 0 do
      raise ArgumentError, "bit list length must be even"
    end

    bits
    |> Enum.chunk_every(2)
    |> Enum.map(fn [b1, b2] -> map_bits(b1, b2) end)
  end

  @spec qpsk_demodulate(list({float(), float()})) :: list(0 | 1)
  def qpsk_demodulate(symbols) do
    symbols
    |> Enum.flat_map(fn {re, im} -> demap_symbol(re, im) end)
  end

  @doc """
  Computes the bit error rate between two bit lists.

  Uses the longer list length as the denominator and treats any unmatched tail
  bits on either side as errors. Two empty streams return `0.0`.
  """
  @spec ber(list(0 | 1), list(0 | 1)) :: float()
  def ber(a, b) do
    a_len = length(a)
    b_len = length(b)
    total = max(a_len, b_len)

    if total == 0 do
      0.0
    else
      # Bits present on one side but missing on the other are errors: a
      # shorter received stream is a partial link failure, not a perfect
      # link measured over only the bits that happened to arrive.
      mismatches =
        a
        |> Enum.zip(b)
        |> Enum.count(fn {x, y} -> x != y end)

      missing = abs(a_len - b_len)
      (mismatches + missing) / total
    end
  end

  defp map_bits(0, 0), do: norm({1.0, 1.0})
  defp map_bits(0, 1), do: norm({-1.0, 1.0})
  defp map_bits(1, 1), do: norm({-1.0, -1.0})
  defp map_bits(1, 0), do: norm({1.0, -1.0})

  defp demap_symbol(re, im) do
    cond do
      re >= 0.0 and im >= 0.0 -> [0, 0]
      re < 0.0 and im >= 0.0 -> [0, 1]
      re < 0.0 and im < 0.0 -> [1, 1]
      true -> [1, 0]
    end
  end

  defp norm({re, im}) do
    scale = 1.0 / :math.sqrt(2.0)
    {re * scale, im * scale}
  end

  defp bpsk_symbol(0), do: {-1.0, 0.0}
  defp bpsk_symbol(1), do: {1.0, 0.0}

  defp check_symbol_bits!(bits, per_symbol, scheme) do
    if rem(length(bits), per_symbol) != 0 do
      raise ArgumentError,
            "bit list length must be a multiple of #{per_symbol} for #{label(scheme)}"
    end
  end

  # Gray-coded 4-PAM: adjacent levels differ in exactly one bit.
  defp pam16_level(0, 0), do: -3.0
  defp pam16_level(0, 1), do: -1.0
  defp pam16_level(1, 1), do: 1.0
  defp pam16_level(1, 0), do: 3.0

  defp pam16_bits(level) when level < -2.0, do: [0, 0]
  defp pam16_bits(level) when level < 0.0, do: [0, 1]
  defp pam16_bits(level) when level < 2.0, do: [1, 1]
  defp pam16_bits(_level), do: [1, 0]

  # Gray-coded 8-PAM: adjacent levels differ in exactly one bit.
  defp pam64_level(0, 0, 0), do: -7.0
  defp pam64_level(0, 0, 1), do: -5.0
  defp pam64_level(0, 1, 1), do: -3.0
  defp pam64_level(0, 1, 0), do: -1.0
  defp pam64_level(1, 1, 0), do: 1.0
  defp pam64_level(1, 1, 1), do: 3.0
  defp pam64_level(1, 0, 1), do: 5.0
  defp pam64_level(1, 0, 0), do: 7.0

  defp pam64_bits(level) when level < -6.0, do: [0, 0, 0]
  defp pam64_bits(level) when level < -4.0, do: [0, 0, 1]
  defp pam64_bits(level) when level < -2.0, do: [0, 1, 1]
  defp pam64_bits(level) when level < 0.0, do: [0, 1, 0]
  defp pam64_bits(level) when level < 2.0, do: [1, 1, 0]
  defp pam64_bits(level) when level < 4.0, do: [1, 1, 1]
  defp pam64_bits(level) when level < 6.0, do: [1, 0, 1]
  defp pam64_bits(_level), do: [1, 0, 0]
end
