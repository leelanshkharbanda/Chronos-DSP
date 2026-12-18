# Replay a saved project offline

Run `bin/chronos-run` from an unpacked Unix Chronos Mix release. It uses
the bundled runtime and native DSP, not a system Erlang/Elixir install.
No server, browser, network, or secret key is needed. The project must be
a portable Chronos file; the older Studio `.txt` settings, share URLs,
and named scene JSON are not checkpoints. Their existing Studio, HTTP,
CSV, and WebSocket behavior is unchanged.

## Reproduce the wall comparison

Use the [one-wall worksheet](labs/one-wall/participant.md) for the studio and
terminal exercise. The [facilitator copy](labs/one-wall/facilitator.md) has
the input pins, answer key and verification procedure.

The repository includes
[`open-field-wall.chronos.json`](../examples/projects/open-field-wall.chronos.json).
The file captures the Studio session's wall edit and settings. The runner
opens it directly. In Studio, use **Saved labs → One wall, same tick: saved replay** to open the
same inputs. The [lab catalogue](TEACHING_LABS.md) also covers motion, timing,
interference, noise and coverage.

```sh
runner=_build/prod/rel/chronos/bin/chronos-run
project=examples/projects/open-field-wall.chronos.json

"$runner" "$project" --variant baseline --receiver rx1 --tick 7 --output baseline.json
"$runner" "$project" --variant concrete-wall --receiver rx1 --tick 7 --output wall.json
"$runner" "$project" --variant concrete-wall --range 7:17 --format metrics-csv --output wall-trace.csv
"$runner" "$project" --variant concrete-wall --format samples-csv --output wall-iq.csv
"$runner" "$project" --variant concrete-wall --format markdown --output wall.md
```

Without options, the runner uses the saved active case, receiver and tick,
and emits JSON to standard output. `--output -` also writes to standard output.
Identifiers are case-sensitive. Specify either `--tick N` or `--range FIRST:LAST`;
a range is inclusive and may contain up to 64 ticks. A range advances one
session in order, rather than reopening the project for every row. An edited
checkpoint cannot answer questions about earlier ticks. Open a case saved at
the earlier tick instead.

## Replay an explicit RF policy

A case with an embedded RF experiment runs with that policy automatically.
Pass `--receiver ID` to select a different bound receiver. A sidecar passed
via `--experiment PATH` is accepted only when the selected case has no
embedded policy, so an override cannot silently change a saved experiment.

