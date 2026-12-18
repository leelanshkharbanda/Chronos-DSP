defmodule Chronos.SimFrame do
  @moduledoc """
  Builds the single JSON-safe frame consumed by the LiveView dashboard.

  A frame contains the scene geometry, every LOS/reflection path for display,
  the latest link metrics, and a small DSP snapshot (constellation, waveform,
  spectrum) for the first receiver.

  The JSON API reuses `metrics_and_dsp/2` to compute only the metrics and DSP
  snapshot, without the scene encoding or the display-path pass. The CSV export
  endpoints use `metrics/2`, which also skips the DSP snapshot.
  """

  alias Chronos.Channel
  alias Chronos.Channel.{PathProvenance, Physics}
  alias Chronos.Geometry
  alias Chronos.LinkMeasurement
  alias Chronos.Metrics
  alias Chronos.Material
  alias Chronos.Modem
  alias Chronos.Packing
  alias Chronos.Receiver.{Packet, Report}
  alias Chronos.SampleRate
  alias Chronos.Scene
  alias Chronos.Sim
  alias Chronos.World

  @constellation_points 128
  @waveform_points 128
  @spectrum_points 64

  @run_defaults Chronos.RunState.new()
  @display_path_limit 64

  @type frame :: %{
          tick: non_neg_integer(),
          time_s: float(),
          bounds: %{min: [float()], max: [float()]},
          nodes: list(map()),
          walls: list(map()),
          paths: list(map()),
          display_path_sets: list(map()),
          model_version: String.t(),
          metrics: map(),
          dsp: map()
        }

  @doc """
  Builds a frame for the current world.

  Options:

    * `:tick` - required, selected frame number
    * `:seed` - deterministic noise seed (default `1`)
    * `:sample_rate` - samples per second (default `48_000.0`), a finite
      number in `Chronos.SampleRate.range/0` (1 kHz to 100 MHz); raising it
      resolves multipath delays into distinct taps but shortens the block's
      time span and costs more NIF work per second of signal
    * `:noise_power` - complex noise power (default `0.01`)
    * `:tx_power` - transmit power in dBm, integer `0..30` (default `10`);
      scales the rendered signal, not the noise
    * `:link_budget` - `:normalized`, `:physical`, or `:absolute` (default);
      selects the channel's free-space amplitude mode. `:absolute` uses the
      physical Friis spreading and adds the dBm readout
    * `:tx_gain_dbi` / `:rx_gain_dbi` - antenna gains in dBi (default `0`),
      applied by `:physical` and `:absolute` modes
    * `:noise_figure_db` - receiver noise figure in dB (default `5.0`),
      `:bandwidth_hz` - noise bandwidth in Hz (default: `:sample_rate`), and
      `:cable_loss_db` - cable loss in dB (default `2.0`); the absolute-mode
      noise and received-power terms. The dashboard surfaces pass their own
      tuned defaults (`Chronos.Scenario.absolute_noise_opts/0`)
    * `:channel_model` - `:geometric` (default) or
      `{:statistical, profile}`; selects the ITU-R M.1225 TDL channel
    * `:modulation` - `:auto`, `:bpsk`, `:qpsk` (default), `:qam16`, or `:qam64`
      (`Chronos.Modem.schemes/0`); selects the test block's modulation, so
      the rendered constellation and the BER readout follow the scheme
    * `:delay_scale` - multiplier on the statistical profile's excess tap
      delays (default `1.0`, accepted range `0.1..1000.0`); illustrative time
      scaling, not a calibration
    * `:bounds` - fixed viewport bounds; derived from the world when absent
    * `:receiver_mode` - `:timing_aligned` for explicit offline training;
      otherwise the unchanged legacy block

  Metrics carry the link-budget readout alongside the rendered values:
  `link_budget_mode` (string), `fspl_db` (free-space path loss at the
  first transmitter-receiver separation), `tx_gain_dbi` / `rx_gain_dbi`,
  and `bandwidth_hz` (the effective noise bandwidth in Hz).
  In `:absolute` mode they also carry `received_power_dbm` (aggregate),
  `noise_power_dbm`, `snr_db`, `shadow_loss_db` (the excess loss on the
  strongest path beyond free-space loss), and the per-path lists
  `path_received_power_dbm` / `path_snr_db`.

  These are legacy link-budget fields. The additive `radio` map identifies
  the output unit and separates the path-power sum, the clean-signal and
  noise estimates, and the observed rendered block. Auto uses
  `radio.selection_snr_db` and the zero-signal/noise policy documented in
  `Chronos.LinkMeasurement`, not the legacy `snr_db`.
  """
  @spec from_world(World.t(), keyword()) :: frame()
  def from_world(%World{} = world, opts) do
    {frame, _samples} = frame_and_samples(world, opts)
    frame
  end

  @doc "Builds a frame and returns the exact uncorrected complex block used by its metrics."
  def frame_and_samples(%World{} = world, opts) do
    tick = Keyword.fetch!(opts, :tick)
    bounds = Keyword.get_lazy(opts, :bounds, fn -> Scene.bounds(world) end)

    # One path cache per frame: the metrics/DSP pass and the display-path pass
    # share every computation whose (receiver, options) pair matches.
    cache = %{}
    render_world = select_receiver(world, Keyword.get(opts, :receiver_id))
    {metrics, dsp, samples, render_opts, cache} = do_metrics_and_dsp(render_world, opts, cache)
    carrier_freq_hz = Physics.carrier_freq_hz(opts)
    {paths, display_path_sets} = build_paths(render_world, render_opts, cache)

    frame = %{
      tick: tick,
      time_s: world.time_s,
      bounds: Scene.to_map(bounds),
      nodes:
        world.nodes |> Map.values() |> Enum.sort_by(&to_string(&1.id)) |> Enum.map(&encode_node/1),
      walls:
        world.walls
        |> Map.values()
        |> Enum.sort_by(&to_string(&1.id))
        |> Enum.map(&encode_wall(&1, carrier_freq_hz)),
      paths: paths,
      display_path_sets: display_path_sets,
      model_version: Chronos.Channel.Version.from_opts(opts),
      metrics: metrics,
      dsp: dsp
    }

    {frame, samples}
  end

  defp select_receiver(world, nil), do: world

  defp select_receiver(world, receiver_id) do
    nodes = Map.reject(world.nodes, fn {id, node} -> node.type == :rx and id != receiver_id end)
    %{world | nodes: nodes}
  end

  @doc """
  Computes only the link metrics and DSP snapshot for the first receiver.

  Skips scene encoding and the display-path pass, so JSON API responses do not
  pay for geometry they never return. Takes the same options as `from_world/2`:
  `:tick` is required; `:seed`, `:sample_rate`, `:noise_power`, `:tx_power`,
  `:link_budget`, `:tx_gain_dbi`, `:rx_gain_dbi`, `:noise_figure_db`,
  `:bandwidth_hz`, and `:cable_loss_db` are optional.
  """
  @spec metrics_and_dsp(World.t(), keyword()) :: {map(), map()}
  def metrics_and_dsp(%World{} = world, opts) do
    world = select_receiver(world, Keyword.get(opts, :receiver_id))
    {metrics, dsp, _samples, _render_opts, _cache} = do_metrics_and_dsp(world, opts, %{})
    {metrics, dsp}
  end

  defp do_metrics_and_dsp(world, opts, cache) do
    case render_metrics(world, opts, cache) do
      {:empty, metrics, render_opts, cache} ->
        {metrics, empty_dsp(), [], render_opts, cache}

      {:ok, metrics, samples, capture, render_opts, cache} ->
        dsp = build_dsp(samples)
        dsp = if capture, do: Map.put(dsp, :raw_receiver_capture, capture), else: dsp
        {metrics, dsp, samples, render_opts, cache}
    end
  end

  @doc """
  Computes only the link metrics for the first receiver, skipping the DSP
  snapshot. The CSV export endpoints emit metrics rows and never return
  constellation/waveform/spectrum data, so they avoid the spectrum transform.
  Takes the same options as `from_world/2`: `:tick` is required; `:seed`,
  `:sample_rate`, `:noise_power`, `:tx_power`, `:link_budget`, `:tx_gain_dbi`,
  `:rx_gain_dbi`, `:noise_figure_db`, `:bandwidth_hz`, and `:cable_loss_db`
  are optional.
  """
  @spec metrics(World.t(), keyword()) :: map()
  def metrics(%World{} = world, opts) do
    world = select_receiver(world, Keyword.get(opts, :receiver_id))

    case render_metrics(world, opts, %{}) do
      {:empty, metrics, _render_opts, _cache} -> metrics
      {:ok, metrics, _samples, _capture, _render_opts, _cache} -> metrics
    end
  end

  @doc "Number of complex samples in a selected receiver block."
  @spec sample_count() :: pos_integer()
  def sample_count, do: @constellation_points

  @doc "Returns the same uncorrected first-receiver block used for frame metrics."
  @spec samples(World.t(), keyword()) :: [{float(), float()}]
  def samples(%World{} = world, opts) do
    world = select_receiver(world, Keyword.get(opts, :receiver_id))

    case render_metrics(world, opts, %{}) do
      {:empty, _metrics, _render_opts, _cache} -> []
      {:ok, _metrics, samples, _capture, _render_opts, _cache} -> samples
    end
  end

  @doc "Returns the deterministic noise seed for the selected tick."
  @spec effective_seed(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def effective_seed(seed, tick), do: seed + tick

  defp render_metrics(world, opts, cache) do
    tick = Keyword.fetch!(opts, :tick)
    seed = Keyword.get(opts, :seed, @run_defaults.seed)

    sample_rate =
      opts
      |> Keyword.get(:sample_rate, SampleRate.default())
      |> SampleRate.validate!()

    noise_power = Keyword.get(opts, :noise_power, @run_defaults.noise_power)
    tx_power = Keyword.get(opts, :tx_power, @run_defaults.tx_power)

    render_opts =
      [
        sample_rate: sample_rate,
        noise_power: noise_power,
        seed: effective_seed(seed, tick),
        tx_power: tx_power,
        link_budget: Keyword.get(opts, :link_budget, @run_defaults.link_budget),
        tx_gain_dbi: Keyword.get(opts, :tx_gain_dbi, 0.0),
        rx_gain_dbi: Keyword.get(opts, :rx_gain_dbi, 0.0)
      ] ++
        Keyword.take(opts, [
          :model_version,
          :receiver_mode,
          :channel_model,
          :delay_scale,
          :carrier_freq_hz,
          :noise_figure_db,
          :bandwidth_hz,
          :cable_loss_db,
          :max_bounces,
          :diffraction_model,
          :modulation
        ])

    build_metrics(world, render_opts, cache)
  end

  # This is a separate search for display, with a larger path budget. Keep the
  # legacy flat geometry and publish receiver-scoped IDs in the same order.
  defp build_paths(world, opts, cache) do
    channel_opts = Keyword.put(opts, :max_paths, @display_path_limit)

    {sets, summaries} =
      world
      |> nodes_of_type(:rx)
      |> Enum.map(fn rx ->
        {selection, _cache} = cached_paths(cache, world, rx.id, channel_opts)
        {Enum.map(selection.paths, &encode_path/1), PathProvenance.display(rx.id, selection)}
      end)
      |> Enum.unzip()

    {List.flatten(sets), summaries}
  end

  # One path computation per (receiver, channel options) per frame. The world
  # is immutable for the duration of a frame, so frame-scoped entries cannot go
  # stale; threading the cache explicitly (rather than hiding it in the process
  # dictionary) keeps concurrent frames independent and the data flow visible.
  # The display pass (max_paths 64) and the DSP pass (default cap 32) are
  # deliberately distinct entries: Channel.MultiBounce prunes candidates by
  # max_paths, so a 32-cap result is not necessarily a prefix of the 64-cap one.
  defp cached_paths(cache, world, rx_id, opts) do
    key = {rx_id, opts}

    case cache do
      %{^key => selection} ->
        {selection, cache}

      _ ->
        selection = Channel.path_selection!(world, rx_id, opts)
        {selection, Map.put(cache, key, selection)}
    end
  end

  defp build_metrics(world, opts, cache) do
    # Fail loudly and uniformly on invalid channel opts before the readout
    # math touches them (the path models validate too, but the link metrics
    # run first).
    opts = Physics.validate_opts!(opts)
    link = link_metrics(world, opts)
    requested = Keyword.get(opts, :modulation, :qpsk)
    receiver_mode = Keyword.get(opts, :receiver_mode, :legacy)
    seed = Keyword.fetch!(opts, :seed)

    case nodes_of_type(world, :rx) do
      [] ->
        estimate = LinkMeasurement.estimate([], 0, opts)
        empty_effective = effective_modulation(requested, estimate)

        {:empty,
         empty_metrics()
         |> Map.merge(link)
         |> Map.merge(absolute_metrics([], opts))
         |> Map.merge(modulation_metrics(requested, empty_effective))
         |> Map.put(:dsp_path_set, nil)
         |> put_empty_receiver(receiver_mode, empty_effective, seed)
         |> Map.put(:radio, LinkMeasurement.describe(estimate, nil, nil, requested, opts)), opts,
         cache}

      [rx | _] ->
        # Compute this receiver's paths once and reuse them for the rendered
        # block and the path count (previously two separate calls).
        {selection, cache} = cached_paths(cache, world, rx.id, opts)
        paths = selection.paths

        estimate = LinkMeasurement.estimate(paths, @constellation_points, opts)
        effective_mod = effective_modulation(requested, estimate)

        {bits, tx_block} = tx_block(receiver_mode, effective_mod, seed)
        {rx_block, engine, dsp_path_set} = Sim.render_selected(rx.id, tx_block, opts, selection)
        raw = Packing.unpack_complex!(rx_block)

        {ber, report, samples, capture} =
          receive_block(receiver_mode, tx_block, raw, bits, effective_mod, seed)

        observed_power = Metrics.received_power(samples)

        metrics =
          link
          |> Map.merge(%{
            ber: ber,
            path_count: dsp_path_set.count,
            dsp_path_set: dsp_path_set,
            received_power: observed_power,
            rx_id: to_string(rx.id)
          })
          |> Map.merge(absolute_metrics(paths, opts))
          |> Map.merge(modulation_metrics(requested, effective_mod))
          |> put_receiver_report(report)
          |> Map.put(
            :radio,
            LinkMeasurement.describe(estimate, observed_power, engine, requested, opts)
          )

        {:ok, metrics, samples, capture, opts, cache}
    end
  end

  defp put_empty_receiver(metrics, :legacy, _scheme, _seed), do: Map.put(metrics, :ber, 0.0)

  defp put_empty_receiver(metrics, :timing_aligned, scheme, seed) do
    metrics |> Map.put(:ber, nil) |> put_receiver_report(Report.no_receiver(scheme, seed))
  end

  defp put_receiver_report(metrics, nil), do: metrics
  defp put_receiver_report(metrics, report), do: Map.put(metrics, :receiver, report)

  defp tx_block(:legacy, scheme, _seed),
    do: default_tx_block(@constellation_points * Modem.bits_per_symbol(scheme), scheme)

  defp tx_block(:timing_aligned, scheme, seed),
    do: Packet.encode(scheme, @constellation_points, seed)

  defp receive_block(:legacy, tx_block, raw, bits, scheme, _seed),
    do: {Modem.ber(bits, legacy_decisions(tx_block, raw, scheme)), nil, raw, nil}

  defp receive_block(:timing_aligned, _tx_block, raw, bits, scheme, seed) do
    report = Report.aligned(raw, scheme, bits, seed)

    capture = %{
      payload_offset_samples: Packet.payload_offset(),
      payload_symbols: @constellation_points,
      amplitude_unit: "renderer_amplitude",
      samples: Enum.map(raw, &Tuple.to_list/1)
    }

    {report.ber, report, Packet.payload_window(raw, @constellation_points), capture}
  end

  # This existing QAM demo uses payload circularly for its one-tap estimate.
  # The legacy raw QPSK/BPSK path never enters this correction.
  defp legacy_decisions(tx_block, samples, scheme) when scheme in [:qam16, :qam64] do
    tx_samples = Packing.unpack_complex!(tx_block)

    {num_re, num_im, den} =
      Enum.zip(samples, tx_samples)
      |> Enum.reduce({0.0, 0.0, 0.0}, fn {{ri, rq}, {ti, tq}}, {nr, ni, d} ->
        {nr + ri * ti + rq * tq, ni + rq * ti - ri * tq, d + ti * ti + tq * tq}
      end)

    h_re = if den > 1.0e-12, do: num_re / den, else: 0.0
    h_im = if den > 1.0e-12, do: num_im / den, else: 0.0
    h_sq = h_re * h_re + h_im * h_im

    corrected =
      if h_sq > 1.0e-12 do
        Enum.map(samples, fn {i, q} ->
          {(i * h_re + q * h_im) / h_sq, (q * h_re - i * h_im) / h_sq}
        end)
      else
        samples
      end

    Modem.demodulate(corrected, scheme)
  end

  defp legacy_decisions(_tx_block, samples, scheme), do: Modem.demodulate(samples, scheme)

  # Absolute-power readout (#69): only the :absolute mode adds these fields, so
  # the :normalized and :physical metrics maps stay unchanged. Per-path
  # powers come from each path's amplitude gain (which already carries the
  # Friis spreading, antenna gains, transmit power, and material losses); the
  # aggregate is the mW sum converted back to dBm.
  defp absolute_metrics(paths, opts) do
    if Physics.link_budget_mode(opts) == :absolute do
      noise_dbm = Physics.noise_power_dbm(opts)

      powers =
        paths
        |> Enum.map(&Physics.path_power_dbm(&1.gain, opts))
        |> Enum.reject(&is_nil/1)

      aggregate_dbm = Physics.aggregate_power_dbm(powers)

      %{
        received_power_dbm: aggregate_dbm,
        noise_power_dbm: noise_dbm,
        snr_db: Physics.snr_db(aggregate_dbm, opts),
        shadow_loss_db: shadow_loss_db(paths, powers, opts),
        path_received_power_dbm: powers,
        path_snr_db: Enum.map(powers, &(&1 - noise_dbm))
      }
    else
      %{}
    end
  end

  # Excess loss on the strongest path beyond the free-space reference:
  # for the strongest path, the reference is
  # `Physics.received_power_dbm(path_length, 0, opts)` at that path's
  # geometric length; `shadow_loss_db` is reference minus the strongest
  # path power, clamped at >= 0.0 so a LOS path with no excess loss reads
  # 0.0 rather than a negative float artifact. Nil when there are no paths.
  defp shadow_loss_db([], _powers, _opts), do: nil

  defp shadow_loss_db(paths, powers, opts) do
    case powers do
      [] ->
        nil

      _ ->
        strongest = Enum.max(powers)

        # Pair each path power with its path so the reference is computed
        # at the strongest path's own length, not a global max.
        paired =
          Enum.zip(paths, Enum.map(paths, &Physics.path_power_dbm(&1.gain, opts)))
          |> Enum.reject(fn {_path, power} -> is_nil(power) end)

        case paired do
          [] ->
            nil

          _ ->
            {strongest_path, _strongest_power} =
              Enum.max_by(paired, fn {_path, power} -> power end)

            reference =
              Physics.received_power_dbm(Physics.path_length(strongest_path.points), 0, opts)

            max(reference - strongest, 0.0)
        end
    end
  end

  defp effective_modulation(:auto, estimate), do: LinkMeasurement.select(estimate)
  defp effective_modulation(requested, _estimate), do: requested

  # Modulation readout for the metrics map: the active scheme as a string
  # (so the frame stays JSON-safe and matches the API values), its display
  # label, and the approximate SNR it needs. With AMC the string is the
  # effective (selected) scheme and the label carries the `AMC · ` prefix
  # so the readouts show both the requested mode and the selected scheme.
  defp modulation_metrics(requested, effective_mod) do
    %{
      modulation: Atom.to_string(effective_mod),
      modulation_label:
        if(requested == :auto,
          do: "AMC · #{Modem.label(effective_mod)}",
          else: Modem.label(effective_mod)
        ),
      required_snr_db: Modem.required_snr_db(effective_mod)
    }
  end

  # Link-budget readout for the metrics map: the active mode, the
  # free-space path loss at the first transmitter-receiver separation, and
  # the antenna gains (read-only until the #70 sliders). The mode is a
  # string so the frame stays JSON-safe and matches the API values.
  defp link_metrics(world, opts) do
    %{
      link_budget_mode: opts |> Physics.link_budget_mode() |> to_string(),
      fspl_db: reference_fspl_db(world, opts),
      tx_gain_dbi: Physics.tx_gain_dbi(opts) * 1.0,
      rx_gain_dbi: Physics.rx_gain_dbi(opts) * 1.0,
      tx_power_dbm: Physics.tx_power_dbm(opts),
      carrier_freq_hz: Physics.carrier_freq_hz(opts),
      cable_loss_db: Physics.cable_loss_db(opts) * 1.0,
      noise_figure_db: Physics.noise_figure_db(opts) * 1.0,
      bandwidth_hz: Physics.bandwidth_hz(opts) * 1.0
    }
  end

  defp reference_fspl_db(world, opts) do
    with [tx | _] <- nodes_of_type(world, :tx),
         [rx | _] <- nodes_of_type(world, :rx) do
      Physics.fspl_db(Geometry.distance(tx.pos, rx.pos), opts)
    else
      _ -> 0.0
    end
  end

  defp nodes_of_type(world, type) do
    world
    |> World.nodes_by_type(type)
    |> Enum.sort_by(&to_string(&1.id))
  end

  defp encode_node(%World.Node{id: id, type: type, pos: pos, vel: vel, waypoints: waypoints}) do
    base = %{
      id: to_string(id),
      type: to_string(type),
      pos: tuple_to_list(pos),
      vel: tuple_to_list(vel)
    }

    if waypoints,
      do:
        Map.put(
          base,
          :waypoints,
          Enum.map(waypoints, fn {tick, pos} -> [tick | Tuple.to_list(pos)] end)
        ),
      else: base
  end

  defp encode_wall(
         %World.Wall{
           id: id,
           vertices: vertices,
           normal: normal,
           attenuation_db: att,
           material: material
         },
         carrier_freq_hz
       ) do
    %{
      id: to_string(id),
      vertices: Enum.map(vertices, &tuple_to_list/1),
      normal: tuple_to_list(normal),
      attenuation_db: att,
      material: to_string(material),
      loss_db: Material.reflection_loss_db(%{attenuation_db: att, material: material}),
      transmission_loss_db: Material.transmission_loss_db(%{material: material}, carrier_freq_hz)
    }
  end

  defp encode_path(path) do
    %{
      points: Enum.map(path.points, &tuple_to_list/1),
      kind: to_string(path.kind),
      bounces: path.bounces,
      gain: path.gain,
      delay_s: path.delay_s,
      doppler_hz: path.doppler_hz,
      tx_id: encode_tx_id(Map.get(path, :tx_id))
    }
  end

  # tx_id travels as a string so it matches the encoded node ids exactly;
  # paths built without one keep `nil` so older consumers fall back cleanly.
  defp encode_tx_id(nil), do: nil
  defp encode_tx_id(id), do: to_string(id)

  defp tuple_to_list(tuple) when is_tuple(tuple), do: Tuple.to_list(tuple)

  defp build_dsp(samples) do
    constellation =
      samples
      |> Enum.take(@constellation_points)
      |> Enum.map(fn {re, im} -> [re, im] end)

    waveform =
      samples
      |> Enum.take(@waveform_points)
      |> Enum.map(fn {re, _im} -> re end)

    spectrum = spectrum(waveform, @spectrum_points)

    %{constellation: constellation, spectrum: spectrum, waveform: waveform}
  end

  # Magnitudes of the DFT bins, normalized by the sample count (the historic
  # display convention). This is the DSP snapshot's dominant cost, so
  # power-of-two counts use a radix-2 FFT; other counts keep the exact naive
  # DFT so the function stays total.
  @doc false
  @spec spectrum(list(number()), pos_integer()) :: list(float())
  def spectrum(waveform, points) do
    count = min(length(waveform), points)

    if count == 0 do
      []
    else
      waveform
      |> Enum.take(count)
      |> dft_magnitudes(count)
      |> Enum.map(&(&1 / count))
    end
  end

  defp dft_magnitudes(values, count) do
    case power_of_two_exponent(count) do
      nil -> naive_dft(values, count)
      bits -> fft(values, bits) |> Enum.map(&magnitude/1)
    end
  end

  defp magnitude({re, im}), do: :math.sqrt(re * re + im * im)

  defp power_of_two_exponent(n) when is_integer(n) and n > 0 do
    bits = n |> Integer.to_string(2) |> byte_size() |> Kernel.-(1)
    if Bitwise.bsl(1, bits) == n, do: bits, else: nil
  end

  defp power_of_two_exponent(_n), do: nil

  # Iterative radix-2 Cooley-Tukey FFT (decimation in time): bit-reversal
  # permutation, then log2(n) butterfly stages with precomputed twiddles.
  # Deterministic, no dependency, and O(n log n) instead of O(n^2).
  defp fft(values, bits) do
    n = length(values)

    data =
      values
      |> Enum.with_index()
      |> Enum.reduce(List.duplicate({0.0, 0.0}, n), fn {x, i}, acc ->
        List.replace_at(acc, bit_reverse(i, bits), {x * 1.0, 0.0})
      end)
      |> List.to_tuple()

    data =
      Enum.reduce(1..bits//1, data, fn stage, data ->
        half = Bitwise.bsl(1, stage - 1)
        size = half * 2

        twiddles =
          0..(half - 1)
          |> Enum.map(fn k ->
            angle = -2.0 * :math.pi() * k / size
            {:math.cos(angle), :math.sin(angle)}
          end)
          |> List.to_tuple()

        Enum.reduce(0..(n - size)//size, data, fn start, data ->
          Enum.reduce(0..(half - 1), data, fn k, data ->
            i = start + k
            j = i + half
            {re_i, im_i} = elem(data, i)
            {re_j, im_j} = elem(data, j)
            {tw_re, tw_im} = elem(twiddles, k)
            t_re = tw_re * re_j - tw_im * im_j
            t_im = tw_re * im_j + tw_im * re_j

            data
            |> put_elem(i, {re_i + t_re, im_i + t_im})
            |> put_elem(j, {re_i - t_re, im_i - t_im})
          end)
        end)
      end)

    Tuple.to_list(data)
  end

  defp bit_reverse(i, bits) do
    Enum.reduce(0..(bits - 1)//1, 0, fn bit, acc ->
      if Bitwise.band(i, Bitwise.bsl(1, bit)) != 0 do
        Bitwise.bor(acc, Bitwise.bsl(1, bits - 1 - bit))
      else
        acc
      end
    end)
  end

  # Reference implementation kept for non-power-of-two lengths: the exact
  # O(n^2) DFT the FFT must agree with.
  defp naive_dft(values, count) do
    for k <- 0..(count - 1) do
      {re, im} =
        Enum.reduce(Enum.with_index(values), {0.0, 0.0}, fn {x, n}, {acc_re, acc_im} ->
          angle = -2.0 * :math.pi() * k * n / count
          {acc_re + x * :math.cos(angle), acc_im + x * :math.sin(angle)}
        end)

      :math.sqrt(re * re + im * im)
    end
  end

  @bit_pattern [0, 0, 0, 1, 1, 1, 1, 0]

  @doc """
  Builds the deterministic test block shared by the frame and CSV export,
  modulated and packed. Returns `{bits, packed_block}` so callers can
  compute BER against `bits`.

  The scheme defaults to `:qpsk`, so `default_tx_block/1` keeps producing
  the exact historical block (the fixed bit pattern cycled to `bit_count`
  bits). The other schemes (`:bpsk`, `:qam16`, `:qam64`) use a balanced
  stream instead: symbol index `rem(idx * 7 + 3, M)` for successive symbols
  (`M` = constellation size), which is a permutation hitting every symbol
  equally — over the 128-symbol frame block each symbol appears equally
  often, so the block has exact unit average power. `bit_count` must be a
  multiple of the scheme's bits-per-symbol.
  """
  @spec default_tx_block(pos_integer()) :: {[0 | 1], binary()}
  def default_tx_block(bit_count), do: default_tx_block(bit_count, :qpsk)

  @spec default_tx_block(pos_integer(), Modem.scheme()) :: {[0 | 1], binary()}
  def default_tx_block(bit_count, modulation) do
    bits =
      case modulation do
        scheme when scheme in [:bpsk, :qam16, :qam64] ->
          bits_per_symbol = Modem.bits_per_symbol(scheme)
          modulus = Bitwise.bsl(1, bits_per_symbol)
          symbol_count = div(bit_count + bits_per_symbol - 1, bits_per_symbol)

          Enum.flat_map(0..(symbol_count - 1), fn idx ->
            digits = Integer.digits(rem(idx * 7 + 3, modulus), 2)
            List.duplicate(0, bits_per_symbol - length(digits)) ++ digits
          end)
          |> Enum.take(bit_count)

        _other ->
          @bit_pattern |> Stream.cycle() |> Enum.take(bit_count)
      end

    {bits, bits |> Modem.modulate(modulation) |> Packing.pack_complex()}
  end

  defp empty_metrics do
    %{ber: 0.0, path_count: 0, received_power: 0.0, rx_id: nil}
  end

  defp empty_dsp do
    %{constellation: [], spectrum: [], waveform: []}
  end
end
