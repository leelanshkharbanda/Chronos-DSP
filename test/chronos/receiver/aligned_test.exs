defmodule Chronos.Receiver.AlignedTest do
  use ExUnit.Case, async: true

  alias Chronos.Modem
  alias Chronos.Receiver.{Aligned, Packet, Report}

  @bits [0, 1, 1, 0, 1, 1, 0, 0, 1, 0, 0, 1]
  @count 6
  @s 0.7071067811865476
  @expected [{-@s, @s}, {@s, -@s}, {-@s, -@s}, {@s, @s}, {@s, -@s}, {-@s, @s}]

  test "blind recovery of independently calculated delayed phase-rotated QPSK" do
    for {integer, fraction, phase} <- [
          {0, 0.0, 0.0},
          {3, 0.0, :math.pi() / 2},
          {2, 0.25, -0.7},
          {7, 0.75, 1.2}
        ] do
      samples = analytic(Packet.samples(@bits, :qpsk), integer, fraction, 0.37, phase)

      assert {:ok, actual, estimate} = Aligned.decode(samples, @count)
      assert estimate.first_significant_lag_samples == integer
      assert estimate.dominant_lag_samples == integer + if(fraction > 0.5, do: 1, else: 0)
      assert_in_delta estimate.fractional_delay_samples, integer + fraction, 1.0e-10
      assert_in_delta estimate.phase_rad, phase, 1.0e-10
      assert_in_delta estimate.training_explained_fraction, 1.0, 1.0e-10

      assert Modem.demodulate(actual, :qpsk) == @bits

      assert Enum.all?(Enum.zip(actual, @expected), fn {{ar, ai}, {er, ei}} ->
               abs(ar - er) < 1.0e-10 and abs(ai - ei) < 1.0e-10
             end)
    end
  end

  test "raw slicing fails phase/delay control; payload cannot change estimated timing" do
    initial = Packet.samples(@bits, :qpsk) |> analytic(4, 0.2, 1.7, 1.0)
    alternate = Packet.samples(Enum.reverse(@bits), :qpsk) |> analytic(4, 0.2, 1.7, 1.0)

    refute Modem.demodulate(Packet.payload_window(initial, @count), :qpsk) == @bits
    assert {:ok, received, estimate} = Aligned.decode(initial, @count)
    assert {:ok, reversed, ^estimate} = Aligned.decode(alternate, @count)
    assert Modem.demodulate(received, :qpsk) == @bits
    assert Modem.demodulate(reversed, :qpsk) == Enum.reverse(@bits)
  end

  test "limited multipath recovery leaves fractional delay unresolved" do
    packet = Packet.samples(@bits, :qpsk)
    direct = analytic(packet, 3, 0.0, 0.7, 0.8)
    echo = analytic(packet, 6, 0.0, 0.3, -0.8)

    capture = sum(direct, echo)
    assert {:ok, actual, estimate} = Aligned.decode(capture, @count)
    assert Modem.demodulate(actual, :qpsk) == @bits
    assert estimate.first_significant_lag_samples == 3
    assert estimate.significant_taps == 2
    assert estimate.fractional_delay_samples == nil
    assert estimate.phase_reference == "dominant_tap"
  end

  test "ambiguous inverse, destructive cancellation, untrained transmission and out-of-window delay report failure" do
    packet = Packet.samples(@bits, :qpsk)
    capture = analytic(packet, 2, 0.5, 1.0, 0.2)
    assert {:error, :ambiguous_equalization} == Aligned.decode(capture, @count)

    direct = analytic(packet, 0, 0.0, 1.0, 0.0)
    cancel = analytic(packet, 0, 0.0, 1.0, :math.pi())
    assert {:error, :no_training_energy} == Aligned.decode(sum(direct, cancel), @count)

    beyond_window = analytic(packet, Packet.max_lag() + 5, 0.0, 1.0, 0.0)
    assert {:error, :training_not_acquired} == Aligned.decode(beyond_window, @count)

    outside_echo = analytic(packet, Packet.max_lag() + 5, 0.0, 0.4, 0.0)

    assert {:error, :channel_not_explained_by_static_taps} ==
             Aligned.decode(sum(direct, outside_echo), @count)

    assert {:error, :incomplete_capture} == Aligned.decode(Enum.drop(direct, -1), @count)

    untrained =
      List.duplicate({0.0, 0.0}, Packet.payload_offset()) ++
        Enum.drop(packet, Packet.payload_offset())

    assert {:error, :no_training_energy} == Aligned.decode(untrained, @count)
  end

  test "report never turns discarded payload into zero-error observations" do
    silence = List.duplicate({0.0, 0.0}, Packet.capture_length(@count))
    failure = Report.aligned(silence, :qpsk, @bits, 4)

    assert %{
             trials: 1,
             symbols_evaluated: 0,
             symbols_discarded: 6,
             bits_evaluated: 0,
             bits_discarded: 12,
             bit_errors: nil,
             ber: nil,
             sync_status: "failed"
           } = failure

    pristine = Packet.samples(@bits, :qpsk)

    assert %{
             trials: 1,
             bits_evaluated: 12,
             bit_errors: 0,
             ber: +0.0,
             sync_status: "acquired",
             uncertainty: %{interval_95: nil}
           } =
             Report.aligned(pristine, :qpsk, @bits, 5)

    reports = for seed <- 5..20, do: Report.aligned(pristine, :qpsk, @bits, seed)
    summary = Report.independent_trials([failure | reports])

    assert %{
             trials: 17,
             failed_trials: 1,
             evaluated_trials: 16,
             bit_errors: 0,
             bits_evaluated: 192,
             bits_discarded: 12
           } = summary

    assert [+0.0, upper] = summary.uncertainty.interval_95
    assert upper > 0.0
    assert_raise ArgumentError, fn -> Report.independent_trials([failure, failure]) end
  end

  # Literal two-neighbor convolution for x[n - floor(d) - fraction].
  # No renderer, receiver interpolation, inverse, or modem demapper in this oracle.
  defp analytic(input, lag, fraction, amplitude, phase) do
    samples = List.to_tuple(input)

    lower =
      {amplitude * (1.0 - fraction) * :math.cos(phase),
       amplitude * (1.0 - fraction) * :math.sin(phase)}

    upper = {amplitude * fraction * :math.cos(phase), amplitude * fraction * :math.sin(phase)}

    for n <- 0..(tuple_size(samples) - 1) do
      {x, y} = if n >= lag, do: elem(samples, n - lag), else: {0.0, 0.0}
      {p, q} = if n > lag, do: elem(samples, n - lag - 1), else: {0.0, 0.0}
      {a, b} = lower
      {c, d} = upper
      {a * x - b * y + c * p - d * q, b * x + a * y + d * p + c * q}
    end
  end

  defp sum(a, b), do: Enum.zip_with(a, b, fn {ar, ai}, {br, bi} -> {ar + br, ai + bi} end)
end
