# One-wall replay: facilitator copy

Keep this answer key and the verifier away from participants until the
authored task and separate golden control are scored. Give each person only the [task sheet](participant.md), the supplied
project file, and the setup card below. Do not prefill observations or walk them
through the controls. Keep all evidence local.

## First score the participant's own project

Prepare two independent **private native** installations, a private transfer
route and blank project lists for each participant. Do not prefill geometry
or give the golden case IDs as the authored IDs. Record the exact build,
bundle digest, OS, architecture, browser, viewport, network mode and access
settings on both sides. The second device remains a requirement for the
human trial.

Check the participant authored two cases, captured both at one selected
tick, preserved the no-wall case, saved/exported, privately imported on the
second installation, and distinguished path sum from the noisy block with
units. On both installations compare native replay at the selected tick and
all ten later ticks, with case/receiver/settings provenance. Compare the UI
at the selected and final ticks. Ask the person to locate the final sample
row without help. Record all hints, failures and unsupported platform steps.
Check exact state identity and applicable numeric tolerances, not just rounded
screens or a single final value.

Automated engineering smoke on the Mac developer host used two private
loopback launcher instances with distinct stores and browser origins, source
`254f409` and its harness-only descendant `eab7d1d`. The
[authored-wall check](../../../scripts/e2e_authored_wall.mjs) created and
saved two Open field cases, imported on the second instance, matched 22 native
replay frames and all 2,816 raw I/Q pairs, and verified the final UI waveform
for both cases. This is **one host and zero participants**; it does not score
either physical-device or independent human acceptance.

An independent non-egress Debian x86-64 native replay then ingested that
same Mac-authored file (70,240 bytes; SHA-256
`d91543d4c4e4b911bd70eca8e274fa987bc6e7493cca044ae85d44aa2bdb4a12`).
The two installations agreed exactly on both 1,408-pair streams. These
streams use model `chronos-propagation-2`; do not conflate them with the
supplied golden project's model 1. Bytes are little-endian binary32, in
increasing tick 7–17 and sample-index order, real before imaginary, receiver
`rx1`. No project file or launcher state was published.

| Case ID | I/Q sequence SHA-256 on both native runtimes | Tick-7 path sum / observed block (dBm) |
| --- | --- | --- |
| `variant-1` | `5f30be825815b925a39f7fe6ef14732d392465dd947d191bb659b0f9830d67d2` | −44.0930397650 / −43.7484485482 |
| `variant-2` | `d09c6c8ae981f259f7126a117de0b0b861a825417fe4236ed8efe233cc33fc11` | −57.3792084077 / −53.7856146451 |


## Pin the separate golden control

| Item | Pin |
| --- | --- |
| Studio navigation checkpoint | `7a87a373634aa3fee54635ce7997e2b59424bf61`. This source serves `/studio` → **Start at tick 7** → `/studio/labs/one-wall`; `/` still opens the workbench. |
| Native CLI result shape | `e4ee87352e9de294088b2574a14afa715dc51bc2` adds path attribution to result schema 1. Use a native production build from the studio checkpoint or a verified descendant for a joint run; record its full source revision and bundle digest. |
| Project file | [`examples/projects/open-field-wall.chronos.json`](../../../examples/projects/open-field-wall.chronos.json) |
| Project SHA-256 | `67e721ccb4eb140ed3c22f520956a3c8fc8010f0af3de76b5b42b2526c6277e9` |
| Contracts | Project schema 1, result schema 1, settings schema 1, `chronos-propagation-1`, `finite_block_iid_v1`, Chronos 3.2.0, native Rust DSP 0.1.0. The fixture app/engine fields describe its capture. Check the engine in *each* replay observation. |
| Checkpoint | Cases `baseline` and `concrete-wall`, selected receiver `rx1`, source `tx1`, tick 7 at 0.7 s, step 0.1 s. Base seed 1, effective seed 8 at tick 7. |

### Prepare without coaching

1. On a second target machine, stage the exact test build and the unmodified
   project. Verify the project hash with `shasum -a 256 FILE` on macOS or
   `sha256sum FILE` on Linux. Record the release archive's SHA-256 before
   unpacking. The build identifier in the report is not a Git revision.