For cochannel JSON results, `samples` contains raw I/Q. A saved trained
experiment or a [synchronized timing sidecar](COCHANNEL_LAB.md#optional-timing-receiver-with-the-common-waveform)
adds `aligned_samples`, which contains corrected payload I/Q.
Failed training leaves `aligned_samples` empty and BER unavailable.
The samples CSV continues to contain raw I/Q only. The cochannel JSON
`experiment.digest_basis` identifies embedded canonical JSON; existing
sidecars still report the digest of their original bytes.

## Repeat a study across several inputs

Use [local sweeps](SWEEPS.md) to preview, compare, interrupt and resume multiple
materials, carrier frequencies, receivers, ticks and base seeds. Sweeps
reject a case with an explicit RF policy rather than replaying it as the raw
demo. Use individual runs or a `--range` for such cases.

## Result schema 1

- **JSON** is the complete result. It records the source file's SHA-256 and
  schema, ordered case IDs, the selected case's effective settings with units,
  checkpoint tick, and saved provenance. Each observation records its selected
  tick and receiver, transmitter IDs, effective noise seed, actual engine and
  engine version, the Studio frame and the full ordered `samples` array as
  `[real, imaginary]` pairs. The frame's `metrics.radio` is the versioned power
  and SNR readout; the other frame fields retain their existing Studio meanings.
- **Metrics CSV** is one row per tick. It includes identity, units, finite
  power/SNR values, SNR state, effective settings and limitations. The four
  power columns mean, respectively, the incoherent sum of individual path
  powers, the estimated signal without added noise, the observed noisy sample
  block and the applicable noise reference. Read `power_unit` before comparing.
  Relative modes use `relative_linear`, not dBm. Empty values are unavailable,
  not zero. The same is true of JSON `null`.
- **Samples CSV** is one row per raw, unequalized I/Q sample in ascending tick
  and sample index order. The index starts at zero for each tick; the amplitude
  unit is `renderer_amplitude`, even in Absolute mode. Use the matching JSON or
  metrics CSV for the complete settings, power measures and limitations.
- **Markdown** summarizes the selected replay, with distinct measurements and
  effective settings. It is for reading, not parsing.

## Which paths produced the samples?

In JSON, read `frame.metrics.dsp_path_set`. In metrics CSV, parse
`dsp_path_set_json` as JSON. These give the ordered paths that the selected
receiver actually passed to the DSP, not paths inferred from the drawing.
Each path has a stable route ID, source and receiver IDs, kind, and the exact
packed delay (seconds), gain (linear amplitude, including receiver cable loss
in Absolute mode), Doppler (Hz), and phase (radians) used by either engine.
Wall IDs identify the route; for diffraction they identify the wall sequence,
not a fixed edge point. Statistical IDs identify the profile and tap index.
`source_ids` still lists all configured transmitters. Unflagged project replay
uses the shared-waveform demonstration. For opt-in independent interference,
an explicit serving transmitter, or reception timing, choose a versioned
experiment policy as described in the [cochannel lab](COCHANNEL_LAB.md).
That evidence is separate from the legacy result structure.

The DSP path set keeps at most 32 paths for the selected receiver. The stage
searches independently for up to 64 per displayed receiver. The versioned
frame's `display_path_sets` groups IDs in the same order as the legacy flat
`paths` array; metrics CSV carries it as `display_path_sets_json`. A DSP set
is not necessarily a prefix of a display set. Counts are scoped to each set:

- `enumerated_count` is the number found by the bounded search.
  `dropped_at_final_cap` is the exact number then cut by the final cap.
- `omitted_count` is that same count when the bounded search finished. It is
  null when a reflection search reached an earlier cap with sequences still
  untested. The report does not invent IDs for any omitted path.
- `truncation` is `truncated` when the final cut definitely removed paths,
  `unknown` when an earlier cap leaves omissions unresolved and none are
  proven, and `complete` otherwise. Complete is relative to the requested
  model and its reflection order, not a claim about all physical rays.

CSV files use a header and CRLF. Parse all `*_json` fields as JSON after CSV
decoding to preserve identifiers containing commas or formula prefixes. Join
each samples CSV row to its attribution in JSON or metrics CSV by project
SHA-256, case ID, receiver ID and tick. Check model, app, and engine metadata
when comparing separate runs. The estimator name, application version,
propagation version, DSP engine version, and file schema versions are distinct.
Legacy HTTP CSV layouts are unchanged.

JSON and the headless sample CSV preserve the renderer's binary32 samples as
round-trip decimal numbers. On this installation the JSON, CSV and Studio
observation use the same sample block. Legacy HTTP sample CSV still uses six
decimal places, so round both sides to that precision when comparing it. The
project precision declaration gives the local sample comparison tolerance
(`1e-8` absolute per component). Do not treat it as a cross-platform installer
or physics certification.

## Errors

| Exit | Diagnostic | What to do |
|-----:|---|---|
| 0 | Success | Results are complete. |
| 2 | `invalid_input` or `read_failed` | Check the named file, option or field. |
| 3 | `incompatible_version` | Open the project with a compatible Chronos release. |
| 4 | `output_failed` | Choose a writable file in an existing directory. |
| 5 | `run_failed` | Check the reported simulation or bundled runtime issue. |
| 130 | `cancelled` | Ctrl+C and TERM interrupt the packaged command; retry as needed. |

Diagnostics go to standard error. For `--output PATH`, the runner writes a
temporary sibling and renames it only after a successful write. An invalid
run, write error, or cancellation before that rename leaves a previous file
intact. The runner rejects the source file as its own destination. Standard
output cannot be rolled back after bytes reach a pipe, so scripts that need
atomic results should use an output file and check the exit status.
If output had already been committed when a signal arrived, the wrapper
retains the successful result and exit status.

## Verify a local build

Build with `MIX_ENV=prod mix release --overwrite`, then execute the example
with the bundled command, not `mix run`. Check packaged cancellation with:

```sh
python3 scripts/verify_replay_signals.py "$runner" "$project"
```

The Apple silicon developer-host smoke does not qualify a clean installer. Follow the
[desktop trial](DESKTOP-TRIAL.md) for supported targets, native libraries,
network-disconnected use, and clean-machine installation.
