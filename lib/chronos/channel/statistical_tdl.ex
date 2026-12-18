defmodule Chronos.Channel.StatisticalTDL do
  @moduledoc """
  Statistical tapped-delay-line (TDL) channel from ITU-R M.1225 profiles.

  This is the optional `{:statistical, profile}` mode of
  `Chronos.Channel.paths_for_rx/3`; the default `:geometric` mode is untouched.
  It replaces the geometric multipath for a TX-RX pair with the taps of a
  standardized reference profile.

  ## Profiles

  The tap delays and average powers are ITU-R M.1225 Annex 2 §1.2.2
  (Tables 3-5), with powers relative to the strongest tap:

  | profile | Doppler spectrum | ITU test speed | taps |
  | --- | --- | --- | --- |
  | `:indoor_a` | Flat | 3 km/h | 6 |
  | `:indoor_b` | Flat | 3 km/h | 6 |
  | `:pedestrian_a` | Classical (Jakes) | 3 km/h | 4 |
  | `:vehicular_a` | Classical (Jakes) | 70 km/h | 6 |

  M.1225 does not fix an indoor speed; indoor profiles use the same 3 km/h
  walking speed as Pedestrian A. The rms delay spreads computed from the
  tables are 37.026 ns (Indoor A), 99.247 ns (Indoor B), 45.994 ns
  (Pedestrian A), and 370.390 ns (Vehicular A).

  ## Channel composition

  `:channel_model` selects the mode: `:geometric` (default) or
  `{:statistical, profile}`. `:delay_scale` (default `1.0`, accepted range
  `0.1..1000.0`) multiplies only the profile's excess tap delays, so it
  stretches the delay spread without touching gains or Doppler. The scaling is
  illustrative time scaling, not a calibration: it does not claim the profile
  was measured at the scaled bandwidth.

  For a TX-RX pair at geometric distance `d`, the reference delay is `d / c`
  and the strongest tap's gain is `Physics.path_gain(d, 0, opts)`. Tap `k`
  has delay `d/c + profile_delay_k * delay_scale`, gain `reference_gain *
  10^(power_k/20)`, and the static carrier phase of its own delay
  (`Physics.path_phase/2`). Walls and node velocities do not affect the
  statistical taps: this mode is a reference-profile demonstration, not a
  calibrated prediction.

  ## Doppler draws

  Each tap's Doppler shift is drawn from a deterministic xorshift64* stream,
  seeded from the `:seed` option (default `1`) and consumed in sorted TX
  order. The 64-bit state is the seed masked to 64 bits (a zero seed uses the
  fixed non-zero state `0x9E3779B97F4A7C15`); one step is
  `x ^= x >> 12; x ^= x << 25; x ^= x >> 27` and the output is
  `(x * 0x2545F4914F6CDD1D) mod 2^64`, mapped to `[0, 1)` as its top 53 bits
  divided by `2^53`.

  With mobile speed `v` and wavelength `λ`, `f_D = v / λ`. For a draw `u`:
  Flat gives `f_D (2u - 1)` and Classical/Jakes gives
  `f_D sin(π (u - 0.5))`. The DSP noise RNG is a separate stream and is not
  touched.

  ## Why statistical mode

  At the default 48 kHz the sample time (20.833 µs) is far larger than any
  M.1225 excess delay (at most 2510 ns), so the channel is flat:
  `T_s >> sigma_tau`. This mode teaches frequency selectivity with the
  standardized profile shapes; it is not a measurement-calibrated model.

  Since #68 the sample rate is a render option (1 kHz to 100 MHz, default
  48 kHz; see `Chronos.SampleRate`), so the same taps also become resolvable
  at high rates: at 100 MHz (`T_s = 10 ns`) Indoor A bins to 0, 5, 11, 17, 29,
  31. The statistical mode is one honest way to show selectivity; the
  high-rate mode resolves the geometric channel too.
  """

  import Bitwise

  alias Chronos.Channel.Path
  alias Chronos.Channel.Physics
  alias Chronos.Geometry
  alias Chronos.SampleRate
  alias Chronos.World

  @type profile_id :: :indoor_a | :indoor_b | :pedestrian_a | :vehicular_a
  @type doppler_spectrum :: :flat | :classical
  @type tap :: {float(), float()}
  @type profile :: %{
          id: profile_id(),
          doppler: doppler_spectrum(),
          speed_kmh: float(),
          taps: [tap()]
        }
  @type opts :: keyword()

  @profiles [:indoor_a, :indoor_b, :pedestrian_a, :vehicular_a]

  # ITU-R M.1225 Annex 2 §1.2.2 Tables 3-5: {delay_ns, average_power_db}.
  # Powers are relative to the strongest tap (0 dB).
  @profile_defs %{
    indoor_a: %{
      id: :indoor_a,
      doppler: :flat,
      speed_kmh: 3.0,
      taps: [
        {0.0, 0.0},
        {50.0, -3.0},
        {110.0, -10.0},
        {170.0, -18.0},
        {290.0, -26.0},
        {310.0, -32.0}
      ]
    },
    indoor_b: %{
      id: :indoor_b,
      doppler: :flat,
      speed_kmh: 3.0,
      taps: [
        {0.0, 0.0},
        {100.0, -3.6},
        {200.0, -7.2},
        {300.0, -10.8},
        {500.0, -18.0},
        {700.0, -25.2}
      ]
    },
    pedestrian_a: %{
      id: :pedestrian_a,
      doppler: :classical,
      speed_kmh: 3.0,
      taps: [{0.0, 0.0}, {110.0, -9.7}, {190.0, -19.2}, {410.0, -22.8}]
    },
    vehicular_a: %{
      id: :vehicular_a,
      doppler: :classical,
      speed_kmh: 70.0,
      taps: [
        {0.0, 0.0},
        {310.0, -1.0},
        {710.0, -9.0},
        {1090.0, -10.0},
        {1730.0, -15.0},
        {2510.0, -20.0}
      ]
    }
  }

  @default_channel_model :geometric
  @default_delay_scale 1.0
  @delay_scale_range {0.1, 1000.0}
  @u64_mask 0xFFFFFFFFFFFFFFFF
  @xorshift_multiplier 0x2545F4914F6CDD1D
  @tdl_seed_mix 0x9E3779B97F4A7C15
  @zero_seed_state 0xBF58476D1CE4E5B9
  @two53 9_007_199_254_740_992.0
  @kmh_to_mps 1.0 / 3.6
  @ns_to_s 1.0e-9

  @doc "The supported profile ids."
  @spec profiles() :: [profile_id()]
  def profiles, do: @profiles

  @doc """
  Returns a profile descriptor: `%{id, doppler, speed_kmh, taps}`.

  Raises `ArgumentError` for an unknown profile.
  """
  @spec profile(profile_id()) :: profile()
  def profile(id) do
    case Map.fetch(@profile_defs, id) do
      {:ok, profile} ->
        profile

      :error ->
        raise ArgumentError,
              "unknown statistical TDL profile: #{inspect(id)}; expected one of #{inspect(@profiles)}"
    end
  end

  @doc "The profile's tap table as `{delay_ns, average_power_db}` pairs."
  @spec taps(profile_id()) :: [tap()]
  def taps(id), do: profile(id).taps

  @doc """
  Nearest sample index of each profile tap at `sample_rate`.

  Computes `round(delay_ns * 1e-9 * sample_rate)` from the profile's tap table
  (never a hardcoded list), so it shows when a profile is resolvable: two taps
  share an index exactly when they round to the same sample. At 48 kHz every
  M.1225 tap rounds to 0 (`T_s >> sigma_tau`); at 100 MHz (`T_s = 10 ns`)
  Indoor A gives `[0, 5, 11, 17, 29, 31]`. The sample rate is validated against
  `Chronos.SampleRate.range/0`.
  """
  @spec tap_sample_indices(profile_id(), number()) :: [integer()]
  def tap_sample_indices(id, sample_rate) do
    sample_rate = SampleRate.validate!(sample_rate)

    Enum.map(taps(id), fn {delay_ns, _power_db} ->
      round(delay_ns * @ns_to_s * sample_rate)
    end)
  end

  @doc "The profile's Doppler spectrum: `:flat` or `:classical` (Jakes)."
  @spec doppler_spectrum(profile_id()) :: doppler_spectrum()
  def doppler_spectrum(id), do: profile(id).doppler

  @doc "The profile's ITU test speed in km/h."
  @spec speed_kmh(profile_id()) :: float()
  def speed_kmh(id), do: profile(id).speed_kmh

  @doc """
  rms delay spread of the profile in nanoseconds.

  `sqrt(sum(p_i t_i^2)/sum(p_i) - (sum(p_i t_i)/sum(p_i))^2)` with
  `p_i = 10^(dB_i/10)` and `t_i` in nanoseconds.
  """
  @spec rms_delay_spread_ns(profile_id()) :: float()
  def rms_delay_spread_ns(id) do
    {total_power, first_moment, second_moment} =
      Enum.reduce(taps(id), {0.0, 0.0, 0.0}, fn {delay, db}, {power_sum, first, second} ->
        power = :math.pow(10.0, db / 10.0)
        {power_sum + power, first + power * delay, second + power * delay * delay}
      end)

    mean = first_moment / total_power
    :math.sqrt(max(second_moment / total_power - mean * mean, 0.0))
  end

  @doc """
  Parses `:channel_model` into `:geometric` or `{:statistical, profile}`.

  Defaults to `:geometric`. Raises `ArgumentError` for an unknown shape or
  profile (see `validate_opts!/1`).
  """
  @spec channel_model(opts()) :: :geometric | {:statistical, profile_id()}
  def channel_model(opts) do
    case Keyword.get(opts, :channel_model, @default_channel_model) do
      :geometric ->
        :geometric

      {:statistical, id} ->
        {:statistical, profile(id).id}

      other ->
        raise ArgumentError,
              ":channel_model must be :geometric or {:statistical, profile}, got: #{inspect(other)}"
    end
  end

  @doc "The delay-scale multiplier (default `1.0`)."
  @spec delay_scale(opts()) :: number()
  def delay_scale(opts), do: Keyword.get(opts, :delay_scale, @default_delay_scale)

  @doc "The default delay scale, `1.0` (the profile's tabulated delays)."
  @spec default_delay_scale() :: float()
  def default_delay_scale, do: @default_delay_scale

  @doc "The accepted `:delay_scale` range, `{0.1, 1000.0}` (inclusive)."
  @spec delay_scale_range() :: {float(), float()}
  def delay_scale_range, do: @delay_scale_range

  @doc """
  Returns true when `value` is a finite number in `delay_scale_range/0`.

  The lower bound keeps the tap delays ordered and positive; the upper bound
  keeps the largest M.1225 excess delay (`2510 ns * 1000 = 2.51 ms`, about
  120 samples at 48 kHz) finite while spanning many sample periods, so the
  illustrative scaling can actually demonstrate selectivity.
  """
  @spec valid_delay_scale?(term()) :: boolean()
  def valid_delay_scale?(value) do
    {minimum, maximum} = @delay_scale_range
    Physics.finite?(value) and value >= minimum and value <= maximum
  end

  @doc "The tap-draw seed (default `1`)."
  @spec seed(opts()) :: non_neg_integer()
  def seed(opts), do: Keyword.get(opts, :seed, Chronos.RunState.Options.default_seed())

  @doc """
  Validates the statistical-TDL options, raising `ArgumentError` on the
  first invalid value.

  Checked: `:channel_model` is `:geometric` or `{:statistical, profile}` with
  a known profile; `:delay_scale` is a finite number in `delay_scale_range/0`
  when present; `:seed` is a non-negative integer when the statistical mode is
  selected. Returns `opts` unchanged.
  """
  @spec validate_opts!(opts()) :: opts()
  def validate_opts!(opts) do
    _mode = channel_model(opts)

    case Keyword.fetch(opts, :delay_scale) do
      {:ok, value} ->
        unless valid_delay_scale?(value) do
          {minimum, maximum} = @delay_scale_range

          raise ArgumentError,
                ":delay_scale must be a finite number in #{inspect(minimum)}..#{inspect(maximum)}, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    case Keyword.fetch(opts, :seed) do
      {:ok, value} ->
        unless is_integer(value) and value >= 0 do
          raise ArgumentError, ":seed must be a non-negative integer, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    opts
  end

  @doc """
  Builds the statistical taps for every transmitter in `txs` toward `rx`.

  `txs` should already be in a deterministic order (Channel sorts by id); the
  seeded draw stream is consumed across the pairs in that order. Returns
  ordinary `Chronos.Channel.Path` structs with `kind: :statistical`, the
  straight TX-RX line as `points`, and one path per profile tap. The caller
  sorts and caps them like any other paths.

  ## Options

    * `:channel_model` - `{:statistical, profile}` selects the profile
      (`:geometric` is meaningless here and raises)
    * `:delay_scale` - multiplies the profile's excess delays (default `1.0`)
    * `:seed` - seed for the tap draw stream (default `1`)
    * `:speed_of_light`, `:carrier_freq_hz`, `:global_gain`, `:tx_power`,
      `:link_budget`, `:tx_gain_dbi`, `:rx_gain_dbi` - the shared propagation
      options from `Chronos.Channel.Physics`
  """
  @spec paths([World.Node.t()], World.Node.t(), opts()) :: [Path.t()]
  def paths(txs, %World.Node{} = rx, opts) when is_list(txs) do
    opts = Physics.validate_opts!(opts)
    opts = validate_opts!(opts)

    case channel_model(opts) do
      :geometric ->
        raise ArgumentError,
              "Chronos.Channel.StatisticalTDL.paths/3 requires :channel_model {:statistical, profile}"

      {:statistical, id} ->
        profile = profile(id)
        wavelength = Physics.wavelength(opts)
        scale = delay_scale(opts)
        state = seed_state(seed(opts))

        {paths, _state} =
          Enum.flat_map_reduce(txs, state, fn tx, state ->
            tap_paths(tx, rx, profile, wavelength, scale, opts, state)
          end)

        paths
    end
  end

  defp tap_paths(tx, rx, profile, wavelength, scale, opts, state) do
    distance = Geometry.distance(tx.pos, rx.pos)
    reference_delay = distance / Physics.speed_of_light(opts)
    reference_gain = Physics.path_gain(distance, 0.0, opts)

    Enum.map_reduce(Enum.with_index(profile.taps), state, fn {{delay_ns, power_db}, index},
                                                             state ->
      {u, state} = next_uniform(state)
      delay_s = reference_delay + delay_ns * @ns_to_s * scale

      path = %Path{
        delay_s: delay_s,
        gain: reference_gain * Physics.db_to_linear(power_db),
        doppler_hz: doppler_hz(profile, u, wavelength),
        phase: Physics.path_phase(delay_s, opts),
        kind: :statistical,
        bounces: 0,
        points: [tx.pos, rx.pos],
        interactions: [],
        tx_id: tx.id,
        profile_tap: {profile.id, index}
      }

      {path, state}
    end)
  end

  defp doppler_hz(profile, u, wavelength) do
    max_doppler = profile.speed_kmh * @kmh_to_mps / wavelength

    case profile.doppler do
      :flat -> max_doppler * (2.0 * u - 1.0)
      :classical -> max_doppler * :math.sin(:math.pi() * (u - 0.5))
    end
  end

  # xorshift64*: the state update is the classic 12/25/27 shift triple and the
  # output is the state times the standard 64-bit multiplier. Seed initialization
  # mixes the 64-bit seed and steps once so small consecutive seeds do not
  # correlate linearly and seed 0 does not collide with the DSP noise stream.
  defp seed_state(seed) do
    mixed = band(bxor(seed, @tdl_seed_mix), @u64_mask)
    initial = if mixed == 0, do: @zero_seed_state, else: mixed
    {_discard, warmed} = next_uniform(initial)
    warmed
  end

  defp next_uniform(state) do
    x = band(bxor(state, state >>> 12), @u64_mask)
    x = band(bxor(x, x <<< 25), @u64_mask)
    x = band(bxor(x, x >>> 27), @u64_mask)
    output = band(x * @xorshift_multiplier, @u64_mask)

    {(output >>> 11) / @two53, x}
  end
end
