defmodule Chronos.Channel.UTDTest do
  use ExUnit.Case, async: true

  alias Chronos.Channel.Diffraction
  alias Chronos.Channel.Physics

  @pi :math.pi()
  @wavelength 299_792_458.0 / 2.4e9
  @frequency 2.4e9
  @screen_distance 100.0
  # Concrete-like illustrative defaults (Chronos.Channel.Physics).
  @concrete_eta {5.3, -0.075}
  @absorbing_eta {1.0, 0.0}

  test "n = 2, R = 0 UTD screen matches the exact knife-edge loss within 0.034 dB" do
    results =
      for step <- -200..200 do
        screen(step * 0.05, @absorbing_eta, :soft)
      end

    vmin = results |> Enum.map(fn {_loss, v} -> v end) |> Enum.min()
    vmax = results |> Enum.map(fn {_loss, v} -> v end) |> Enum.max()

    assert vmin <= -4.0
    assert vmax >= 4.9

    deviations =
      Enum.map(results, fn {loss_db, v} ->
        abs(loss_db - Diffraction.knife_edge_loss_db(v))
      end)

    max_deviation = Enum.max(deviations)

    # 0.034 dB is the research-verified tolerance (docs/research/physics-depth.md,
    # A.5 case 4); the measured maximum is 0.033115 dB at v = 4.932 and is
    # dominated by the straight-line vs polyline free-space reference, not by
    # the UTD formulation itself.
    assert max_deviation <= 0.034

    # The equivalence is essentially exact near v = 0 (the shadow boundary).
    near_zero =
      Enum.zip(results, deviations)
      |> Enum.filter(fn {{_loss, v}, _error} -> abs(v) <= 0.1 end)
      |> Enum.map(fn {_result, error} -> error end)

    assert near_zero != []
    assert Enum.max(near_zero) <= 0.002
  end

  test "the UTD field is finite and continuous across the shadow boundary" do
    losses =
      for step <- -100..100 do
        {loss_db, _v} = screen(step * 0.01, @absorbing_eta, :soft)
        loss_db
      end

    assert Enum.all?(losses, &is_float/1)

    max_jump =
      losses
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] -> abs(b - a) end)
      |> Enum.max()

    assert max_jump <= 0.5

    # Exactly on the boundary (delta = 0) the cotangent singularity must take
    # the finite P.526 Eq. 102 limit, not divide by zero.
    {on_boundary, _v} = screen(0.0, @absorbing_eta, :soft)
    assert is_float(on_boundary)
    # NaN is the only float not equal to itself.
    assert on_boundary == on_boundary
    assert_in_delta on_boundary, Diffraction.knife_edge_loss_db(0.0), 0.001
  end

  test "a reflection-boundary geometry is finite through the cotangent limit" do
    k = 2.0 * @pi / @wavelength
    l = 50.0
    eta = @concrete_eta
    r0 = Diffraction.utd_reflection_coefficient(@pi / 2.0, eta, :soft)
    rn = Diffraction.utd_reflection_coefficient(@pi / 2.0, eta, :soft)

    # phi1 + phi2 = pi makes the R0 cotangent argument a multiple of pi.
    {re, im} = Diffraction.utd_coefficient(@pi / 2.0, @pi / 2.0, 2.0, k, l, r0, rn, :soft)

    assert is_float(re)
    assert is_float(im)
    assert re == re
    assert im == im
    assert Diffraction.utd_magnitude({re, im}) < 10.0
  end

  test "material reflection orders the diffracted loss: absorbing < concrete < PEC" do
    # Soft-polarization face reflection at normal incidence:
    # R = (1 - sqrt(eta)) / (1 + sqrt(eta)).
    assert_in_delta elem(
                      Diffraction.utd_reflection_coefficient(@pi / 2.0, @concrete_eta, :soft),
                      0
                    ),
                    -0.3944,
                    1.0e-3

    assert_in_delta elem(
                      Diffraction.utd_reflection_coefficient(@pi / 2.0, @concrete_eta, :hard),
                      0
                    ),
                    0.3944,
                    1.0e-3

    # Absorbing faces have R = 0, PEC has R_soft = -1 (eta -> infinity).
    {abs_re, abs_im} =
      Diffraction.utd_reflection_coefficient(@pi / 2.0, @absorbing_eta, :soft)

    assert_in_delta abs_re, 0.0, 1.0e-12
    assert_in_delta abs_im, 0.0, 1.0e-12

    {pec_re, _pec_im} =
      Diffraction.utd_reflection_coefficient(@pi / 2.0, {1.0e12, 0.0}, :soft)

    assert pec_re < -0.999

    {absorbing_loss, _v} = screen(10.0, @absorbing_eta, :soft)
    {concrete_loss, _v} = screen(10.0, @concrete_eta, :soft)
    {pec_loss, _v} = screen(10.0, {1.0e12, 0.0}, :soft)

    # |R| grows from 0 (absorbing) through |R| < 1 (concrete) to 1 (PEC), and
    # in the shadow region the reflected contribution adds loss in that order.
    assert absorbing_loss < concrete_loss
    assert concrete_loss < pec_loss
  end

  test "soft and hard differ; average is their arithmetic mean" do
    k = 2.0 * @pi / @wavelength
    s1 = 7.0
    s2 = 11.0
    phi1 = @pi / 2.0
    phi2 = 3.0 * @pi / 2.0 + 0.2

    soft = Diffraction.utd_relative_field(s1, s2, phi1, phi2, k, @concrete_eta, :soft)
    hard = Diffraction.utd_relative_field(s1, s2, phi1, phi2, k, @concrete_eta, :hard)
    average = Diffraction.utd_relative_field(s1, s2, phi1, phi2, k, @concrete_eta, :average)

    {soft_re, soft_im} = soft
    {hard_re, hard_im} = hard
    {avg_re, avg_im} = average

    assert Diffraction.utd_magnitude({soft_re - hard_re, soft_im - hard_im}) > 1.0e-3
    assert_in_delta avg_re, (soft_re + hard_re) / 2.0, 1.0e-12
    assert_in_delta avg_im, (soft_im + hard_im) / 2.0, 1.0e-12

    # The documented default is soft.
    assert Physics.polarization([]) == :soft
    assert Physics.polarization(polarization: :hard) == :hard
    assert Physics.polarization(polarization: :average) == :average
  end

  test "material eta follows eps_r - j 18e9 sigma / f" do
    {re, im} = Diffraction.utd_material_eta(5.3, 0.01, @frequency)
    assert_in_delta re, 5.3, 1.0e-12
    assert_in_delta im, -0.075, 1.0e-12
    assert Diffraction.utd_material_eta(1.0, 0.0, @frequency) == {1.0, 0.0}
  end

  test "the transition function has the documented limits" do
    assert Diffraction.utd_transition(0.0) == {0.0, 0.0}

    # For large x, F(x) tends to 1 (the diffracted field is normalized by
    # sqrt(x), not damped by it).
    {re, im} = Diffraction.utd_transition(20.0)
    assert is_float(re) and is_float(im)
    assert_in_delta Diffraction.utd_magnitude({re, im}), 1.0, 0.01

    # Beyond the Fresnel scheme's range the leading asymptotic term is 1.
    assert Diffraction.utd_transition(1.0e10) == {1.0, 0.0}

    # Mirrorability: the value is deterministic and repeated calls agree.
    assert Diffraction.utd_transition(0.7) == Diffraction.utd_transition(0.7)
  end

  test "default UTD parameters are the documented illustrative values" do
    assert Physics.diffraction_model([]) == :knife_edge
    assert Physics.diffraction_model(diffraction_model: :utd) == :utd
    assert Physics.relative_permittivity([]) == 5.3
    assert Physics.conductivity_s_per_m([]) == 0.01
  end

  test "invalid UTD options raise" do
    for opts <- [
          [diffraction_model: :bogus],
          [diffraction_model: nil],
          [polarization: :circular],
          [polarization: nil],
          [relative_permittivity: 0.5],
          [relative_permittivity: 1.0e7],
          [relative_permittivity: "5.3"],
          [conductivity_s_per_m: -0.1],
          [conductivity_s_per_m: 1.0e7],
          [conductivity_s_per_m: :copper]
        ] do
      assert_raise ArgumentError, fn -> Physics.validate_opts!(opts) end
    end
  end

  test "utd_reflection_coefficient stays passive across all grazing angles in [0, 2pi)" do
    for step <- 0..35,
        pol <- [:soft, :hard] do
      phi = step * (2.0 * @pi / 36.0)

      mag =
        Diffraction.utd_magnitude(Diffraction.utd_reflection_coefficient(phi, @concrete_eta, pol))

      assert mag <= 1.0 + 1.0e-12
    end
  end

  test "UTD diffraction path gain and phase are invariant under wall vertex reversal" do
    tx = %Chronos.World.Node{id: :tx, type: :tx, pos: {-4.0, 0.0, 0.5}, vel: {0.0, 0.0, 0.0}}
    rx = %Chronos.World.Node{id: :rx, type: :rx, pos: {4.0, 0.0, 0.5}, vel: {0.0, 0.0, 0.0}}
    vertices = [{0.0, -2.0, -2.0}, {0.0, 2.0, -2.0}, {0.0, 2.0, 1.5}, {0.0, -2.0, 1.5}]

    w_fwd = %Chronos.World.Wall{
      id: :w,
      vertices: vertices,
      normal: {1.0, 0.0, 0.0},
      material: :concrete
    }

    w_rev = %Chronos.World.Wall{
      id: :w,
      vertices: Enum.reverse(vertices),
      normal: {-1.0, 0.0, 0.0},
      material: :concrete
    }

    [p_fwd] = Diffraction.paths(tx, rx, [w_fwd], diffraction_model: :utd)
    [p_rev] = Diffraction.paths(tx, rx, [w_rev], diffraction_model: :utd)

    assert_in_delta p_fwd.gain, p_rev.gain, 1.0e-12
    assert_in_delta p_fwd.phase, p_rev.phase, 1.0e-12
  end

  # Canonical P.526 §6 equivalence geometry from the research verification:
  # edge at the origin with the screen along +x, Tx at distance s1 along phi1
  # = pi/2, Rx at distance s2 along phi2 = 3pi/2 + delta. Returns the total
  # field loss (dB relative to free space at the straight distance) and v.
  defp screen(delta_deg, eta, polarization) do
    delta = delta_deg * @pi / 180.0
    s1 = @screen_distance
    s2 = @screen_distance
    k = 2.0 * @pi / @wavelength
    l = s1 * s2 / (s1 + s2)
    phi1 = @pi / 2.0
    phi2 = 3.0 * @pi / 2.0 + delta
    r0 = Diffraction.utd_reflection_coefficient(phi1, eta, polarization)
    rn = Diffraction.utd_reflection_coefficient(2.0 * @pi - phi2, eta, polarization)
    d = Diffraction.utd_coefficient(phi1, phi2, 2.0, k, l, r0, rn, polarization)
    s = :math.sqrt(s1 * s1 + s2 * s2 + 2.0 * s1 * s2 * :math.cos(delta))

    e =
      cexpj(-k * s1)
      |> cmul(cscale(d, :math.sqrt(s1 / (s2 * (s1 + s2))) / s1))
      |> cmul(cexpj(-k * s2))

    e_total = if phi2 < phi1 + @pi, do: cadd(e, cscale(cexpj(-k * s), 1.0 / s)), else: e
    loss_db = -20.0 * :math.log10(cmag(e_total) * s)
    h = s1 * s2 * :math.sin(delta) / s
    v = h * :math.sqrt(2.0 * (s1 + s2) / (@wavelength * s1 * s2))

    {loss_db, v}
  end

  defp cadd({ar, ai}, {br, bi}), do: {ar + br, ai + bi}
  defp cmul({ar, ai}, {br, bi}), do: {ar * br - ai * bi, ar * bi + ai * br}
  defp cscale({re, im}, scale), do: {re * scale, im * scale}
  defp cexpj(angle), do: {:math.cos(angle), :math.sin(angle)}
  defp cmag({re, im}), do: :math.sqrt(re * re + im * im)
end