2. Test the local endpoint with loopback available and external networking
   blocked. Open `/studio`, follow the lab link, confirm **Paused** and
   **Native engine**, and start a fresh session for the participant. This is
   a source/release trial, not a clean installer. Follow the build's actual
   launch instructions; see the [desktop trial](../../DESKTOP-TRIAL.md). If only
   the workbench opens or the engine is a fallback, mark setup blocked.
3. Give one student and one engineer independent sessions. Use a local record
   code, not a name. The task alone must be enough. Record every hint and the
   exact point where it was requested. If blocked, record that before offering
   a recovery hint. Budget 20 minutes per independent run; elapsed time is
   diagnostic, not by itself a pass or fail.

Setup card (one per run):

```text
Local studio origin: ___________________  Normal stop command, if any: ______________
Absolute path to runner: _______________  Absolute path to control project: ___________
Private transfer method: _______________
Use: regular / keyboard-only with Top-down  (select one)
If a stage stops responding, note what happened before trying another view.
```

### Record access separately

Use a clean browser profile and a fresh lab for each pass. Try a small laptop
viewport around 1280 × 720 CSS pixels and a large viewport around 1920 × 1080.
Record the actual viewport and browser zoom. Repeat the small view at 200%
zoom, and test both light and dark color preferences and reduced motion where
the browser supports them. Keep the device, build and controls constant when
comparing views.

- **Keyboard-only:** Use Tab, Shift+Tab, Enter, and Space. No pointer, browser
  search, or developer tools for the participant. Check that focus is visible
  and reaches the lab link, **Top-down**, **Pin baseline for this lab**, the **Scene & Walls**
  tab, **Add wall**, **Report**, and **Undo**. Check focus after each server
  update, especially where a button disappears. Record clipped controls,
  traps, missing names, whether keyboard activation worked, and whether the
  participant could get the readings without relying on color or rendered rays.
- **WebGL unavailable:** On a separate test profile, disable WebGL before
  loading the lab. Record whether the browser falls back with a usable
  Top-down stage. Do not treat this as runtime context-loss evidence.
- **WebGL lost mid-session:** After the wall appears in a separate 3D pass,
  the facilitator can force loss on the real renderer in browser developer
  tools. For example, on a browser that supports the test extension, evaluate
  `document.querySelector("#sim-3d canvas")?.getContext("webgl2")?.getExtension("WEBGL_lose_context")?.loseContext()`.
  Confirm the canvas emitted `webglcontextlost` before scoring. Close developer
  tools, then check whether the participant can recover with no mouse, whether
  focus and the paused comparison remain usable, and whether both readings stay
  intact. Automatic recovery and recovery after choosing **Top-down** are
  separate outcomes. If the extension is unavailable, mark this test blocked.
  No result is assumed for runtime recovery or assistive technology.

## Answer key

Only the default concrete wall changes: x = 0.7 m, with y and z each spanning
−0.5 m to 0.5 m. TX/RX geometry and position, viewport, the selected tick and
radio settings match at the checkpoint. The file carries all effective
settings with units. This is Absolute mode, geometric knife-edge propagation,
fixed QPSK, 2.4 GHz carrier, 48 kHz sample rate, 100 MHz bandwidth, 40 dB noise
figure and 2 dB cable loss.

At tick 7, the native CLI produces:

| Quantity | Baseline | Concrete wall | Change, wall minus baseline |
| --- | ---: | ---: | ---: |
| Paths | line of sight | diffraction and transmission | Direct line of sight is blocked |
| Path power sum (dBm) | −44.0930 | −57.3792 | −13.2862 dB |
| Observed noisy block (dBm) | −43.7485 | −53.7850 | −10.0366 dB |
| Mean raw sample power (linear) | 4.2184693e−6 | 4.1830848e−7 | Compare as linear values or convert each to dBm |

