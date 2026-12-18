defmodule Chronos.Channel.Physics do
  @moduledoc """
  Shared propagation math used by every geometric path model.

  The helpers here are deliberately small and deterministic. They own the
  conventions that the LOS, reflection, transmission, diffraction, and
  multi-bounce models must agree on:

    * free-space amplitude decays as `1 / distance`, normalized at one metre,
      in the default `:normalized` link-budget mode. The opt-in `:physical`
      mode uses the Friis amplitude `(λ / (4πd)) * sqrt(Gt * Gr)` with
      `Gt = 10^(tx_gain_dbi / 10)` and `Gr = 10^(rx_gain_dbi / 10)`; the
      `:absolute` mode uses the same Friis spreading and adds the dBm readout
      (`noise_power_dbm/1`, `received_power_dbm/2`, `snr_db/2`);
    * material losses are decibels and are converted with `db_to_linear/1`;
    * transmit power (`:tx_power`, integer dBm) scales every path gain as a
      relative dB offset from the default, which calibrates the one-metre
      unit-gain normalization. It composes multiplicatively with the antenna
      gains of the physical link-budget mode;
    * Doppler uses the first and last leg of a path, projected onto the
      transmitter and receiver velocities respectively;
    * every path carries the static carrier phase it accumulates over its
      propagation delay, `phase = -2 * pi * f_c * delay_s` wrapped to
      `-pi..pi` (`path_phase/2`). A reflection adds `pi` (the hard-boundary
      convention for a denser dielectric, `reflection_phase/1`); transmission
      and diffraction add no phase beyond the delay phase. The material
      catalogue has no complex reflection coefficients, so the reflection
      phase is illustrative, not calibrated.

  Keeping the conventions in one module means each path model only has to
  describe *where* the path goes and *what* it loses.
  """

  alias Chronos.Channel.Version
  alias Chronos.Geometry
  alias Chronos.SampleRate

  @default_speed_of_light 299_792_458.0
  @default_carrier_freq_hz 2.4e9
  @carrier_freq_presets [
    915_000_000,
    2_400_000_000,
    5_800_000_000,
    28_000_000_000,
    60_000_000_000
  ]
  @default_tx_power_dbm 10
  @min_tx_power_dbm 0
  @max_tx_power_dbm 30
  @default_antenna_gain_dbi 0.0
  # The dashboard-slider / JSON-API antenna-gain range: wide enough for a
  # lossy or a directional antenna, narrow enough to stay well inside the
  # arithmetic-safety bound below. Step 0.5 dBi in the UI.
  @antenna_gain_range {-10.0, 30.0}
  # Caps 10^((tx + rx) / 20) <= 1.0e15 so packed f32 path gains stay finite
  # across tx_power 0..30 dBm and sub-metre distances.
  @max_antenna_gain_dbi 150.0
  @link_budget_modes [:normalized, :physical, :absolute]
  @default_link_budget :normalized

  # Diffraction model selection (issue #66). The knife-edge model is the
  # default; UTD is opt-in. The material defaults are concrete-like
  # illustrative values (relative permittivity, conductivity) used only by the
  # UTD model through its face reflection coefficients.
  @diffraction_models [:knife_edge, :utd]
  @default_diffraction_model :knife_edge
  @polarizations [:soft, :hard, :average]
  @default_polarization :soft
  @default_relative_permittivity 5.3
  @default_conductivity_s_per_m 0.01
  @max_relative_permittivity 1.0e6
  @max_conductivity_s_per_m 1.0e6

  # Absolute-power terms (issue #69). The defaults follow the ITU-R M.1225
  # Table 6 template (5 dB receiver noise figure, 2 dB cable loss); they are
  # illustrative starting points, not measurement calibration.
  @thermal_noise_dbm_per_hz -174.0
  @default_noise_figure_db 5.0
  @max_noise_figure_db 100.0
  @default_cable_loss_db 2.0
  @max_cable_loss_db 1000.0
  @max_bandwidth_hz 1.0e12

  @doc "Receiver noise-figure range in dB, `{0.0, 100.0}`."
  @spec noise_figure_range() :: {float(), float()}
  def noise_figure_range, do: {0.0, @max_noise_figure_db}

  @doc "Receiver bandwidth range in Hz, `{1.0, 1.0e12}`."
  @spec bandwidth_range() :: {float(), float()}
  def bandwidth_range, do: {1.0, @max_bandwidth_hz}

  @doc "Receiver cable-loss range in dB, `{0.0, 1000.0}`."
  @spec cable_loss_range() :: {float(), float()}
  def cable_loss_range, do: {0.0, @max_cable_loss_db}

  @doc "Default receiver noise figure in dB (`5.0`)."
  @spec default_noise_figure_db() :: float()
  def default_noise_figure_db, do: @default_noise_figure_db

  @doc "Default receiver cable loss in dB (`2.0`)."
  @spec default_cable_loss_db() :: float()
  def default_cable_loss_db, do: @default_cable_loss_db

  @type vec3 :: Geometry.vec3()
  @type opts :: keyword()

  @doc "Speed of light in metres per second (default `299_792_458.0`)."
  @spec speed_of_light(opts()) :: float()
  def speed_of_light(opts), do: Keyword.get(opts, :speed_of_light, @default_speed_of_light)

  @doc "Carrier frequency in hertz (default `2.4e9`)."
  @spec carrier_freq_hz(opts()) :: float()
  def carrier_freq_hz(opts), do: Keyword.get(opts, :carrier_freq_hz, @default_carrier_freq_hz)

  @doc "Multi-band carrier-frequency presets in Hz (915 MHz .. 60 GHz)."
  @spec carrier_freq_presets() :: [pos_integer()]
  def carrier_freq_presets, do: @carrier_freq_presets

  @doc "Default carrier frequency preset, `2_400_000_000` Hz (2.4 GHz)."
  @spec default_carrier_freq_hz() :: pos_integer()
  def default_carrier_freq_hz, do: 2_400_000_000

  @doc "Returns true when `hz` is one of the carrier-frequency presets."
  @spec valid_carrier_freq_hz?(term()) :: boolean()
  def valid_carrier_freq_hz?(hz), do: is_integer(hz) and hz in @carrier_freq_presets

  @doc "Carrier wavelength in metres."
  @spec wavelength(opts()) :: float()
  def wavelength(opts), do: speed_of_light(opts) / carrier_freq_hz(opts)

  @doc """
  Wraps an angle in radians into `-pi..pi`.

  Uses `:math.fmod/2` rather than `atan2(sin, cos)` so the result is exact for
  representable multiples of `pi` and does not depend on libm trigonometry.
  """
  @spec wrap_phase(number()) :: float()
  def wrap_phase(phase) when is_number(phase) do
    two_pi = 2.0 * :math.pi()
    wrapped = :math.fmod(phase, two_pi)

    result =
      cond do
        wrapped > :math.pi() -> wrapped - two_pi
        wrapped < -:math.pi() -> wrapped + two_pi
        true -> wrapped
      end

    if result == 0.0, do: 0.0, else: result
  end

  @doc """
  Static carrier phase accumulated over a propagation delay, in radians.

  `phase = wrap(-2 * pi * f_c * delay_s)`, wrapped to `-pi..pi`. This is the
  phase the DSP rotates each path by (`exp(j * (2*pi*doppler_hz*t + phase))`);
  without it every path would start in phase at `t = 0` and only the baseband
  sample-grid delay would shape interference.
  """
  @spec path_phase(float(), opts()) :: float()
  def path_phase(delay_s, opts) when is_number(delay_s) do
    f = carrier_freq_hz(opts)

    try do
      wrap_phase(-2.0 * :math.pi() * f * delay_s)
    rescue
      ArithmeticError ->
        rem_delay = :math.fmod(delay_s, 1.0 / f)
        wrap_phase(-2.0 * :math.pi() * f * rem_delay)
    end
  end

  @doc """
  Phase added by `bounces` reflections, in radians, wrapped to `-pi..pi`.

  A reflection off a wall bounding a denser dielectric contributes `pi`
  (the hard-boundary convention), so a multi-bounce path accumulates
  `bounces * pi`. The material catalogue has no complex reflection
  coefficients, so this convention is illustrative rather than calibrated.
  """
  @spec reflection_phase(non_neg_integer()) :: float()
  def reflection_phase(bounces) when is_integer(bounces) and bounces >= 0 do
    if rem(bounces, 2) == 0, do: 0.0, else: :math.pi()
  end

  @doc "Converts a decibel ratio to a linear amplitude ratio."
  @spec db_to_linear(number()) :: float()
  def db_to_linear(db), do: :math.pow(10.0, db / 20.0)

  @doc "The supported link-budget modes, `[:normalized, :physical, :absolute]`."
  @spec link_budget_modes() :: [:normalized | :physical | :absolute]
  def link_budget_modes, do: @link_budget_modes

  @doc "The default link-budget mode, `:normalized`."
  @spec default_link_budget() :: :normalized
  def default_link_budget, do: @default_link_budget

  @doc """
  Link-budget mode from `:link_budget` (default `:normalized`).

  `:normalized` keeps the historical one-metre unit-gain amplitude `1 / d`.
  `:physical` applies the Friis amplitude `(λ / (4πd)) * sqrt(Gt * Gr)`.
  `:absolute` applies the same Friis spreading and enables the absolute-power
  readout in dBm (`noise_power_dbm/1`, `received_power_dbm/2`, `snr_db/2`).
  """
  @spec link_budget_mode(opts()) :: :normalized | :physical | :absolute
  def link_budget_mode(opts), do: Keyword.get(opts, :link_budget, @default_link_budget)

  @doc """
  Diffraction model from `:diffraction_model` (default `:knife_edge`).

  `:knife_edge` is the corrected ITU-R P.526 single-edge model
  (`Chronos.Channel.Diffraction`); `:utd` selects the opt-in ITU-R P.526 §6
  uniform theory of diffraction for a finitely conducting wedge. UTD never
  replaces the knife-edge model silently: it must be requested explicitly.
  """
  @spec diffraction_model(opts()) :: :knife_edge | :utd
  def diffraction_model(opts),
    do: Keyword.get(opts, :diffraction_model, @default_diffraction_model)

  @doc """
  Polarization convention for the UTD model, `:soft | :hard | :average`
  (default `:soft`).

  `:soft` is perpendicular (TE) polarization, `:hard` is parallel (TM)
  polarization, and `:average` is the arithmetic mean of the two complex
  diffraction coefficients. Chronos carries no polarization state, so the
  choice is illustrative; it has no effect on the knife-edge model.
  """
  @spec polarization(opts()) :: :soft | :hard | :average
  def polarization(opts), do: Keyword.get(opts, :polarization, @default_polarization)

  @doc """
  Relative permittivity of the diffracting wedge material (default `5.3`,
  concrete-like and illustrative).

  Used only by the UTD model, through the face reflection coefficients
  `R0`/`Rn`; the material catalogue is unchanged.
  """
  @spec relative_permittivity(opts()) :: number()
  def relative_permittivity(opts),
    do: Keyword.get(opts, :relative_permittivity, @default_relative_permittivity)

  @doc """
  Conductivity of the diffracting wedge material in S/m (default `0.01`,
  concrete-like and illustrative).

  Used only by the UTD model, through the complex relative permittivity
  `eta = relative_permittivity - j * 18e9 * conductivity / frequency_hz`.
  """
  @spec conductivity_s_per_m(opts()) :: number()
  def conductivity_s_per_m(opts),
    do: Keyword.get(opts, :conductivity_s_per_m, @default_conductivity_s_per_m)

  @doc "Transmit antenna gain in dBi (default `0.0`)."
  @spec tx_gain_dbi(opts()) :: number()
  def tx_gain_dbi(opts), do: Keyword.get(opts, :tx_gain_dbi, @default_antenna_gain_dbi)

  @doc "Receive antenna gain in dBi (default `0.0`)."
  @spec rx_gain_dbi(opts()) :: number()
  def rx_gain_dbi(opts), do: Keyword.get(opts, :rx_gain_dbi, @default_antenna_gain_dbi)

  @doc """
  The antenna-gain range in dBi for the dashboard sliders and JSON API,
  `{-10.0, 30.0}` (slider step `0.5`).

  `validate_opts!/1` keeps the wider arithmetic-safety bound (magnitude
  `<= 1000` dBi) for library callers; the interactive surface is deliberately
  narrower and `Chronos.SimServer` clamps runtime changes to this range.
  """
  @spec antenna_gain_range() :: {float(), float()}
  def antenna_gain_range, do: @antenna_gain_range

  @doc "The default antenna gain in dBi, `0.0`."
  @spec default_antenna_gain_dbi() :: float()
  def default_antenna_gain_dbi, do: @default_antenna_gain_dbi

  @doc """
  Combined antenna amplitude gain `sqrt(Gt * Gr)`.

  `Gt = 10^(tx_gain_dbi / 10)` and `Gr = 10^(rx_gain_dbi / 10)`, so the
  defaults are exactly `1.0`; negative dBi yields an amplitude below one.
  """
  @spec antenna_gain(opts()) :: float()
  def antenna_gain(opts) do
    db_to_linear(tx_gain_dbi(opts) + rx_gain_dbi(opts))
  end

  @doc """
  Receiver noise figure in dB (default `5.0`, the ITU-R M.1225 Table 6
  template value; illustrative, not a calibration).
  """
  @spec noise_figure_db(opts()) :: number()
  def noise_figure_db(opts), do: Keyword.get(opts, :noise_figure_db, @default_noise_figure_db)

  @doc """
  Receiver bandwidth in hertz, `:bandwidth_hz` (default: `:sample_rate`, or
  `Chronos.SampleRate.default/0` when neither is given).
  """
  @spec bandwidth_hz(opts()) :: number()
  def bandwidth_hz(opts) do
    Keyword.get(opts, :bandwidth_hz, Keyword.get(opts, :sample_rate, SampleRate.default()))
  end

  @doc """
  Cable/feed-line loss in dB (default `2.0`, the ITU-R M.1225 Table 6 template
  value; illustrative, not a calibration). Applied as a loss to the received
  power.
  """
  @spec cable_loss_db(opts()) :: number()
  def cable_loss_db(opts), do: Keyword.get(opts, :cable_loss_db, @default_cable_loss_db)

  @doc """
  Thermal noise power in dBm, `-174 + 10 log10(B_hz) + NF`.

  `-174 dBm/Hz` is the room-temperature (290 K) thermal noise floor,
  `B_hz` is `bandwidth_hz/1`, and `NF` is `noise_figure_db/1`.
  """
  @spec noise_power_dbm(opts()) :: float()
  def noise_power_dbm(opts) do
    @thermal_noise_dbm_per_hz + 10.0 * :math.log10(bandwidth_hz(opts)) + noise_figure_db(opts)
  end

  @doc """
  Linear complex-noise power the renderer injects for `opts`.

  The sample chain is calibrated to the link budget's transmit reference: a
  unit-amplitude symbol is `10 dBm`, so a mean complex power `P` is
  `10 + 10 log10(P)` dBm. In `:absolute` mode the injected noise is the
  receiver's thermal floor plus noise figure, `noise_power_dbm/1`, converted
  into that same linear sample domain:

      10 ** ((noise_power_dbm(opts) - 10) / 10)

  Passing this scalar to the renderer makes the noise it injects equal to the
  readout's `noise_power_dbm/1`. In `:normalized` and `:physical` modes there
  is no dBm noise readout, so the historical raw `:noise_power` linear scalar
  (default `0.0`) is returned unchanged and existing renders stay identical.
  """
  @spec render_noise_power(opts()) :: float()
  def render_noise_power(opts) do
    case link_budget_mode(opts) do
      :absolute -> opts |> noise_power_dbm() |> dbm_to_sample_power()
      _ -> Keyword.get(opts, :noise_power, 0.0) * 1.0
    end
  end

  @doc """
  Received power in dBm for a free-space path,
  `Pt + Gt + Gr - FSPL - cable_loss`, with no extra path loss.

  See `received_power_dbm/3` for the variant that also subtracts a path loss.
  """
  @spec received_power_dbm(number(), opts()) :: float()
  def received_power_dbm(distance, opts), do: received_power_dbm(distance, 0.0, opts)

  @doc """
  Received power in dBm for a path with an extra `loss_db`:
  `Pt + Gt + Gr - FSPL(distance) - loss_db - cable_loss`.

  The cable loss is `cable_loss_db/1`; `Pt` is `tx_power_dbm/1`, and the
  antenna gains are `tx_gain_dbi/1` / `rx_gain_dbi/1`.
  """
  @spec received_power_dbm(number(), number(), opts()) :: float()
  def received_power_dbm(distance, loss_db, opts)
      when is_number(distance) and is_number(loss_db) do
    tx_power_dbm(opts) + tx_gain_dbi(opts) + rx_gain_dbi(opts) - fspl_db(distance, opts) -
      loss_db - cable_loss_db(opts)
  end

  @doc """
  Received power in dBm for one path amplitude gain, calibrated to the
  model's 10 dBm default transmit power.

  Every path gain is `free_space_gain * loss * tx_gain * global_gain`, so
  inverting the calibration gives
  `10 + 20 log10(|gain| / |global_gain|) - cable_loss`. This is the per-path
  value behind `Chronos.SimFrame`'s absolute readout; it includes the path's
  material/diffraction loss because those are already in `gain`. Returns
  `nil` for a zero gain or a zero global gain.
  """
  @spec path_power_dbm(number(), opts()) :: float() | nil
  def path_power_dbm(gain, opts) when is_number(gain) and gain != 0.0 do
    global = abs(global_gain(opts))

    if finite_positive?(global) do
      @default_tx_power_dbm +
        20.0 * (:math.log10(abs(gain)) - :math.log10(global)) -
        cable_loss_db(opts)
    end
  end

  def path_power_dbm(_gain, _opts), do: nil

  @doc """
  Linear sample-domain amplitude the renderer packs for a path `gain` so the
  rendered samples match the absolute dBm readout.

  `path_power_dbm/2` is the single calibration shared by the readout and the
  renderer: it attributes `10 + 20 log10(amp)` dBm to a path, where `amp` is
  the packed amplitude. In `:absolute` mode this returns the linear form of
  that exact readout,

      10 ** ((path_power_dbm(gain, opts) - 10) / 20)
        = |gain| / |global_gain| * 10 ** (-cable_loss_db(opts) / 20),

  so the packed gain already carries the receiver cable loss (and the
  readout's global-gain normalization) and the samples measure the per-path
  power the readout reports. Deriving the packed amplitude from the readout
  itself keeps the two chains from drifting. In `:normalized` and
  `:physical` modes there is no dBm readout to align to, so `gain` is
  returned unchanged and existing renders stay bit-identical. A `nil` readout
  (zero gain or a non-positive/non-finite global gain) packs the original
  gain.
  """
  @spec render_path_gain(number(), opts()) :: number()
  def render_path_gain(gain, opts) when is_number(gain) do
    if link_budget_mode(opts) == :absolute do
      case path_power_dbm(gain, opts) do
        nil -> gain
        dbm -> dbm_to_sample_amplitude(dbm)
      end
    else
      gain
    end
  end

  def render_path_gain(gain, _opts), do: gain

  @doc "Converts positive mean complex sample power to calibrated dBm; zero has no finite dBm."
  @spec sample_power_dbm(number()) :: float() | nil
  def sample_power_dbm(power) when is_number(power) and power > 0.0,
    do: @default_tx_power_dbm + 10.0 * :math.log10(power)

  def sample_power_dbm(_power), do: nil

  # dBm -> linear mean complex sample power. A unit-amplitude symbol is the
  # 10 dBm transmit reference, so dBm = 10 + 10 log10(power).
  defp dbm_to_sample_power(dbm), do: :math.pow(10.0, (dbm - @default_tx_power_dbm) / 10.0)

  # dBm -> linear sample amplitude. dBm = 10 + 20 log10(amplitude).
  defp dbm_to_sample_amplitude(dbm),
    do: :math.pow(10.0, (dbm - @default_tx_power_dbm) / 20.0)

  @doc """
  Sums powers given in dBm by converting each to mW, adding, and converting
  back to dBm. Two equal paths are `10 log10(2) = 3.0103 dB` above one.

  Returns `nil` for an empty list (or a list of `nil`s): no paths means no
  received power, which is not `0 dBm`.
  """
  @spec aggregate_power_dbm([number() | nil]) :: float() | nil
  def aggregate_power_dbm(powers) when is_list(powers) do
    powers
    |> Enum.reject(&is_nil/1)
    |> case do
      [] ->
        nil

      non_nil ->
        max_p = Enum.max(non_nil) * 1.0

        total =
          Enum.reduce(non_nil, 0.0, fn dbm, acc ->
            acc + :math.pow(10.0, (dbm - max_p) / 10.0)
          end)

        max_p + 10.0 * :math.log10(total)
    end
  end

  @doc """
  Signal-to-noise ratio in dB, `received_power_dbm - noise_power_dbm`.

  Returns `nil` when the received power is `nil` (no paths).
  """
  @spec snr_db(number() | nil, opts()) :: float() | nil
  def snr_db(nil, _opts), do: nil

  def snr_db(received_dbm, opts) when is_number(received_dbm),
    do: received_dbm - noise_power_dbm(opts)

  @doc """
  Free-space path loss in dB, `20 log10(4πd / λ)`.

  The spreading loss for a straight-line separation of `distance` metres at
  the carrier frequency; it excludes antenna gains and transmit power. A
  non-positive distance returns `0.0`.
  """
  @spec fspl_db(number(), opts()) :: float()
  def fspl_db(distance, opts) when is_number(distance) and distance > 0.0 do
    20.0 * :math.log10(4.0 * :math.pi() * distance / wavelength(opts))
  end

  def fspl_db(_distance, _opts), do: 0.0

  @doc """
  Free-space amplitude at `distance`.

  In the default `:normalized` mode this is `1 / distance`, unit gain at one
  metre. In `:physical` (and `:absolute`) mode it is the Friis amplitude
  `(λ / (4πd)) * sqrt(Gt * Gr)`. A non-positive distance keeps the historical
  unit gain.
  """
  @spec free_space_gain(float(), opts()) :: float()
  def free_space_gain(distance, opts) when is_number(distance) and distance > 0.0 do
    case link_budget_mode(opts) do
      mode when mode in [:physical, :absolute] ->
        wavelength(opts) / (4.0 * :math.pi() * distance) * antenna_gain(opts)

      :normalized ->
        1.0 / distance
    end
  end

  def free_space_gain(_distance, _opts), do: 1.0

  @doc """
  Free-space amplitude in the default `:normalized` mode, unit gain at one
  metre. See `free_space_gain/2` for the physical link-budget mode.
  """
  @spec free_space_gain(float()) :: float()
  def free_space_gain(distance), do: free_space_gain(distance, [])

  @doc "Total geometric length of a polyline path."
  @spec path_length([vec3()]) :: float()
  def path_length([]), do: 0.0

  def path_length([first | rest]) do
    rest
    |> Enum.reduce({first, 0.0}, fn point, {prev, acc} ->
      {point, acc + Geometry.distance(prev, point)}
    end)
    |> elem(1)
  end

  @doc """
  Doppler shift for a path described by its polyline points.

  The transmitter velocity is projected onto the first leg and the receiver
  velocity onto the last leg. Since the path phase is `-2*pi*L/lambda`,
  frequency offset is `-(dL/dt)/lambda`; receding terminals lower it.
  Propagation version 1 selects the former range-rate sign for replay.
  """
  @spec doppler_hz([vec3()], vec3(), vec3(), opts()) :: float()
  def doppler_hz(points, tx_vel, rx_vel, opts) when is_list(points) do
    case points do
      [first, second | _] ->
        last_leg = last_leg_direction(points)

        with {:ok, first_dir} <- Geometry.normalize(Geometry.sub(second, first)),
             {:ok, last_dir} <- last_leg do
          rate = Geometry.dot(rx_vel, last_dir) - Geometry.dot(tx_vel, first_dir)
          sign = opts |> Version.from_opts() |> Version.doppler_sign()
          sign * rate / wavelength(opts)
        else
          _ -> 0.0
        end

      _ ->
        0.0
    end
  end

  @doc """
  Linear gain for a path with a total geometric length and a total loss in dB.

  The free-space factor follows the `:link_budget` mode (see
  `free_space_gain/2`). The transmit-power factor and the global gain option
  are applied last so callers can attenuate or boost a whole scene without
  touching individual path models.
  """
  @spec path_gain(float(), float(), opts()) :: float()
  def path_gain(length, loss_db, opts) do
    free_space_gain(length, opts) * db_to_linear(-loss_db) * tx_gain(opts) * global_gain(opts)
  end

  @doc "Global gain multiplier applied to every path (default `1.0`)."
  @spec global_gain(opts()) :: float()
  def global_gain(opts), do: Keyword.get(opts, :global_gain, 1.0)

  @doc """
  Transmit power in dBm (default `10`, range `0..30`).

  The transmit-power term of the link budget. The model's free-space
  normalization (unit gain at one metre) is calibrated to this default, so
  `tx_gain/1` applies the relative offset `tx_power - 10` dB and the default
  leaves every path gain unchanged.
  """
  @spec tx_power_dbm(opts()) :: integer()
  def tx_power_dbm(opts), do: Keyword.get(opts, :tx_power, @default_tx_power_dbm)

  @doc """
  Linear amplitude factor for `:tx_power` relative to the default transmit
  power: `10 ** ((tx_power - 10) / 20)`. Exactly `1.0` at the default, so
  existing renders are unchanged; received power scales with its square.
  """
  @spec tx_gain(opts()) :: float()
  def tx_gain(opts), do: db_to_linear(tx_power_dbm(opts) - @default_tx_power_dbm)

  @doc "Returns true when `number` is a finite float (not NaN or infinity)."
  @spec finite?(number()) :: boolean()
  def finite?(number) when is_number(number) do
    number == number and abs(number) < 1.0e308
  end

  def finite?(_number), do: false

  @doc "Returns true when `number` is a finite, strictly positive float."
  @spec finite_positive?(number()) :: boolean()
  def finite_positive?(number), do: finite?(number) and number > 0.0

  @doc """
  Validates the shared propagation options, raising `ArgumentError` on the
  first invalid value. Every public path model calls this so invalid options
  fail loudly and uniformly instead of raising arithmetic errors deep in the
  math or silently returning no paths.

  Checked: `:speed_of_light` (1.0..1.0e12 m/s) and `:carrier_freq_hz`
  (1.0..1.0e15 Hz), with a finite positive wavelength; `:global_gain` (finite,
  magnitude <= 1.0e100); `:tx_power` (integer, 0..30 dBm when present);
  `:link_budget` (`:normalized`, `:physical`, or `:absolute` when present);
  `:diffraction_model` (`:knife_edge` or `:utd` when present);
  `:polarization` (`:soft`, `:hard`, or `:average` when present);
  `:relative_permittivity` (finite, 1.0..1.0e6 when present) and
  `:conductivity_s_per_m` (finite, 0..1.0e6 when present);
  `:tx_gain_dbi` and `:rx_gain_dbi` (finite numbers, magnitude <= 150 dBi when
  present; negative dBi is allowed); `:noise_figure_db` (finite, 0..100 dB),
  `:bandwidth_hz` (finite, 1.0..1.0e12 Hz; defaults to `:sample_rate`), and
  `:cable_loss_db` (finite, 0..1000 dB); `:max_paths`, `:max_bounces`, and
  `:max_candidates` (positive integers when present); and
  `:extra_transmission_loss_db` (finite, 0..1.0e6 dB when present). The
  magnitude bounds keep downstream float arithmetic from overflowing into
  arithmetic errors on this OTP, which raises on overflow instead of
  producing infinity.
  """
  @spec validate_opts!(opts()) :: opts()
  def validate_opts!(opts) do
    c = speed_of_light(opts)
    f = carrier_freq_hz(opts)

    unless finite_positive?(c) and c >= 1.0 and c <= 1.0e12 do
      raise ArgumentError, ":speed_of_light must be in 1.0..1.0e12 m/s, got: #{inspect(c)}"
    end

    unless finite_positive?(f) and f >= 1.0 and f <= 1.0e15 do
      raise ArgumentError, ":carrier_freq_hz must be in 1.0..1.0e15 Hz, got: #{inspect(f)}"
    end

    # The division itself can overflow to an arithmetic error on extreme but
    # finite inputs; treat that as an invalid wavelength, not a crash.
    wavelength =
      try do
        c / f
      rescue
        ArithmeticError -> :overflow
      end

    unless finite_positive?(wavelength) do
      raise ArgumentError,
            ":speed_of_light / :carrier_freq_hz must yield a finite positive wavelength, got: #{inspect(wavelength)}"
    end

    gain = global_gain(opts)

    unless finite?(gain) and abs(gain) <= 1.0e100 do
      raise ArgumentError,
            ":global_gain must be finite with magnitude <= 1.0e100, got: #{inspect(gain)}"
    end

    case Keyword.fetch(opts, :tx_power) do
      {:ok, value} ->
        unless is_integer(value) and value >= @min_tx_power_dbm and value <= @max_tx_power_dbm do
          raise ArgumentError,
                ":tx_power must be an integer in #{@min_tx_power_dbm}..#{@max_tx_power_dbm} dBm, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    case Keyword.fetch(opts, :link_budget) do
      {:ok, mode} when mode in @link_budget_modes ->
        :ok

      {:ok, mode} ->
        raise ArgumentError,
              ":link_budget must be one of :normalized, :physical, :absolute, got: #{inspect(mode)}"

      :error ->
        :ok
    end

    case Keyword.fetch(opts, :diffraction_model) do
      {:ok, model} when model in @diffraction_models ->
        :ok

      {:ok, model} ->
        raise ArgumentError,
              ":diffraction_model must be one of :knife_edge, :utd, got: #{inspect(model)}"

      :error ->
        :ok
    end

    case Keyword.fetch(opts, :polarization) do
      {:ok, polarization} when polarization in @polarizations ->
        :ok

      {:ok, polarization} ->
        raise ArgumentError,
              ":polarization must be one of :soft, :hard, :average, got: #{inspect(polarization)}"

      :error ->
        :ok
    end

    case Keyword.fetch(opts, :relative_permittivity) do
      {:ok, value} ->
        unless finite?(value) and value >= 1.0 and value <= @max_relative_permittivity do
          raise ArgumentError,
                ":relative_permittivity must be finite and in 1.0..#{@max_relative_permittivity}, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    case Keyword.fetch(opts, :conductivity_s_per_m) do
      {:ok, value} ->
        unless finite?(value) and value >= 0.0 and value <= @max_conductivity_s_per_m do
          raise ArgumentError,
                ":conductivity_s_per_m must be finite and in 0..#{@max_conductivity_s_per_m} S/m, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    for key <- [:tx_gain_dbi, :rx_gain_dbi] do
      case Keyword.fetch(opts, key) do
        {:ok, value} ->
          unless finite?(value) and abs(value) <= @max_antenna_gain_dbi do
            raise ArgumentError,
                  "#{key} must be a finite number with magnitude <= #{@max_antenna_gain_dbi} dBi, got: #{inspect(value)}"
          end

        :error ->
          :ok
      end
    end

    for key <- [:max_paths, :max_bounces, :max_candidates] do
      case Keyword.fetch(opts, key) do
        {:ok, value} when is_integer(value) and value > 0 ->
          :ok

        {:ok, value} ->
          raise ArgumentError, "#{key} must be a positive integer, got: #{inspect(value)}"

        :error ->
          :ok
      end
    end

    case Keyword.fetch(opts, :extra_transmission_loss_db) do
      {:ok, value} ->
        unless finite?(value) and value >= 0.0 and value <= 1.0e6 do
          raise ArgumentError,
                ":extra_transmission_loss_db must be finite and in 0..1.0e6 dB, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    case Keyword.fetch(opts, :noise_figure_db) do
      {:ok, value} ->
        unless finite?(value) and value >= 0.0 and value <= @max_noise_figure_db do
          raise ArgumentError,
                ":noise_figure_db must be finite and in 0..#{@max_noise_figure_db} dB, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    # The effective bandwidth includes the :sample_rate fallback, so an
    # invalid sample rate cannot slip through as a bandwidth default.
    bandwidth = bandwidth_hz(opts)

    unless finite_positive?(bandwidth) and bandwidth >= 1.0 and bandwidth <= @max_bandwidth_hz do
      raise ArgumentError,
            ":bandwidth_hz must be finite and in 1.0..1.0e12 Hz, got: #{inspect(bandwidth)}"
    end

    case Keyword.fetch(opts, :cable_loss_db) do
      {:ok, value} ->
        unless finite?(value) and value >= 0.0 and value <= @max_cable_loss_db do
          raise ArgumentError,
                ":cable_loss_db must be finite and in 0..#{@max_cable_loss_db} dB, got: #{inspect(value)}"
        end

      :error ->
        :ok
    end

    opts
  end

  defp last_leg_direction([first, second]), do: Geometry.normalize(Geometry.sub(second, first))

  defp last_leg_direction(points) do
    [penultimate, last] = Enum.take(points, -2)
    Geometry.normalize(Geometry.sub(last, penultimate))
  end
end
