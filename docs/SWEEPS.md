# Run a local parameter sweep

A sweep reruns one saved project case for each combination of wall material,
carrier frequency, receiver, tick and base seed. It does not edit or advance
the open Studio experiment. Run a study in the private desktop Studio or use
the bundled offline command-line runner without opening a browser.

## Run a study in Studio

Open a manually saved project and choose **Project tools → Sweep saved
case** from its measurement bench. Choose the source case, wall, materials,
carriers in Hz, receivers, ticks and seeds. To try one case first, leave the
numeric axes blank. Use **Preview study** to check the exact count, estimated
work and selected inputs. The preview does not start rendering. **Start
study** freezes the exact portable bytes from the manual save, including its
saved revision, CAS generation, SHA-256 digest, selected case and propagation
model. If the project changed after preview, reload before starting. A later
edit or save never changes an existing sweep.

**Stop after current case** waits for the in-flight case to record its
outcome. Open a study again from **Saved studies** after closing the page or
restarting Studio. **Resume remaining cases** runs only unrecorded cases.
**Retry failed cases only** runs recorded failures at their existing IDs;
successful attempts are retained. If checkpoint output fails, download the
other verified rows before repairing the disk issue. A damaged row must be
recovered before resuming the same checkpoint, so it is never silently
overwritten.

Use the case ledger to inspect which inputs changed and view selected power,
BER, bit and sample counts, exact seeds and engine. Each power measurement
carries its own unit. The comparison refuses a power difference if units
differ. Across-seed summaries group like settings and average only linear
renderer power. Use **Downloads and replay** for raw rows CSV, summary CSV,
JSON with I/Q, and the source project and sweep specification for CLI
replay. Desktop exports also identify the frozen saved revision, generation
and exact portable-file digest, distinct from the canonical plan digest.

Sweeps, snapshots and downloads are private to the authorized desktop session
and are stored locally outside named scenes. They are not available in the
hosted demo. The Studio uses the bounded runner below rather than a browser
simulation. An interaction during a sweep does not establish the 100 ms
cadence or laptop capacity; those need separate release measurements.

## Compare concrete and glass at two carrier frequencies

From a checkout with an unpacked Mix release, use the existing wall exercise
and the [example plan](../examples/sweeps/wall-material-carrier.json):

```sh
runner=_build/prod/rel/chronos/bin/chronos-run
project=examples/projects/open-field-wall.chronos.json
plan=examples/sweeps/wall-material-carrier.json

"$runner" sweep "$project" --plan "$plan" --dry-run
"$runner" sweep "$project" --plan "$plan" --checkpoint wall-study --output wall-study.json
"$runner" sweep "$project" --plan "$plan" --checkpoint wall-study --inspect \
  --format rows-csv --output wall-rows.csv
"$runner" sweep "$project" --plan "$plan" --checkpoint wall-study --inspect \
  --format summary-csv --output wall-summary.csv
```

The preview lists 24 receiver blocks, 3,072 complex samples and 12 world tick
steps. It also reports a relative geometry workload based on the wall polygons
and reflection depth. It is a screening estimate, not predicted seconds.
The results compare the same wall geometry before and after changing a single
material. If the saved wall has an explicit reflection-loss override, it
remains fixed; material-based transmission still uses the selected material
in a geometric channel. Matching output is possible when a changed input does
not affect the selected path at that tick or receiver.

## Study a saved RF experiment

Import the [configured study project](../examples/sweeps/configured-rf.chronos.json)
in Studio, select **configured-wall**, and open **Project tools → Sweep saved
case**. It retains the independent cochannel policy, trained receiver, source
waveform seeds and fixed serving transmitter (**west / tx-west**). The bare
**quiet** baseline remains a separate raw case. Preview both materials
(concrete/glass), carriers (2.4/5.8 GHz), receivers (center/desk), ticks (7/8)
and seeds (91/92). The cross product is 32 cases. The 13 dB reflection
override remains fixed across materials.

The same example can run without Studio:

```sh
project=examples/sweeps/configured-rf.chronos.json
plan=examples/sweeps/configured-rf.json
"$runner" sweep "$project" --plan "$plan" --dry-run
"$runner" sweep "$project" --plan "$plan" --checkpoint rf-study --output rf-study.json
```

The preview reports 10,752 raw complex samples (336 per trained capture) and
a conservative ceiling of 32,256 DSP render samples (two independent
waveforms and one possible noise render per case). This ceiling is a count
of rendered sample slots, not a timing or memory estimate. The separate
geometry estimate screens both cochannel path searches. The configured DSP
render ceiling is 262,144 sample slots per plan; lower the case or source
count if the case does not fit. An untrained cochannel block is 128 samples;
source-only policies do not invent BER. The trained common-waveform mode
requires source-policy version 2. It uses one shared training packet and at
most two DSP renders per case (one coherent waveform and one noise render).
An explicit phase cancellation can return an unscored capture, not a zero
BER. Old source-policy version 1 does not acquire timing in shared mode.

