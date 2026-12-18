# Replay a saved teaching lab

From **Studio start**, open **Browse saved labs**. In the Measurement Bench,
**Saved labs** opens the same catalogue. The lab opens paused at its saved
tick. Choose another named observation to change a controlled input. Open
**Method, prediction and control** before looking at the measurement.

In **Read saved measurements and paths**, check the receiver, units, tick and
engine before comparing readings. **Guide** hides the lesson without resetting
the bench. The radio and geometry controls still work in the live preview.
If a lab uses a versioned source policy or trained receiver, its exact readings
are in the guide, not the editable raw preview. Use the saved observation links
to change between the supplied policies. The current Studio does not edit
per-source seeds or phase offsets, or feed the trained receiver into live plots.

For the first-wall exercise, use the original [participant worksheet](labs/one-wall/participant.md)
and [facilitator key](labs/one-wall/facilitator.md). The catalogue also opens
the two exact saved v1 cases, with their worked readings already available.
The wall checkpoint is unchanged.

## Run it without the browser

In **Offline files, commands and provenance**, download the project and, if
listed, the experiment policy into the same directory. Run the displayed
command using the bundled `chronos-run`. The files and report can leave the
Studio; no server, sign-in or network is needed for the replay.

From a checkout, the [versioned catalogue](../examples/teaching-labs.json)
lists these same inputs, the SHA-256 of each file, case IDs, checkpoint ticks,
receivers, result schema and propagation model. Examples:

```sh
runner=_build/prod/rel/chronos/bin/chronos-run
core=examples/projects/teaching/fundamentals.chronos.json
cochannel=examples/projects/cochannel/cochannel.chronos.json

"$runner" "$core" --variant receding --receiver rx --tick 7 --format markdown
"$runner" "$core" --variant timing-high-rate --receiver rx --tick 7 \
  --experiment examples/projects/teaching/timing.experiment.json --format samples-csv
"$runner" "$cochannel" --variant quiet --receiver desk --tick 7 \
  --experiment examples/projects/cochannel/independent.experiment.json
"$runner" "$core" --variant noise --range 7:14 --output noise.json
"$runner" "$core" --variant open-4m --range 7:14 --output quiet.json
```

To try your own source settings, edit a copy of the policy JSON, then pass
its new path to `--experiment`. Check the exported policy digest. Dropping
`--experiment` is not equivalent: it selects the legacy demo waveform.
Offline syntax and units are covered in [Headless replay](HEADLESS.md).
The production bundled runner requires native DSP. Developers can explicitly
force the reference engine in the isolated verification below; this is not a
switch in the learner's production runner.

## Evidence and interpretation

