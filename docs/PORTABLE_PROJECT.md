# Portable projects: Open field and one concrete wall

The [example project](../examples/projects/open-field-wall.chronos.json) contains a paused
Open field baseline and a concrete-wall variant. Both use receiver `rx1`, seed
`1` (effective seed `8`), tick `7` (0.7 s), and the same explicit studio
settings. The only physical change is the 1 m × 1 m concrete wall at
x = 0.7 m, spanning −0.5 m to 0.5 m in y and z. The project preserves the
same viewport bounds for both cases.

| Observation | Baseline | Concrete wall |
| --- | ---: | ---: |
| Display paths | line of sight | diffraction, transmission |
| Sum of individual path powers | −44.0930 dBm | −57.3792 dBm |
| Mean power of the noisy sample block | 4.21847 × 10⁻⁶, linear sample power | 4.18308 × 10⁻⁷, linear sample power |

The path power adds each route's power separately. The sample block adds the
complex signals, including their relative phases, and includes simulated
noise before it averages power. The differences answer different questions.
These are simulator observations with illustrative material and radio
settings, not field measurements or independent verification of the model.

## Reopen locally without the browser

From a built checkout, run the following for both cases:

~~~sh
MIX_ENV=test mix run --no-start --no-compile -e '
Application.load(:chronos)
Application.ensure_all_started(:telemetry)
{:ok, project} = Chronos.Project.read("examples/projects/open-field-wall.chronos.json")
for item <- [project.baseline | project.variants] do
  {:ok, %{frame: frame, samples: [first | _]}} = Chronos.Project.render(project, item.id)
  IO.inspect({item.id, frame.tick, frame.metrics.rx_id, frame.effective_seed,
              Enum.map(frame.paths, & &1.kind), frame.metrics.received_power_dbm,
              frame.metrics.received_power, first})
end'
~~~

To regenerate the file through the simulator and its ordinary add-wall edit:

~~~sh
MIX_ENV=test mix run --no-start --no-compile scripts/make_wall_project.exs > /tmp/open-field-wall.chronos.json
~~~

The generator pins the checked-in teaching fixture to `chronos-propagation-1`
so its existing samples can be regenerated. New experiments use the current
revision unless one is selected explicitly.

## Format and guarantees

- One UTF-8 JSON document: format `chronos-project`, schema version `1`.
  The model contract, tick duration, geometry/result units, and precision are
  separate from the schema version and from each case's app/engine provenance.
  Changing model math, receiver behavior, or a renderer's numerical contract
  requires updating the corresponding version and reviewing the fixtures.
- File schema 1 supports both `chronos-propagation-1` and
  `chronos-propagation-2`. New captures use revision 2, which corrects the
  geometric Doppler sign. Existing cases keep their recorded revision on
  open, rerun, and re-save, including the wall example above. A project
  cannot mix cases from different revisions. The CLI reports the revision
  it used in JSON and CSV. Old binaries that only know revision 1 reject
  revision 2 rather than silently rendering it.
- The baseline and ordered variants carry the effective settings and units,
  selected receiver ID, selected world time, positions, velocities, material
  and reflection override, bounds, initial world/tick/bounds, motion law and
  held nodes. Configured `noise_power` is recorded even in absolute mode,
  where the thermal noise model is used instead.
- Identifiers are not display labels or inferred proximity. Custom IDs are
  strings. Stored `{"builtin":"rx1"}` preserves an internal scenario ID
  without converting arbitrary input to atoms. IDs are unique within each
  entity class. No file paths, named scenes, or remote resources are loaded
  by project decoding. V1 retains the current simulator's shared waveform
  behavior; any explicit transmitter policy needs a later schema/model revision.
- Stored results include source IDs and display path geometry, the effective
  seed, full uncorrected 128-symbol complex receive block, path count, power,
  modulation, and BER. Display paths can have a larger cap than DSP paths.
  Saved results are observations, not instructions or a substitute for
  rerunning the current model.
- Use `Project.capture/3`, `Project.new/3`, and `Project.encode/1` to save a
  pair from live processes. `Project.read/1` or `Project.decode/1` validates
  before any session is created. Incompatible versions, malformed documents,
  missing fields, unknown fields, invalid geometry and receiver IDs are
  rejected without touching a running session or replacing a file.
- `Project.open_session/2` creates a fresh paused process. Use `Project.observe/3`
  with increasing ticks to render a range without redoing the earlier steps.
  Close the process with `Project.close_session/1`. The initial world supports
  resetting, but because the file has no edit history, project reruns before
  the selected checkpoint are rejected. Session-local Undo does not travel.
- Limits for v1: 8 MiB, up to 32 cases including the baseline, 64 nodes and
  64 walls per world, 256 vertices per wall. The reader never reads beyond
  the size limit plus one byte. An unknown version is not migrated or rewritten.

## Precision and verification boundary

Inputs, settings, units, case/source/receiver IDs, path ordering, and selected
tick/seed are checked without rounding. Binary64 state uses round-trip JSON
numbers; DSP returns binary32 complex samples represented as JSON numbers.
On the verified macOS Apple silicon installation, native and forced reference
renderers reproduced every wall-case sample when written with six decimal
places. Automated checks also use absolute tolerances of 10⁻⁸ per I/Q
component, 10⁻¹² for mean linear block power, 10⁻⁸ for dBm readouts,
10⁻¹² m for path vertices, 10⁻¹² for path gain, 10⁻¹⁵ s for path delay,
and 10⁻⁸ Hz for Doppler. Geometry uses the same binary64 calculations in both
runs; small tolerances check the saved representation without comparing rounded
display values. The moving edited case compares the selected frame and the
next ten ticks against the uninterrupted session, with exact world state.

The [local store](LOCAL_PROJECTS.md) keeps manual saves, autosaves, and backups
separate. The studio does not yet have a project picker, scheduled autosaves,
or a recovery prompt. Clean-machine checks and second-laptop walkthroughs are
still needed. No cross-platform precision guarantee is claimed.
