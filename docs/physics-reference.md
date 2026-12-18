# Independent propagation references (#110)

These cases check mathematical models and stated simulator conventions, not
field accuracy. No expected value below comes from running Chronos. Geometry
is generated in Elixir for both engines. The Rust NIF and the pure Elixir DSP
each render the resulting path records; agreement between those two renders
is not the oracle. Compare each output against the values below.

## Scope and precision

The deterministic scenes use ideal point terminals in air with fixed planar
walls. The carrier is 2.4 GHz. The vacuum speed of light is exactly
299,792,458 m/s by the [SI definition](https://www.bipm.org/en/measurement-units/si-defining-constants).
The wavelength is 0.12491352416666667 m. This suite samples selected cases
and does not set a general approximation bound.

All bounds below are absolute unless otherwise stated. Geometry delay uses
a 1e-18 s bound on paths of a few metres, ample for double-precision distance
and division. Reflected point coordinates use 1e-10 m and the carrier unit
phasor uses 1e-10 per component, avoiding phase wrap ambiguity. Closed-form
linear gains use 1e-12 before packing. For a single rendered path at steady
unit input, use 5e-7 relative error in complex magnitude: this allows a few
binary32 rounding steps for path packing, rotation and gain multiplication.
Use 1e-6 relative error for its squared magnitude. Tests with zero as the
target use absolute error instead. Bounds for diffraction and tabulated
taps are given with those cases.

## Free space, prescribed wall transmission and reflections

- **Friis:** For matched, co-polarized isotropic point antennas in the far
  field with no losses beyond free-space spreading, [ITU-R P.525-5 §2.2](https://www.itu.int/dms_pubrec/itu-r/rec/p/R-REC-P.525-5-202411-I%21%21PDF-E.pdf#page=5)
  gives a power ratio of `(λ/(4πd))²`. A stationary 2 m link gives a 6.671281903963 ns
  delay, gain magnitude 0.004970151207538482 and linear power
  0.00002470240302579623. Doubling to 4 m gives 13.342563807926 ns,
  gain 0.002485075603769241 and one quarter the power. At 10 dBm
  transmit power and no antenna gain or cable loss those paths are
  −36.0726079694 dBm and −42.0932078827 dBm. This checks the raw noiseless
  sample power in physical mode, not the block's expected-noise or SNR label.
- **Transmission:** A constant normal-incidence insertion loss of `L` dB
  multiplies the field by `10^(-L/20)` and power by `10^(-L/10)`. In a
  4 m link, a single concrete panel contributes an assumed 18 dB, so the
  power ratio to open field is 0.01584893192461113. Adding a drywall panel
  contributes an assumed 4 dB at 2.4 GHz. With an explicit 3 dB fixed
  extra penalty, total loss is 25 dB (power ratio 0.0031622776601683794).
  Crossing the panels neither changes the path length nor adds field phase
  in this model. The panel constants and extra loss are scenario inputs, not
  measurements of concrete or drywall. Thickness, dispersion, refraction,
  polarization and angle dependence are outside this case.
- **One specular reflection:** TX at (1,0,0) and RX at (2,3,0) on the same
  side of the plane x=0. Mirror TX to (−1,0,0); the line to RX crosses at
  (0,1,0), giving total length 3√2 m and delay 14.151926020498 ns.
  Prescribe a 6 dB reflecting boundary with field sign −1. In normalized
  mode its gain is 0.11813096384732354 and wrapped phase −2.919308946170652
  rad. This is an image-source check with a prescribed coefficient, not a
  general Fresnel material model.
- **Two specular reflections:** TX at (1,1,0), RX at (2,1,0), planes x=0 and
  y=0, 6 and 3 dB losses. Unfold across both planes and draw the line from
  (−1,−1,0) to RX. Folding at the two axes gives (0,1/3,0) then (1/2,0,0),
  length √13 m, delay 12.026824488907 ns, normalized gain
  0.09840752831560146 and phase 0.8521332984622845 rad. The two field sign
  changes cancel. The stronger unobstructed LOS is retained when the same
  scene allows only one path. The cap is an algorithmic limit, not a
  statement that the other rays carry no energy.

## Knife edge, finite screens and two blockers

[ITU-R P.526-16 §4.1](https://www.itu.int/dms_pubrec/itu-r/rec/p/R-REC-P.526-16-202511-I%21%21PDF-E.pdf#page=22)
specifies the isolated ideal-edge loss. Let `C+jS = integral(exp(jπt²/2), t=0..ν)`.
The attenuated field magnitude is `|(C+jS)−(1+j)/2|/√2`. At ν=0 there is
exactly half the free-space field, a quarter of the power or 6.02059991328 dB
loss. Independent composite Simpson integration gives −1.36612532017 dB
at ν=−1.2, 19.09096237866 dB at ν=2, and 20.96423260776 dB at ν=2.5.
The last point crosses Chronos's numerical series boundary. The
evaluation uses 8,192 intervals; doubling from 4,096 changes these values
by less than 2e-11 dB. Allow 2e-6 dB for the approximation and cancellation
in converting a Fresnel remainder to decibels. For the numerical tail,
at ν=20,000 the leading magnitude is `1/(√2 π ν)`. The next term in the
complex asymptotic expansion is smaller by `1/(πν²)`, so allow 1e-6 dB
against the leading-term loss at that point.

Chronos extends the power addition rule of P.526-16 §5.1, Eq. 72 to the
eligible edges of a finite polygon. This is not the full coherent thin-screen
calculation of §5.2. The fixtures below use `ν=h sqrt((2/λ)(1/d1+1/d2))`
with the perpendicular height to each direct segment and distances from
the actual edge point, as specified by the Chronos approximation.

- A rectangular screen at x=0 has y in [0,1] and z in [−1,1]. TX and RX
  are at x=−2 and +2 with y=z=0. The direct ray contacts the y=0 edge;
  its distances are both 2 m and ν=0. The other three edges have heights
  1 m and distances √5 m. The average power addition gives 5.84047331477
  dB loss and a normalized representative-path gain of 0.1276192955257.
  This is a specific grazing convention: a direct boundary contact is
  occluded, while a ray leg can end on a boundary. Material is not added
  to the scalar diffraction loss.
- For two successive screens, put TX and RX at x=−3 and +3 with y=z=0.
  Screen A at x=−1 has y in [−1.5,0.5]; B at x=1 has y in [−1.5,0.75].
  Both span z=[−1.5,1.5]. B's upper y edge has the greater ν and splits
  the path first. The left subsegment is y=0.1875(x+3): it hits A at
  y=0.375 and passes through A's z=0 plane. A's upper edge is a
  perpendicular distance `0.125/√(1+0.1875²)` away. Power-sum the four
  edges for each screen and add the two losses in dB, rather than adding
  parallel powers across the screens. Independent quadrature gives
  9.91918113235 + 18.40514092197 = 28.32432205432 dB. The polyline length
  is `√(4+0.5²)+√(4+0.25²)+√(4+0.75²)` = 6.213118186213 m and the
  normalized gain is 0.00617268738060. This checks the Deygout-style
  composition, not [the original multiple-knife-edge method](https://doi.org/10.1109/TAP.1966.1138719)
  or a multi-obstacle measurement. The quadrature convergence here is
  within 3e-9 dB. Allow 5e-6 dB for both screen computations combined.

## UTD component reference

[ITU-R P.526-16 §6](https://www.itu.int/dms_pubrec/itu-r/rec/p/R-REC-P.526-16-202511-I%21%21PDF-E.pdf#page=41)
gives a complex coefficient for a conducting wedge. Use the 2D edge-plane
case with exterior angle 2π, distances 1.2 m and 1.5 m, angles 0.7 rad and
4.2 rad, and complex relative permittivity 5.3−0.075j. Avoid a singular
cotangent in this test. In Eq. 91, compute each transition integral
from Eqs. 92–93 by Simpson quadrature of the real-axis Fresnel integral,
then use Eqs. 100–101 for the face coefficients. Multiply by
`sqrt(1/1.2 + 1/1.5)` to express the result relative to free space along
the edge polyline rather than the unobstructed direct distance. This gives
soft field 0.1310489943348−0.0861926909432j and hard field
0.1554759864214−0.1103759070717j. Their arithmetic complex mean is
0.1432624903781−0.0982842990075j. Allow 1e-7 per component: quadrature
changes by less than 2e-11 when the grid doubles and the renderer's
double-precision coefficient uses an approximate integral.
This checks the straight-edge coefficient only. General 3D wedges, the
oblique approximation and the total-field transition across boundaries
require separate evidence. Material settings are illustrative.

## Statistical reference profiles and finite receive block

[ITU-R M.1225 Annex 2 §1.2.2 Tables 3–5](https://www.itu.int/dms_pubrec/itu-r/rec/m/R-REC-M.1225-0-199702-I%21%21PDF-E.pdf#page=28)
give excess delays and relative average powers. With weights
`p_i=10^(P_i/10)`, the RMS of delay about the power-weighted mean is
37.026394142 ns (Indoor A), 99.246826207 ns (Indoor B), 45.994429342 ns
(Pedestrian A), and 370.390123286 ns (Vehicular A). Allow 1e-6 ns for
rounding, not profile variability. Tables use powers relative to the largest
tap, not to the sum of powers.

At 100 MHz, a 3.747405725 m link has 12.5 ns of base delay, exactly one
and a quarter sample periods. All table delays are integer multiples of
10 ns. With a single unit impulse at input index 0, the block rule discards
a negative input index (even between −1 and 0), so a tap with excess delay
`D` ns contributes only at output index `2+D/10`. Its magnitude there is
`0.25 * 10^(P_i/20) / 3.747405725`. Check the 256-sample block including
all zeros with 2e-8 absolute error per magnitude. This follows the
simulator's finite block and linear fractional-delay conventions. It does
not demonstrate pulse shaping, continuous history or M.1225 fading
compliance. Phase and seeded Doppler rotate individual taps but do not
change these magnitudes. The statistical model does not infer taps or
velocities from walls or the node's velocity; fixed tap magnitude and
one Doppler draw per tap do not implement Rayleigh fading.

For destructive interference independently pin two zero-Doppler rays with
the same normalized field strength and opposite carrier phase. Use a carrier
delay difference of half a cycle, 0.2083333333 ns. For a constant 1+0j
signal at 48 kHz and phase derived from this delay, the DC field is zero
after sample 0, while the raw path-power sum is 2. At sample 0 the delayed
ray is outside the block, so observed mean power over eight samples is
1/8 instead of zero. The all-in-phase control is 2+0j after sample 0 and
has mean block power 29/8. Test unit-scale complex components and block
power within 1e-6. This is operating at a fixed carrier phase, not a
general model of broadband frequency selectivity.

## Motion and Doppler: expected relationship

For first-order Doppler in the complex convention `exp(+j2π f_c t)`, a
stationary terminal's travel phase for path length `L` is `−2π L/λ`.
Over fixed reflecting planes its derivative gives
`f_D=−(dL/dt)/λ`. A receiver 4 m from a stationary source moving radially
outward at 3 m/s should read −24.0166148543 Hz, inward should read
+24.0166148543 Hz, and pure tangential motion should give 0 Hz at that
instant. At a 1 kHz sample rate each interval changes relative phase by
∓0.150900841581 rad. Moving the real coordinates by 0.003 m across one
interval gives the same static phase difference. A moving transmitter has
the opposite projection on the first ray leg. Across separate snapshot
blocks this does not promise continuous oscillators, time-varying
fractional delay, or waveform history.

A receding receiver previously advanced by about +0.15090084 rad per
sample in both engines even though the new geometry snapshot moved by
−0.15090084 rad. Propagation revision 2 corrects the projected Doppler
sign in geometric paths. Receiver approach, transmitter approach,
tangential motion, and motion along the last leg of one- and two-bounce
reflections are also checked. The bounds are 1e-8 Hz on the double-precision
path value and 1e-6 rad for the increment across two rendered binary32
samples or snapshots. The statistical profile's seeded draws, which
have no direction tied to the geometry, do not change.

Old saved projects and unversioned API requests keep revision 1. The
portable wall example has a moving receiver: its baseline revision-1
ray is −0.0017708388 Hz. Applying revision 2 to the same geometry flips
that sign and changes the receive samples, so the stored case is neither
rewritten nor relabeled. The two revisions should not be pooled as
equal waveform observations.

## Run the references

From a built source checkout, run both renderers offline:

```sh
CHRONOS_REQUIRE_NATIVE_TEST=1 MIX_ENV=test mix run --no-start --no-compile -e   'ExUnit.start(); Code.require_file("test/chronos/physics_reference_test.exs")'
```

Without the flag a missing NIF permits the reference-only run. Using the
flag requires the native function to load explicitly. For a packaged
offline observation separate from these analytical checks, use the
[portable wall exercise](PORTABLE_PROJECT.md).
