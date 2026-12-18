defmodule Chronos.Receiver.Report do
  @moduledoc """
  Keeps scored payload errors separate from discarded/unobserved symbols.
  A finite block BER is descriptive and never a zero-probability claim.
  """

  alias Chronos.Modem
  alias Chronos.Receiver.{Aligned, Packet}

  def aligned(samples, scheme, truth, seed) do
    symbols = div(length(truth), Modem.bits_per_symbol(scheme))

    case Aligned.decode(samples, symbols) do
      {:ok, decisions, estimate} ->
        {:ok, Map.merge(count(truth, Modem.demodulate(decisions, scheme), scheme), estimate)}

      {:error, _} = failure ->
        failure
    end
    |> aligned_trial(symbols, scheme, seed)
  end

  def no_receiver(:timing_aligned, scheme, seed),
    do: aligned_trial({:error, :no_receiver}, 0, scheme, seed) |> Map.put(:trials, 0)

  def no_receiver(:legacy, scheme, seed) do
    legacy([], [], scheme, seed)
    |> Map.merge(%{trials: 0, sync_failure: "no_receiver", bit_errors: nil})
  end

  def legacy(truth, sliced, scheme, seed) do
    readings = count(truth, sliced, scheme)

    base("legacy-block-1", scheme, seed, readings.symbols_evaluated)
    |> Map.merge(readings)
    |> Map.put(:sync_status, "not_attempted")
    |> Map.put(
      :decision_rule,
      if(scheme in [:qam16, :qam64], do: "payload_aided_one_tap", else: "raw_slicer")
    )
  end

  defp aligned_trial({:ok, readings}, symbols, scheme, seed) do
    base(Aligned.version(), scheme, seed, symbols)
    |> Map.merge(readings)
    |> Map.put(:sync_status, "acquired")
    |> Map.put(:decision_rule, "training_only_static_fir")
  end

  defp aligned_trial({:error, reason}, symbols, scheme, seed) do
    base(Aligned.version(), scheme, seed, symbols)
    |> Map.merge(%{
      sync_status: if(reason == :no_receiver, do: "not_attempted", else: "failed"),
      sync_failure: Atom.to_string(reason),
      symbols_evaluated: 0,
      symbols_discarded: symbols,
      bits_evaluated: 0,
      bits_discarded: symbols * Modem.bits_per_symbol(scheme),
      bit_errors: nil,
      ber: nil,
      decision_rule: "training_only_static_fir"
    })
  end

  defp base(version, scheme, seed, symbols) do
    %{
      receiver_version: version,
      modulation: Atom.to_string(scheme),
      trials: 1,
      effective_noise_seed: seed,
      seed_policy: "base_seed_plus_selected_tick",
      payload_symbols: symbols,
      training_symbols: if(version == Aligned.version(), do: Packet.training_symbols(), else: 0),
      symbols_discarded: 0,
      bits_discarded: 0,
      sync_failure: nil,
      uncertainty: %{status: "insufficient_independent_trials", interval_95: nil}
    }
  end

  defp count(truth, decisions, scheme) when length(truth) == length(decisions) do
    bits = length(truth)
    errors = Enum.count(Enum.zip(truth, decisions), fn {sent, received} -> sent != received end)

    %{
      symbols_evaluated: div(bits, Modem.bits_per_symbol(scheme)),
      bits_evaluated: bits,
      bit_errors: errors,
      ber: if(bits > 0, do: errors / bits)
    }
  end

  @doc """
  Summarize matched independent-seed trials from one setting. The interval is
  a distribution-free Hoeffding bound over successfully synchronized blocks,
  not an IID-bit interval. Failed locks are counted separately.
  """
  def independent_trials([first | _] = trials) do
    settings = &Map.take(&1, [:receiver_version, :modulation, :payload_symbols])
    seeds = Enum.map(trials, & &1.effective_noise_seed)

    if length(Enum.uniq(seeds)) != length(seeds) or
         Enum.any?(trials, &(settings.(&1) != settings.(first))) do
      raise ArgumentError, "trial seeds must be distinct and packet settings must match"
    end

    locked = Enum.filter(trials, &is_number(&1.ber))
    bits = Enum.sum(Enum.map(locked, & &1.bits_evaluated))
    errors = Enum.sum(Enum.map(locked, & &1.bit_errors))
    n = length(locked)
    ber = if bits > 0, do: errors / bits

    %{
      receiver_version: first.receiver_version,
      trials: length(trials),
      evaluated_trials: n,
      failed_trials: length(trials) - n,
      effective_noise_seeds: seeds,
      seed_policy: "distinct_effective_seeds_per_matched_setting",
      symbols_evaluated: Enum.sum(Enum.map(trials, & &1.symbols_evaluated)),
      symbols_discarded: Enum.sum(Enum.map(trials, & &1.symbols_discarded)),
      bits_evaluated: bits,
      bits_discarded: Enum.sum(Enum.map(trials, & &1.bits_discarded)),
      bit_errors: if(bits > 0, do: errors),
      ber: ber,
      uncertainty: interval(ber, n)
    }
  end

  defp interval(_ber, n) when n < 8,
    do: %{status: "insufficient_independent_trials", interval_95: nil}

  defp interval(ber, n) do
    radius = :math.sqrt(:math.log(40.0) / (2 * n))

    %{
      status: "estimated",
      method: "hoeffding_over_independent_block_ber_conditional_on_lock",
      interval_95: [max(0.0, ber - radius), min(1.0, ber + radius)]
    }
  end
end
