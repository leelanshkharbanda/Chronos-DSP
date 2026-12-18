# Cochannel source lab

Use this lab to see why two transmitters carrying the same symbols are not the same as two stations interfering with each other. It is a geometric baseband exercise, not a field prediction.

Keep [the project](../examples/projects/cochannel/cochannel.chronos.json) with the [independent](../examples/projects/cochannel/independent.experiment.json) and [synchronized](../examples/projects/cochannel/synchronized.experiment.json) experiment files. The project holds the selected world, capture position, two saved variants, model and radio settings. The separate versioned experiment holds the source settings and serving choice. Passing the project alone intentionally replays the legacy shared demo. Headless outputs identify both files by SHA-256 and record the effective source policy.

From the repository root, using the bundled `chronos-run` offline:

```sh
lab=examples/projects/cochannel
chronos-run "$lab/cochannel.chronos.json" --experiment "$lab/independent.experiment.json" --receiver center --format markdown
chronos-run "$lab/cochannel.chronos.json" --experiment "$lab/independent.experiment.json" --receiver desk --format metrics-csv
chronos-run "$lab/cochannel.chronos.json" --experiment "$lab/synchronized.experiment.json" --receiver center --format json
```

The stations sit at x = −2 m and +2 m. The center receiver is equidistant. The desk is 1 m from west and 5 m from east. Both use one 2.4 GHz carrier, 1,000 samples/s, one sample per symbol and the preserved tick 7 geometry. The `quiet` case deliberately disables normalized AWGN. Add `--variant noise` to use one receiver noise stream at relative power 0.125. The geometry is unchanged.

- At center, independent stations have equal expected powers. SNR has no finite value with zero noise; SINR is **0 dB** because interference equals desired signal. At the desk, the quieter case gives about **13.98 dB SINR** while SNR still has no finite value.
- At center, the synchronized waves arrive with equal phase and delay. Their desired amplitudes double, so the desired power is **6.0206 dB** above one station. There is no independent interference. In a copy of the synchronized experiment set east's `phase_rad` to `3.141592653589793` for an equal opposite-phase cancellation. The expected desired signal is zero, not an extremely negative finite ratio.
- Changing `serving_source_key` changes the desired station in independent mode, not the underlying sum of received samples. In synchronized mode all sources carry the desired waveform; the explicit serving ID is an attribution anchor, not an extra transmitter gain or an automatic handoff.
- An unavailable ratio appears as null in JSON and blank in CSV. Read its state. A true 0 dB is a finite, equal-power ratio.

## Inputs and limits

Every transmitter and receiver has a stable physical key and one scene node binding. If you rename a scene node, update its binding without renaming the physical key. Source list order has no effect. Removing a node requires removing its binding; removing the serving source also requires a deliberate new serving choice. Each source records transmit power (integer dBm), antenna gain (dBi), phase offset (rad) and modulation. Independent sources also record a waveform seed. A shared group instead records one seed and one modulation across all sources. Both use a common carrier and receiver bandwidth; per-source carrier offsets are rejected rather than treated as cochannel energy. Normalized mode retains the legacy geometry-only spreading convention and does not apply antenna gain. Absolute mode applies gain and cable loss and reports calibrated sample powers in dBm; relative modes report relative linear power. I/Q samples are never reported in dBm.

The DSP uses the strongest 32 paths across all sources, with source-key order breaking equal-strength ties. The display search has a separate 64-path cap. They are not guaranteed prefixes when reflection search itself is pruned. A result can describe the retained paths but cannot describe all omitted contributions. Look at `full_scene_ratio_state` and the search-limit and omitted-count fields.

Expected signal power sums complex amplitudes for copies of the same input symbol before squaring. Across independent source groups, expected powers add. The estimator uses unit-energy, zero-mean, independent symbols, finite-window zero padding and fractional-sample interpolation. This is not the observed power of the generated sample block. AWGN is drawn once per receiver using its physical key, the run seed and the selected tick, independently of source order or count. The exercise has no automatic serving selection, actual RF front end, out-of-band filtering, channel coding, field calibration, or calibrated capacity/coverage claim.

## Why these numbers are checkable

For a static normalized line-of-sight path at distance `d`, let `δ = d × sample_rate / 299792458`. In this fixture `0 < δ < 1`. The first output is zero, and the remaining `127` samples interpolate two independent symbols. The expected relative power is

