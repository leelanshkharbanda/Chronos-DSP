defmodule Chronos.Receiver.Aligned do
  @moduledoc """
  Offline static baseband receiver. The known real training estimates a
  complex channel over lags 0 to 16. Held-out training tests acquisition
  before the payload is touched. A diagonally dominant channel admits a
  bounded block equalizer; ambiguous/near-null channels yield no decisions.
  """

  alias Chronos.Receiver.Packet

  @zero {0.0, 0.0}
  @minimum_energy 1.0e-24
  @maximum_echo_ratio 0.9
  @iterations 64

  def version, do: "timing-aligned-1"

  @doc "Return corrected payload symbols or a reason for making no decisions."
  def decode(samples, payload_count) when is_integer(payload_count) and payload_count > 0 do
    with true <- length(samples) == Packet.capture_length(payload_count),
         received = List.to_tuple(samples),
         {:ok, taps, validation} <- acquire(received),
         {:ok, anchor, main, echoes} <- equalizer(taps) do
      timing = timing(taps, anchor, main)

      target =
        List.to_tuple(
          for i <- 0..(payload_count - 1),
              do: divide(elem(received, Packet.payload_offset() + anchor + i), main)
        )

      equalized = remove_echo(target, echoes, @iterations)

      {:ok, Tuple.to_list(equalized), Map.put(timing, :training_explained_fraction, validation)}
    else
      false -> {:error, :incomplete_capture}
      {:error, _} = error -> error
    end
  end

  defp acquire(received) do
    delay = Packet.max_lag()
    split = Packet.sync_symbols()
    indices = 0..delay
    known = List.to_tuple(List.duplicate({0.0, 0.0}, delay) ++ Packet.training())

    data =
      for n <- 0..(Packet.training_symbols() - 1) do
        row = List.to_tuple(for lag <- indices, do: elem(elem(known, delay + n - lag), 0))
        {row, elem(received, delay + n)}
      end

    {train, holdout} = Enum.split(data, split)

    resolution =
      List.to_tuple(
        Enum.map(indices, fn j ->
          row =
            for k <- indices,
                do: Enum.reduce(train, 0.0, fn {x, _y}, acc -> acc + elem(x, j) * elem(x, k) end)

          rhs = Enum.reduce(train, @zero, fn {x, y}, acc -> add(acc, scale(y, elem(x, j))) end)
          {List.to_tuple(row), rhs}
        end)
      )

    coefficients = solve(resolution, indices)
    {_energy, residual} = validation(holdout, coefficients)

    # Weak candidates at the noise floor are not equalized. The cutoff is a
    # heuristic, not a per-tap confidence interval. Holdout is never fitted.
    peak = Enum.max(for {_lag, h} <- coefficients, do: power(h))

    cutoff =
      max(max(@minimum_energy, peak * 1.0e-12), 16.0 * residual / (length(holdout) * split))

    taps = Enum.filter(coefficients, fn {_lag, h} -> power(h) > cutoff end)
    {energy, unexplained} = validation(holdout, taps)
    noise = Enum.sum(for n <- 0..(delay - 1), do: power(elem(received, n))) / delay

    cond do
      energy <= @minimum_energy * length(holdout) ->
        {:error, :no_training_energy}

      taps == [] or unexplained >= 0.88 * energy ->
        {:error, :training_not_acquired}

      unexplained / length(holdout) > max(4.0 * noise, energy * 1.0e-10) ->
        {:error, :channel_not_explained_by_static_taps}

      true ->
        {:ok, taps, max(0.0, 1.0 - unexplained / energy)}
    end
  end

  # Normal equations for the fixed full-rank BPSK preamble: real Gram
  # matrix and complex RHS. Its positive pivots need no row swaps.
  defp solve(matrix, indices) do
    final =
      Enum.reduce(indices, matrix, fn j, current ->
        {row, rhs} = elem(current, j)
        pivot = elem(row, j)

        Enum.reduce((j + 1)..indices.last//1, current, fn n, updated ->
          {other, value} = elem(updated, n)
          weight = elem(other, j) / pivot

          next =
            Enum.reduce(j..indices.last, other, fn k, acc ->
              put_elem(acc, k, elem(acc, k) - weight * elem(row, k))
            end)

          put_elem(updated, n, {next, subtract(value, scale(rhs, weight))})
        end)
      end)

    Enum.reduce(indices.last..0//-1, [], fn j, known ->
      {row, rhs} = elem(final, j)

      correction =
        Enum.reduce(known, @zero, fn {k, h}, acc -> add(acc, scale(h, elem(row, k))) end)

      [{j, scale(subtract(rhs, correction), 1.0 / elem(row, j))} | known]
    end)
  end

  defp validation(holdout, coefficients) do
    Enum.reduce(holdout, {0.0, 0.0}, fn {row, y}, {energy, residual} ->
      prediction =
        Enum.reduce(coefficients, @zero, fn {lag, h}, acc ->
          add(acc, scale(h, elem(row, lag)))
        end)

      {energy + power(y), residual + power(subtract(y, prediction))}
    end)
  end

  defp equalizer(taps) do
    {anchor, main} = Enum.max_by(taps, fn {_lag, h} -> power(h) end)

    echoes = for {lag, h} <- taps, lag != anchor, do: {anchor - lag, divide(h, main)}
    ratio = Enum.sum(for {_shift, h} <- echoes, do: :math.sqrt(power(h)))

    if ratio < @maximum_echo_ratio,
      do: {:ok, anchor, main, echoes},
      else: {:error, :ambiguous_equalization}
  end

  defp timing(taps, anchor, main) do
    {first, _leading} = hd(taps)
    {fractional, phase} = fractional_model(taps)

    %{
      first_significant_lag_samples: first,
      dominant_lag_samples: anchor,
      significant_taps: length(taps),
      fractional_delay_samples: fractional,
      timing_model: timing_model(taps, fractional),
      phase_rad: phase || angle(main),
      phase_reference: if(is_nil(phase), do: "dominant_tap", else: "single_ray_fit")
    }
  end

  defp timing_model(_taps, nil), do: "unresolved_multipath"
  defp timing_model([_single], _delay), do: "integer_tap_fraction_unresolved"
  defp timing_model(_taps, _delay), do: "adjacent_tap_fractional_fit"

  defp fractional_model([{lag, gain}]), do: {lag * 1.0, angle(gain)}

  defp fractional_model([{first, a}, {second, b}]) when second == first + 1 do
    # One linearly interpolated ray produces adjacent, co-phased taps.
    # Two such paths can be indistinguishable; this is a fit, not ray tracing.
    angle_difference = angle(divide(b, a))

    if abs(angle_difference) <= 0.12 do
      amp_a = :math.sqrt(power(a))
      amp_b = :math.sqrt(power(b))
      {first + amp_b / (amp_a + amp_b), angle(add(a, b))}
    else
      {nil, nil}
    end
  end

  defp fractional_model(_taps), do: {nil, nil}

  defp remove_echo(target, [], _iterations), do: target

  defp remove_echo(target, echoes, iterations) do
    last = tuple_size(target) - 1

    Enum.reduce(1..iterations, target, fn _, prior ->
      values =
        for i <- 0..last do
          Enum.reduce(echoes, elem(target, i), fn {shift, h}, acc ->
            j = i + shift
            if j in 0..last, do: subtract(acc, multiply(h, elem(prior, j))), else: acc
          end)
        end

      List.to_tuple(values)
    end)
  end

  defp angle({re, im}), do: :math.atan2(im, re)
  defp power({re, im}), do: re * re + im * im
  defp add({a, b}, {c, d}), do: {a + c, b + d}
  defp subtract({a, b}, {c, d}), do: {a - c, b - d}
  defp scale({a, b}, x), do: {a * x, b * x}
  defp multiply({a, b}, {c, d}), do: {a * c - b * d, a * d + b * c}

  defp divide({a, b}, {c, d}) do
    sq = power({c, d})
    {(a * c + b * d) / sq, (b * c - a * d) / sq}
  end
end
