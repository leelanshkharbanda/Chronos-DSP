defmodule Chronos.SampleRate do
  @moduledoc """
  Supported baseband sample rates for the DSP renderer.

  Chronos renders complex baseband at any rate in `1_000..100_000_000` Hz
  (1 kHz to 100 MHz); the default is 48 kHz.

  ## Why this range

  The sample period is `T_s = 1 / sample_rate`. At the 48 kHz default `T_s` is
  about 20.8 us, far longer than any indoor excess delay (the largest M.1225
  tap is 2510 ns), so every path lands on the same sample and the channel is
  flat: `T_s >> sigma_tau`. That is physically correct, not a bug.

  From 10 MHz (`T_s = 100 ns`) the sample period is comparable to the excess
  delays, and at 100 MHz (`T_s = 10 ns`) the M.1225 Indoor A taps bin to
  distinct indices (0, 5, 11, 17, 29, 31). This is the high-rate mode that
  makes the geometric channel's frequency selectivity observable instead of
  only its statistical profile.

  ## Cost, honestly

  Raising the rate does not make the render cheaper. A fixed-length block
  covers a shorter time span (`length / sample_rate` seconds), and rendering
  the same span costs proportionally more samples. The NIF is the hot path and
  its cost is linear in the sample count; 100 MHz is a demonstration mode, not
  a free resolution knob. The 100 MHz cap keeps one sample per 10 ns, enough
  for every built-in profile's largest tap without unbounded work.
  """

  @default 48_000.0
  @range {1_000.0, 100_000_000.0}
  @presets [48_000.0, 10_000_000.0, 100_000_000.0]

  @doc "The default sample rate, 48 kHz."
  @spec default() :: float()
  def default, do: @default

  @doc "The supported range in Hz, `{1_000.0, 100_000_000.0}` (inclusive)."
  @spec range() :: {float(), float()}
  def range, do: @range

  @doc "The high-rate demonstration presets: 48 kHz (default), 10 MHz and 100 MHz."
  @spec presets() :: [float()]
  def presets, do: @presets

  @doc """
  Returns true when `value` is a finite number in `range/0`.

  Non-numbers (including numeric strings), non-finite values, and rates
  outside the documented range are rejected.
  """
  @spec valid?(term()) :: boolean()
  def valid?(value) when is_number(value) do
    {minimum, maximum} = @range
    value >= minimum and value <= maximum
  end

  def valid?(_value), do: false

  @doc """
  Validates a sample rate and returns it as a float.

  Raises `ArgumentError` when the value is not a finite number in `range/0`,
  so every render entry point (Sim, DSP, the JSON API, CSV export, LiveView and
  SimServer) rejects invalid rates the same way.
  """
  @spec validate!(term()) :: float()
  def validate!(value) do
    if valid?(value) do
      value * 1.0
    else
      {minimum, maximum} = @range

      raise ArgumentError,
            ":sample_rate must be a finite number between #{format_bound(minimum)} and #{format_bound(maximum)} Hz, got: #{inspect(value)}"
    end
  end

  @doc "The sample period `1 / sample_rate`, in seconds."
  @spec sample_period_s(number()) :: float()
  def sample_period_s(sample_rate), do: 1.0 / validate!(sample_rate)

  @doc """
  Nearest sample index for a delay: `round(delay_s * sample_rate)`.

  This is the binning used to show when a delay is resolvable: two delays
  share a tap exactly when they round to the same index.
  """
  @spec nearest_sample_index(number(), number()) :: integer()
  def nearest_sample_index(delay_s, sample_rate) when is_number(delay_s) do
    round(delay_s * validate!(sample_rate))
  end

  @spec format_bound(number()) :: String.t()
  defp format_bound(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, decimals: 1)
  end
end