```
(127 / 128) × ((1 - δ)² + δ²) / d²
```

Two equal synchronized paths multiply this power by four in phase and cancel at a π offset. Two independent paths leave the two separate expected powers unchanged. The 1 m and 5 m powers differ by approximately 25:1 (13.98 dB). Automated checks solve these cases independently, including cable loss and one thermal noise calculation, and compare the actual native and explicitly selected reference sample blocks. The decimal tolerances in those checks are for these fixtures only. They do not establish radio or cross-machine accuracy.

## Optional timing receiver with an independent interferer

Use [the combined experiment](../examples/projects/cochannel/independent-timing.experiment.json) with the same project:

```sh
chronos-run "$lab/cochannel.chronos.json" --experiment "$lab/independent-timing.experiment.json" --receiver desk --format markdown
```

Only west sends the known training packet. East has its own independent stream, including during the desired transmitter's initial guard. One AWGN block is added at the receiver. The capture contains 336 raw samples and the nominal 128-symbol payload starts at sample index 192. The JSON and samples CSV retain the entire raw capture. Metrics CSV and Markdown also include the training result and counts. On the checked Mac, the quiet desk receiver acquired the desired stream with **0 errors in 128 evaluated bits** in this capture. That is not a zero-error probability. With ambiguous training the receiver can fail to acquire and will not claim BER.

The SNR and SINR in a combined report remain independent-symbol reference estimates over the capture length. They are not measured training quality, packet-specific power, or post-equalization SINR. The illustrative receiver uses a locally static channel and a lag window of 0–16 samples. Split source sample-CSV ranges or use JSON if repeating policy metadata would make a CSV too large.

## Optional timing receiver with the common waveform

From the same project and quiet checkpoint, run the two versioned inputs:

```sh
chronos-run "$lab/cochannel.chronos.json" --experiment "$lab/synchronized-timing.experiment.json" --receiver center --format json
chronos-run "$lab/cochannel.chronos.json" --experiment "$lab/synchronized-timing-null.experiment.json" --receiver center --format json
```

Both use source policy version 2 and the existing `timing-aligned-1` receiver.
Source policy version 1 continues to support the raw shared waveform and the
independent modes. It still rejects shared timing; version 2 is an explicit
choice and requires synchronized shared sources and the timing receiver.

All sources transmit one fixed preamble and the same seeded payload. Their
retained path contributions add coherently, with one noise stream at the
selected receiver. The common seed, run seed and tick determine the payload;
receiver identity and the serving choice do not. The serving ID identifies
one transmitter, but all synchronized transmitters carry the desired waveform
and none counts as independent interference.

At the center receiver, the two equal in-phase paths double the amplitude
and add 6.0206 dB of expected power relative to one path with the same packet.
The receiver acquires and evaluates 128 BPSK bits in the quiet fixture.
The π-shifted case cancels at center and keeps 336 raw samples, but evaluates
no bits, returns no corrected samples and reports BER as null. This does not
mean the transmitters cancel at the desk receiver, which has different paths.
In JSON, `samples` holds uncorrected I/Q and `aligned_samples` holds only
corrected payload I/Q. The samples CSV remains raw I/Q only.

The receiver fits the combined baseband channel from the known training
samples, without using the simulated path delays or payload bits. Its equalizer
assumes a locally static channel with usable taps within lags 0–16 and a
dominant tap. It may fail under noise, cancellation or ambiguous echoes,
and does not identify individual synchronized transmitters. A successful
decision scores only this capture. Omitted paths can change both the ratios
and whether the receiver acquires; this is an offline model, not a field test.

The analytic tests compare the +6.0206 dB gain, fitted timing and phase,
corrected symbols and failed locks on Rust DSP and the explicit Elixir
reference engine at 48 kHz and 100 MHz. On an Apple silicon Mac, the private
desktop browser and the bundled native CLI agreed on every raw and corrected
sample for the center cases above. These are fixture checks, not cross-machine
or field validation.

## Author and share

For a terminal run, use `--experiment` and edit a copy of the sidecar. Share
both files: the example project alone still replays the legacy geometry case.
In the private desktop [RF Experiment bench](LOCAL_PROJECTS.md#capture-a-portable-rf-experiment),
choose **Synchronized common waveform** and **Timing-aligned** to record the
version 2 policy. Measure the paused tick, then save or pin the experiment.
Export that saved project to share both the inputs and accepted evidence in
one file; no sidecar is needed.
