# Replay a saved project offline

Run `bin/chronos-run` from an unpacked Unix Chronos Mix release. It uses
the bundled runtime and native DSP, not a system Erlang/Elixir install.
No server, browser, network, or secret key is needed. The project must be
a portable Chronos file; the older Studio `.txt` settings, share URLs,
and named scene JSON are not checkpoints. Their existing Studio, HTTP,
CSV, and WebSocket behavior is unchanged.

## Reproduce the wall comparison

The repository includes
[`open-field-wall.chronos.json`](../examples/projects/open-field-wall.chronos.json).
The file captures the Studio session's wall edit and settings. The runner
opens it directly. The Studio's project file picker is not yet implemented.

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

CSV files use a header and CRLF. Read `case_id_json`, `receiver_id_json`,
`channel_model_json` and `source_ids_json` as JSON after parsing the CSV. This preserves the exact
identifiers, including commas and spreadsheet formula prefixes. Join exports
on `project_sha256`, case, receiver and tick, not file name or row number.
The transmitter IDs identify configured nodes; they do not imply every source
contributed a retained path. The metrics CSV and report distinguish the
DSP path count from the display path count. The display paths do not establish
which paths were selected or discarded by the DSP cap.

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

## Verify a local build

Build with `MIX_ENV=prod mix release --overwrite`, then execute the example
with the bundled command, not `mix run`. The Apple silicon developer-host
smoke does not qualify a clean installer. Follow the
[desktop trial](DESKTOP-TRIAL.md) for supported targets, native libraries,
network-disconnected use, and clean-machine installation.