With cochannel policies, receiver axis entries are scene node IDs, not the
stable physical keys. The policy binds each receiver and transmitter to its
physical key; the run does not infer a new serving source. The carrier axis
changes the common carrier. Per-source power, gain, phase, modulation and
waveform seeds stay as saved. The renderer derives noise and waveform streams
from the selected tick, base seed and appropriate saved keys/seeds. A
receiver-only trained run instead uses the base seed plus selected tick.

## Sweep specification version 1

The preview and checkpoint use the frozen case’s propagation revision. A v1
project is not relabeled v2 by a newer installation. The specification
continues to use `version: 1` with the same axis names. A case with no saved RF
policy retains its schema-1 preview, results, row IDs and checkpoint format.
A case with an embedded policy uses schema-2 preview, results and manifest.
These include the canonical experiment SHA-256. A schema-1 checkpoint cannot
resume as schema 2; a policy change also requires a new checkpoint. Resume
still requires the same project, plan and engine.

Only `version` is mandatory. Omit an axis to keep its saved value. Axes are
ordered lists of distinct values; the nested order is material, then carrier,
receiver, tick and base seed. An omitted material axis and wall ID preserve the
checkpoint walls. There is no implicit random seed generation.

| Field | Accepted values |
|---|---|
| `version` | Integer `1` |
| `case_id` | Exact project case ID. Defaults to the active case. |
| `wall_id` | Exact checkpoint wall ID. Required with `materials`; geometric channel only. |
| `materials` | Illustrative catalogue IDs, e.g. `concrete`, `glass`, `brick`. |
| `carrier_hz` | Integer hertz: 915000000, 2400000000, 5800000000, 28000000000 or 60000000000. |
| `receiver_ids` | Exact receiver IDs. |
| `ticks` | Integer ticks from the saved tick through 100,000; each is a 0.1 s step. An edited checkpoint cannot replay an earlier tick. |
| `seeds` | Integer base seeds from 0 through 4294967295. See the preview’s seed policy (legacy and cochannel differ). |

The runner caps the UTF-8 plan at 16 KiB, each axis at 32 values, the product
at 256 cases and the sum of replayed world ticks at 10,000. Sweeps require
a scene with at most 16 nodes, 12 walls and 96 total wall vertices. The
relative geometry-work budget can further reduce the accepted case count for
scenes with many walls or reflections. These safety limits are not claims
about every laptop's performance.

The same base seeds are reused across the alternatives to support like-for-like
comparisons. For a repeat across seeds, compare the same material, frequency,
receiver and tick. Seed-plus-tick can repeat across different groups, so do
not count every sweep row as an independent draw.

## Read the results

- **JSON** contains the complete preview, inputs and differences from the
  source case, engine and model versions, ordered rows (including failures),
  uncorrected I/Q samples and summaries. The project SHA-256 represents the
  validated project as compact JSON with recursively sorted object keys,
  not the original file's whitespace or object-key order. The plan ID binds
  that digest to the case, wall and ordered axes.
- **Rows CSV** lists one row per completed case including errors, the applied
  inputs, BER, sample and bit counts, observed sample power and its unit, and
  JSON input differences. Use JSON when you need the uncorrected I/Q samples.
- **Summary CSV** is a numerical table by material, carrier, receiver and
  tick. It lists which requested seeds succeeded or failed, complex sample
  count, the mean and sample standard deviation of linear sample power, and
  descriptive block BER. A blank spread means fewer than two successful
  seeds. It is not a confidence interval or a guarantee about future errors.

Configured JSON `rows[].samples` is always raw I/Q before correction. For
the receiver-only timing policy it contains the full trained capture;
`payload_window_samples` is the uncorrected nominal payload window used for
that renderer’s observed power. For a cochannel policy observed power covers
the whole raw capture, and `aligned_samples` carries the corrected symbols
when available. The power window is labeled on each row. Received amplitude
uses renderer units; SNR and SINR are separate modeled ratios in dB, not
measured post-correction quality. Null ratio states preserve cases such as no
noise or no desired signal.

The receiver report supplies the number of evaluated and discarded payload
bits and the synchronization status. Acquiring timing and scoring zero
errors is not the same as failing to acquire: a lock failure has zero
evaluated bits, null BER/errors, and a retained raw capture. A source-only
case marks BER as unsupported and does not report evaluated bits. The Studio
power delta uses the first other recorded case with the same receiver, tick
and base seed. It does not show a delta against an unrelated receiver or draw.
The summary averages BER only over scored seeds, counts failed synchronization
separately, and includes the raw sample and bit counts. This descriptive
summary is not an independent-trials confidence interval.

A row's raw sample power is separate from modeled dBm fields. Summary power
stays linear; the runner does not average dBm. Blank values and JSON
`null` mean unavailable, not zero. Open CSV tables directly or import them
in a spreadsheet to plot any comparable series. A plot does not replace the
raw rows when comparing cases.

