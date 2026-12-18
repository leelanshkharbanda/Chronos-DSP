defmodule Chronos.LinkMeasurement do
  @moduledoc """
  Power and SNR for one receiver block, before receiver correction.

  The signal estimate is the expected mean clean output power for independent,
  zero-mean, unit-energy input symbols over the renderer's finite block. For
  each output sample, sum the complex path contributions from each input symbol
  before squaring. Cross terms between distinct input symbols average to zero.
  The same path phases, Doppler, interpolation, and zero-outside-block boundary
  as the renderer apply. This is not the power of a tone, the energy of the
  demo's particular payload, or a receiver/BER prediction.
  """

  alias Chronos.Channel.Physics
  alias Chronos.Channel.StatisticalTDL
  alias Chronos.Modem

  @two_pi 2.0 * :math.pi()
  # An amplitude residual below 1e-14 relative to the root-sum-square of the
  # paths is numerical cancellation, not a link in the zero-noise case.
  @cancellation_power_ratio 1.0e-28

  @doc "Estimates signal power and SNR without sampling the noise generator."
  def estimate(paths, sample_count, opts) when is_integer(sample_count) and sample_count >= 0 do
    sample_rate = Keyword.fetch!(opts, :sample_rate)

    taps =
      Enum.map(paths, fn path ->
        gain = Physics.render_path_gain(path.gain, opts)
        {path.delay_s * sample_rate, gain, path.doppler_hz, path.phase}
      end)

    path_sum = Enum.reduce(taps, 0.0, fn {_, gain, _, _}, acc -> acc + gain * gain end)
    expected = estimate_power(taps, sample_count, sample_rate)
    clean = if expected <= path_sum * @cancellation_power_ratio, do: 0.0, else: expected
    noise = Physics.render_noise_power(opts)
    {state, snr_db} = snr(clean, noise, sample_count)

    %{
      path_sum: path_sum,
      clean: clean,
      noise: noise,
      state: state,
      snr_db: snr_db,
      sample_count: sample_count,
      sample_rate: sample_rate
    }
  end

  @doc "Selects the demonstration scheme from the estimated SNR, not the noisy block."
  def select(%{state: :noise_free}), do: Modem.select_amc_unbounded()
  def select(%{snr_db: snr_db}), do: Modem.select_amc(snr_db)

  @doc "Serializes the estimate and a separate observation with their units and provenance."
  def describe(estimate, observed_power, engine, requested, opts) do
    absolute? = Physics.link_budget_mode(opts) == :absolute

    power = fn
      nil -> nil
      value when absolute? -> Physics.sample_power_dbm(value)
      value -> value
    end

    %{
      power_unit: if(absolute?, do: "dBm", else: "relative_linear"),
      path_power_sum: power.(estimate.path_sum),
      expected_clean_signal_power: power.(estimate.clean),
      observed_block_power: power.(observed_power),
      expected_noise_power: power.(estimate.noise),
      noise_model: if(absolute?, do: "thermal_290k_plus_noise_figure", else: "configured_awgn"),
      estimated_snr_db: estimate.snr_db,
      selection_snr_db: if(requested == :auto, do: estimate.snr_db),
      snr_state: to_string(estimate.state),
      requested_modulation: to_string(requested),
      estimator: "finite_block_iid_v1",
      sample_count: estimate.sample_count,
      sample_rate_hz: estimate.sample_rate,
      interval_s: estimate.sample_count / estimate.sample_rate,
      noise_seed: if(engine, do: Keyword.fetch!(opts, :seed)),
      engine: if(engine, do: to_string(engine)),
      channel_model: encode_model(StatisticalTDL.channel_model(opts))
    }
  end

  defp encode_model(:geometric), do: %{name: "geometric"}

  defp encode_model({:statistical, profile}),
    do: %{name: "statistical", profile: to_string(profile)}

  defp snr(_signal, _noise, 0), do: {:no_receiver, nil}
  defp snr(signal, _noise, _count) when signal <= 0.0, do: {:no_signal, nil}
  defp snr(_signal, noise, _count) when noise <= 0.0, do: {:noise_free, nil}

  defp snr(signal, noise, _count),
    do: {:finite, 10.0 * (:math.log10(signal) - :math.log10(noise))}

  defp estimate_power([], _count, _sample_rate), do: 0.0
  defp estimate_power(_taps, 0, _sample_rate), do: 0.0

  defp estimate_power(taps, count, sample_rate) do
    last = count - 1

    Enum.reduce(0..last, 0.0, fn n, total ->
      time = n / sample_rate

      coeffs =
        Enum.reduce(taps, %{}, fn {delay, gain, doppler, phase}, acc ->
          x = n - delay

          if x < 0.0 or x > last do
            acc
          else
            index = floor(x)
            fraction = x - index
            angle = @two_pi * doppler * time + phase
            re = gain * :math.cos(angle)
            im = gain * :math.sin(angle)

            acc
            |> add_coeff(index, 1.0 - fraction, re, im)
            |> add_coeff(index + 1, fraction, re, im)
          end
        end)

      Enum.reduce(coeffs, total, fn {_index, {re, im}}, acc -> acc + re * re + im * im end)
    end) / count
  end

  defp add_coeff(coeffs, _index, weight, _re, _im) when weight == 0.0, do: coeffs

  defp add_coeff(coeffs, index, weight, re, im) do
    r = weight * re
    i = weight * im
    Map.update(coeffs, index, {r, i}, fn {r0, i0} -> {r0 + r, i0 + i} end)
  end
end