| Lab | Independent check and tolerance |
| --- | --- |
| Free space | At 2 and 4 m, normalized path power is `1/d²`; the 4 m path is 6.0206 dB down. Check delay against `d/c` to 2 fs. At 1 ksample/s, a single delayed path has clean estimated power `(127/128) × ((1−δ)² + δ²) / d²`, where `δ = d × 1000/c < 1`. Check to 2 × 10⁻¹² relative-linear units. |
| v1 wall | The saved open case has one LOS path; adding the concrete wall gives diffraction and transmission at the same node positions, time and seed. The incoherent path-power sum is a different quantity from observed noisy power. Check the original saved path sum to 10⁻⁸ dB and each I/Q component to 10⁻⁸ renderer-amplitude units. |
| Materials | The illustrative 2.4 GHz transmission catalogue gives 18 dB for concrete and 3 dB for glass. At equal 4 m geometry, check each transmitted amplitude against `10^(−loss/20)/4` to 2 × 10⁻⁸. Free space has no transmission path. The 15 dB difference is not a prediction for the sum of all paths. |
| Interference | At center, independent source powers match the free-space equation and give 0 dB SINR. At the desk, the 1 m and 5 m lengths give +13.9795 dB with finite-window interpolation. Allow 3 × 10⁻⁷ dB for packing the 0.2 gain to binary32 before computing the ratio. Equal in-phase paths give four times one source's power; equal opposite-phase paths produce a null. |
| Doppler | Calculate `−(f/c) × dL/dt` at the selected v2 frame. Away and toward are −8.00554 Hz and +8.00554 Hz. The perpendicular and stationary controls are both 0 Hz at that instant. The absolute Doppler tolerance is 5 × 10⁻⁷ Hz; delay and gain do not change. |
| Timing | Flight time is 512 m divided by `c`, about 1.708 µs. It is below one sample at 1 ksample/s and about 171 samples at 100 Msamples/s. The second delay exceeds the 16-sample acquisition window. The low rate acquires and checks 256 bits in this capture. The late window has no training energy and must not produce a BER. |
| Noise | Subtract the quiet I/Q from the noisy I/Q before averaging squared magnitude. Across 8 × 128 samples the expected variance is 0.125. The fixture gate allows four standard errors, `4 × 0.125/√1024`, from the exponential law for the squared magnitude of complex Gaussian noise. This is an exercise on one deterministic run, not a confidence bound for hardware. |
| Coverage | At the wall midpoint, the line from the transmitter crosses at half the receiver height. It intersects the wall at z = 0 m and clears it at receiver z = 1.5 m. At the floor, the direct-only estimate is `10^(−18/10)/16 ≈ 0.000990558` relative-linear. The full receiver includes diffraction, so its expected low-point power is not this value. At the upper point the only path is LOS. The floor stays at z = 0 m in both cases. |
| Mixed training | The 16-sample guard is zero for the desired packet but not for the independent interferer. Verify nonzero early raw I/Q. The supplied capture evaluates 128 serving-payload bits. The basic independent block does not attempt training. |

For the **Above the same wall** lab, open **Properties → Scene → Spatial
probe**. Enter `x = 2`, `y = 0`, `z = 0` m, then **Calculate full receiver
at point**. Repeat at `z = 1.5` m. The panel shows the full receiver beside
the direct estimate at that height. The separate floor map never rises with
the selected point. Neither reading is a field measurement.

Raw I/Q uses renderer amplitude, including in dBm experiments. In receiver-only
result schema 2, `observations[].samples` is the 128-sample *nominal payload
window*, before correction. The full 336-sample acquisition is in
`frame.dsp.raw_receiver_capture.samples` and the samples CSV. In cochannel
result schema 1, `observations[].samples` holds the entire raw capture.
The checks compare every exported CSV sample with the proper JSON array.
A successful acquisition with zero errors in one capture is not a zero BER
probability. A failed acquisition gives no BER estimate.

The version-checked native and explicitly selected reference runs use the
same saved projects and policies. Their raw components also agree within
`4 × 10⁻⁷` renderer-amplitude units for these bounded signals, allowing
binary32 interpolation, I/Q rotation, gain and output rounding. It is a
fixture tolerance, not a guarantee of binary identity between engines.

## Verify or revise a release

Run both local gates on a native build:

```sh
MIX_ENV=test mix test test/chronos/teaching_labs_test.exs test/chronos_web/teaching_labs_test.exs
node scripts/e2e_teaching_labs.mjs http://127.0.0.1:14411
```

Keep the existing wall replay and its SHA unchanged. The source-policy examples
reuse the cochannel project. The single-transmitter v2 project can be recreated
with `CHRONOS_HEADLESS=1 MIX_ENV=test mix run --no-start scripts/make_teaching_project.exs`.
The generator records which actual engine made the checkpoint.

A model update needs its own case revision if it changes an expected trend,
unit, sign or tolerance. Record the model and reason, retain the old fixture,
and add the new project and checksums. Update the teaching notes and rerun the
independent checks on each engine before adding the new version to the menu.
Do not relax a test because the two renderers agree: check the physical or
numerical assumption first. In particular, v1 and v2 intentionally use
different Doppler sign conventions. Treat an engine version bump as a prompt
to rerun the evidence, not a reason to change the expected physics.

No measured building attenuation, RF-front-end or coding behavior, real-world
coverage guarantee, operator usability study or cross-machine installer
qualification follows from these checks.