The path sum adds each path's power separately. The simulated receiver adds
complex signals, so their phase and delay affect the combined block. That block
also contains noise and uses a finite sample window. The two changes answer
different questions. Studio values may be rounded; compare like quantities in
matching units. Do not subtract a linear raw value from dBm, infer model
accuracy from the match, or treat this block's BER as a field error rate.

Undo should restore the baseline readings and no-wall geometry at tick 7.
Playback or Step changes the comparison; start a fresh lab if time was
advanced. **Freeze** freezes telemetry, not simulation time. The studio's
**JSON** action copies scene geometry and **Report** describes the current
frame. Neither is a portable project export. The control uses the supplied project with the native CLI. The separate
authored task also requires a real save, portable export and import, but
does not require edit-history replay.

The final requested tick is 17. A range includes its start and end: one
checkpoint observation plus ten continuations, in order. Each tick has 128
raw, pre-correction I/Q pairs indexed 0 to 127 in `renderer_amplitude`
units. The terminal exits successfully without the studio or a network.
A request before tick 7 cannot reconstruct the previous edit history.

## Evidence and scoring

Only the golden control passes through the fixture-specific verifier. Use
the supplied fixture and each participant's **golden control** output folder:

```sh
python3 scripts/verify_wall_replay.py \
  examples/projects/open-field-wall.chronos.json /path/to/participant/outputs
```

The reviewer-side verifier uses Python 3's standard library; it is not needed
for the participant or native CLI. It checks the pinned input, tick/seed and
receiver identity, both cases' raw samples and stored measures at tick 7,
JSON/CSV agreement across all 22 case-ticks, and the noisy power recomputed
from I/Q. The local tolerances per component, linear power and dBm are
`1e-8`, `1e-12` and `1e-8` respectively. These do not certify another
platform or the physics. No later-tick values are stored as independent
reference truth.

Automated evidence: the participant's shell block ran on one macOS 27.2.1
arm64 developer host under network denial. The packaged native CLI was
built at `753223b432b1c701b2890802b825208cf4f4a69a`, without the separate
studio-entry changes. All 2,816 I/Q pairs agreed across CSV and JSON; both
tick-7 blocks had zero difference from saved I/Q. Both measures passed, and
the DSP path attribution agreed across JSON and CSV at all 22 case-ticks.
The earlier native CLI `99f0667cecf17be28621b1c6b1efb69c79c43274` reproduced
the measurements with `--compatibility` but lacks DSP attribution. The
separate Studio entry test exercised its routes and paused start. Neither
test proves the combined user journey or a second installation.

Record each criterion as **independent**, **assisted**, **not completed** or
**blocked**. Do not award human credit for the verifier or an automated browser
run. To count as an independent end-to-end pass, the person must meet every
criterion without a hint. Record the verifier as a separate field.

```text
Run code / role (student or engineer): __________________________
Source commit / bundle SHA-256 / project SHA-256: ______________
OS/version / CPU / browser/version: ___________________________
Viewport / zoom / mode / external network blocked: ____________
Elapsed minutes: ____________  Native badge + CLI provenance: __

1. Reached paused lab, pinned no-wall baseline at tick 7: _______
2. Added only the one wall, no tick or settings change: ________
3. Recorded path changes, both values and units for each: ______
4. Explained why summing path powers differs from the noisy block: __
5. Used Undo wall in the guided lab and verified the baseline
   was restored at the same tick: ______________________________
6. Saved/exported own cases, imported on second installation and
   showed both tick-7 captures have matching settings: ________
7. Replayed both own cases natively through tick 17 on both installations
   with the browser closed, and identified corresponding I/Q rows: ________
8. Reproduced the separate golden control without substituting it for
   the file they authored: ________

Access checks / pass, fail, blocked, or not run: _________________
First block or wrong turn / exact label / input / recovery: _____
Hints given and when: _________________________________________
Automated verifier status (including compatibility flag): ______
Anonymous local evidence filenames: ___________________________
```

Retain only the local record, relevant reports and numerical output for the
sample project. Do not collect screenshots, usernames, IDs tied to people,
screen recordings, browser history or unrelated saved projects. Keep failed
and blocked trials in the release evidence. This kit closes neither the
second-machine student/engineer check nor platform release qualification.
