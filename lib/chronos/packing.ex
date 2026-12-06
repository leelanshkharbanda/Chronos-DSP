defmodule Chronos.Packing do
  @spec pack_complex(list({float(), float()})) :: binary()
  def pack_complex(samples) do
    samples
    |> Enum.map(fn {re, im} -> <<re::float-32-little, im::float-32-little>> end)
    |> IO.iodata_to_binary()
  end

  @spec unpack_complex(binary()) :: {:ok, list({float(), float()})} | {:error, :invalid_binary}
  def unpack_complex(bin) do
    if rem(byte_size(bin), 8) == 0 do
      decode_complex(bin, [])
    else
      {:error, :invalid_binary}
    end
  end

  @spec unpack_complex!(binary()) :: list({float(), float()})
  def unpack_complex!(bin) do
    case unpack_complex(bin) do
      {:ok, samples} ->
        samples

      {:error, :invalid_binary} ->
        raise ArgumentError, "invalid complex binary payload"
    end
  end

  defp decode_complex(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp decode_complex(<<re::float-32-little, im::float-32-little, rest::binary>>, acc) do
    decode_complex(rest, [{re, im} | acc])
  end

  # Non-finite float32 bit patterns (±inf, NaN) fail the float pattern above.
  # This OTP cannot construct non-finite float terms, so such payloads get a
  # tagged error instead of a crash: like the Rust decoder, unpacking a
  # well-sized binary is total.
  defp decode_complex(_bin, _acc), do: {:error, :invalid_binary}

  @typedoc """
  One packed propagation path.

  The wire format is 24 bytes:
  `<<delay_s::float-64-little, gain::float-32-little,
  doppler_hz::float-32-little, phase::float-64-little>>`.
  """
  @type path :: %{
          delay_s: float(),
          gain: float(),
          doppler_hz: float(),
          phase: float()
        }

  @doc """
  Packs paths into 24-byte records.

  Each map must have `:delay_s`, `:gain`, `:doppler_hz`, and `:phase`.
  """
  @spec pack_paths(list(path())) :: binary()
  def pack_paths(paths) do
    paths
    |> Enum.map(fn %{delay_s: d, gain: g, doppler_hz: f, phase: p} ->
      <<d::float-64-little, g::float-32-little, f::float-32-little, p::float-64-little>>
    end)
    |> IO.iodata_to_binary()
  end

  @doc """
  Unpacks 24-byte path records.

  Total on well-sized binaries: non-finite float patterns are rejected with
  `{:error, :invalid_binary}` rather than crashing.
  """
  @spec unpack_paths(binary()) :: {:ok, list(path())} | {:error, :invalid_binary}
  def unpack_paths(bin) do
    if rem(byte_size(bin), 24) == 0 do
      decode_paths(bin, [])
    else
      {:error, :invalid_binary}
    end
  end

  @spec unpack_paths!(binary()) :: list(path())
  def unpack_paths!(bin) do
    case unpack_paths(bin) do
      {:ok, paths} ->
        paths

      {:error, :invalid_binary} ->
        raise ArgumentError, "invalid path binary payload"
    end
  end

  defp decode_paths(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp decode_paths(
         <<d::float-64-little, g::float-32-little, f::float-32-little, p::float-64-little,
           rest::binary>>,
         acc
       ) do
    decode_paths(rest, [%{delay_s: d, gain: g, doppler_hz: f, phase: p} | acc])
  end

  # Same totality guarantee as decode_complex/2: non-finite delay/gain/Doppler/
  # phase bit patterns are rejected with a tagged error, never a crash.
  defp decode_paths(_bin, _acc), do: {:error, :invalid_binary}
end