## Stop, inspect or resume a run

Use Ctrl+C or TERM. Run with `--checkpoint NEW_DIRECTORY` if you need to recover
work, then repeat the same command with `--resume`:

```sh
"$runner" sweep "$project" --plan "$plan" --checkpoint wall-study --resume --output wall-study.json
```

The checkpoint records each finished row and its checksum before starting another
case. A case already committed is never rerendered on a normal serial resume.
A noncommitted case can be repeated after an unexpected stop; temporary records
are ignored. Use one process per checkpoint. Rows are published atomically
and cannot overwrite an already completed row. Checkpoints require a local
filesystem with hard-link support. Keep the whole directory, not just the
manifest. If the project, plan or DSP engine changes or a row is damaged, the
runner refuses to join the two runs. Start in a new directory or recover the
original checkpoint; the runner never deletes it.

`--inspect` reads the results already saved without running another case. A
cancelled sweep exits 130 and leaves the export destination unchanged. A
completed sweep with failed cases writes its rows and exits 5. A failed
export exits 4 but leaves a checkpoint available for another export. Errors
and progress go to standard error. See the [headless replay errors](HEADLESS.md#errors)
for other statuses.

One sweep at a time is admitted within each application process. The runner
uses one low-priority case worker and lets other processes run between cases.
Cancellation is checked at case boundaries; it does not force-stop an ongoing
native render. Do not infer interactive cadence, cancellation latency or
system throughput from the case limits alone.

## Repeat the release check

Build the Unix release as described in [the headless guide](HEADLESS.md#verify-a-local-build),
then run:

```sh
python3 scripts/verify_sweep_release.py _build/prod/rel/chronos/bin/chronos-run
```

For the configured study use a second gate:

```sh
python3 scripts/verify_configured_sweep_release.py _build/prod/rel/chronos/bin/chronos-run
node scripts/e2e_local_sweeps.mjs _build/prod/rel/chronos --configured
```

The Python check stops a native 32-case study, records the existing row
checksums, resumes in a separate process, and matches selected raw/corrected
I/Q, metrics, seeds and policy digests with individual native CLI reruns. The
authenticated browser checks both synchronization outcomes, capture and
work counts, separate SNR/SINR, in-context CSV and JSON downloads, and
exact row/summary agreement with an independent native CLI. This verification
does not claim sustained responsiveness, field calibration or installed
platform qualification.

The original check uses separate packaged processes: it interrupts a native 256-case
sweep, inspects the checkpoint, finishes it with a deliberately failed export,
and compares a fresh export with an uninterrupted run. This tests result
identity and recovery, not sustained desktop performance.

### Verify the Studio workflow

```sh
MIX_ENV=prod mix release --overwrite
npm --prefix qa/browser ci --include=dev --ignore-scripts --no-audit --no-fund
npm --prefix qa/browser run install:chromium
node scripts/e2e_local_sweeps.mjs _build/prod/rel/chronos
```

Pass an optional second path to capture scratch screenshots at 640 and 1280
pixels in both themes. The browser test uses the bundled macOS/Unix launcher,
native DSP, a private temporary data directory, and a separate packaged CLI
process. It imports the wall project, previews a multi-axis plan, stops and
reopens it in a fresh process, and compares the selected case to the actual
CLI down to the I/Q samples and units. The test adds a failed row and blocks
a checkpoint write in its own scratch copy to verify the error and recovery
paths. It does not claim a human usability pass or certify a platform.

#### Native Studio verification record

On arm64 macOS 27.2.1, the packaged launcher and Chromium ran the saved legacy
propagation-v1 wall case with 3 materials, 2 carriers, 1 receiver, 2 ticks and
16 seeds per setting. Preview reported 192 cases and 24,576 complex samples.
A separate bench advanced from tick 7 to 8 while the sweep was running.
Stop retained 19 rows in this run. A new packaged process and fresh browser
context reopened exactly those rows. A deliberately persisted failure could
be selected from the keyboard and retried at the same ID without running
missing cases. A blocked checkpoint write afterwards left 190 readable rows;
resume finished with 192 unique IDs in plan order.

The first brick row at 2,400,000,000 Hz, rx1, tick 7 and base seed 1 reported
−53.08173393729074 dBm, 78 errors over 256 bits, 128 complex samples and
effective noise seed 8. An independent packaged CLI process reproduced the
row's exact serialized I/Q samples and metrics from the downloaded frozen
project. Both CSV links produced files. An incompatible saved model was
refused, and an unauthenticated browser could not open the study or download
its results. A separate one-case default study finished through the same UI.

Preview, stopped and completed pages were captured at 640 and 1280 pixels in
both themes. Automated checks covered keyboard preview focus, row inspection,
text contrast in both tables and the absence of page-wide overflow. The
viewport can scroll wide tables without widening the page. These checks do
not establish the 100 ms cadence, large-scene throughput, screen-reader
usability, clean-install behavior on other operating systems or release
qualification.
