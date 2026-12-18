# Chronos-DSP

Real-time wireless propagation simulation: a small 3D world of transmitters,
receivers, and planar walls, rendered into complex baseband samples. This
glossary fixes the language for the simulator's domain; implementation details
live in `docs/ARCHITECTURE.md`.

## Language

**Local Studio**: The private desktop browser session started by the native
launcher. It has a project list, a scene, a properties inspector, and evidence.
It is not the anonymous web demo.

**Project**: A versioned portable experiment with a baseline, named case IDs,
effective settings, an exact selected tick and receiver, and enough world
state to continue. Local project names, notes, backups and autosaves are owned
by the local store, not by the portable file.

**Project case**: One captured world and run settings checkpoint. A variant is
a case next to the project baseline. The active case identifies what is open;
it need not be the pinned comparison reference.

**Pin**: Retain the exact current observation as a comparison reference. Pin
does not save a project, commit a geometry edit, or change simulation time.

**Recovery copy**: A new local project created from a chosen autosave or manual
backup. It leaves the original project unchanged.


### World and propagation

**Scene**:
A user-defined world (nodes and walls) saved under a name in the scene store.
_Avoid_: scenario (for user worlds), map, level

**Scenario**:
A built-in parametric world generator (`orbit`, `open_field`,
`statistical_tdl`).
_Avoid_: scene (for built-ins), preset

**Path**:
One propagation route from transmitter to receiver — line-of-sight, reflection,
diffraction, or transmission — carrying gain, delay, and Doppler.
_Avoid_: ray, link

**Bounce order**:
The number of wall reflections a path undergoes; first order is a single
reflection.
_Avoid_: hop count, bounce count

**Material**:
A catalogued wall substance with reflection, transmission, and diffraction
losses in dB.
_Avoid_: surface type, wall kind

**Scene model**:
The projection-independent representation of a world and its paths that feeds
both the 3D stage and the 2D top-down renderer.
_Avoid_: scene graph, view model, render data

**Knife-edge diffraction**:
The ITU-R P.526 single knife-edge model, the default for paths bending around
wall edges; true UTD is an opt-in model.
_Avoid_: UTD (as a synonym; it is the opt-in model)

**Transmission path**:
A path through a blocking wall, summing the transmission losses of the walls it
crosses.
_Avoid_: penetration ray

**Reference height**:
The representative height of a wall, the mean z of its vertices; editing it
translates the wall vertically without changing its shape or vertical extent.
_Avoid_: wall height (unqualified), base z

**Obstruction height**:
The signed height of an obstacle's top above the straight transmitter–receiver
line; negative when the edge lies below the line.
_Avoid_: clearance, edge height

**Fresnel parameter**:
The dimensionless knife-edge diffraction parameter
`v = h · sqrt(2/λ · (1/d1 + 1/d2))`.
_Avoid_: diffraction parameter (unqualified), K factor

**Static carrier phase**:
The phase a path accumulates from its delay at the carrier frequency,
`−2π·f_c·τ`, independent of Doppler.
_Avoid_: initial phase, absolute phase

**Delay spread**:
The rms spread of a channel's path delays; large spread makes a channel
frequency-selective.
_Avoid_: dispersion (unqualified)

**Tapped delay line**:
A channel representation as discrete taps, each with a delay, amplitude, and
phase.
_Avoid_: filter model, echo model

**Statistical tapped-delay-line profile**:
A named reference tap set (ITU-R M.1225) that reproduces a delay-spread
environment independently of scene geometry.
_Avoid_: channel preset, synthetic channel

**Delay scaling**:
The illustrative scaling of a statistical profile's tap delays to a chosen
delay spread; not a calibration.
_Avoid_: time stretching, magnification

### Simulation

**Session**:
One browser connection's supervised simulation process, discarded on
disconnect.
_Avoid_: user, connection (in domain prose)

**Effective run settings**:
The resolved inputs for a selected frame, including omitted defaults, model
choices, units, base seed and tick. They are distinct from measured results
and from the older transport-specific defaults.
_Avoid_: raw request params, profile (when the values are already resolved)

**Tick**:
One simulation step advancing 0.1 s of simulation time. That simulated step
is fixed at 100 ms. Live playback targets 100 ms between steps in wall time.
It slows when needed rather than changing the step size or skipping steps.
`Chronos.Timestep` names both values.

**Portable project**:
A versioned experiment file containing a baseline and ordered variants, each
with its own checkpoint, effective settings and observed results. Unlike a
named scene, it does not depend on the scene store.

**Checkpoint**:
The world, bounds, clock and motion state needed to reopen a selected tick
and advance as an uninterrupted session would.

**Frame**:
One rendered snapshot at a tick: paths, DSP samples, and metrics.

**Height-aware 2D**:
A top-down XY rendering that conveys z through visual cues while keeping the
layout planar; the WebGL2 fallback and optional toggle once v0.5 makes 3D the
primary stage (ADR 0006).
_Avoid_: 2.5D, pseudo-3D

**3D stage**:
The primary three.js viewport (`ThreeScene`) where the world is viewed, and
edited in 3D once ADR 0006 lands; the 2D top-down Canvas is its fallback and
optional toggle.
_Avoid_: viewer, canvas, renderer (when the stage is meant)

**View preset**:
A named camera framing of the 3D stage: `1` Perspective, `2` Top-Down, `3`
Isometric-angle, and `F` Fit, which frames the world's bounds.
_Avoid_: camera mode, view angle

**Color-by mode**:
What a path stroke encodes in the 3D stage: Path Kind, Gain dB, Delay ns, or
Doppler Hz.
_Avoid_: color scheme, palette, heatmap

**Dynamic-range gate**:
A display-only dB window that hides paths below a threshold relative to the
strongest path; it never changes the simulation.
_Avoid_: culling, filter (unqualified), path cap

**Vertex glyph**:
The marker drawn at a path interaction point, shaped by kind: reflection,
diffraction, or transmission.
_Avoid_: marker, vertex icon

**Focus and context**:
Emphasizing the hovered path with a per-path readout while the rest of the
scene stays visible, dimmed rather than removed.
_Avoid_: highlight, selection (for hover)

**Transmit power**:
The transmitter's output power in dBm, scaling every path gain relative to the
10 dBm reference default; it boosts the signal, not the noise floor.
_Avoid_: TX strength, power level

**Antenna gain**:
A transmitter or receiver gain in dBi applied only in the physical
link-budget mode.
_Avoid_: TX strength (for gain), antenna power

**Link-budget mode**:
Whether path gain uses the normalized default (unit gain at one metre), the
physical Friis form with wavelength and antenna gains, or the absolute mode
that adds the dBm/noise/SNR readout.
_Avoid_: gain mode, calibration mode

**Path power sum**:
The sum of each path's individual power before accounting for phase or
overlap. It can stay constant while the combined signal changes.

**Expected clean signal power**:
The mean power expected before noise over the selected block, using
independent unit-average-power input symbols and the renderer's path phases,
delays and Doppler. Auto uses this estimate, not the observed block.

**Observed block power**:
Mean squared magnitude of the actual rendered samples. It includes the
particular noise draw and is measured before receiver correction.

**Synchronized common waveform**:
Multiple transmitters send the same symbols at the same source timing. Their
retained paths add coherently at a selected receiver. The serving transmitter
identifies a source and does not exclude the other desired contributions.

### Engine

**Reference fallback**:
The pure-Elixir DSP implementation used when the native artifact is unavailable
outside production.
_Avoid_: software mode, slow path

**NIF parity**:
Bit-level agreement between the Rust NIF and the reference fallback: same
xorshift64* RNG, sample order, interpolation, Doppler rotation, and noise
scaling.
_Avoid_: equivalence (unqualified)

### Store and operations

**Scene store**:
The capped, file-backed store of named scenes: anonymous writes, oldest-first
eviction, ephemeral by default.
_Avoid_: database, save library

**Local project**:
A private, named experiment with notes, a portable project snapshot, and
independent manual and autosave revisions.

**Autosave**:
A private recovery copy of a local draft. It does not replace the manual save
or make the draft clean.

**Eviction**:
Dropping the oldest scenes (by modification time) when a scene-store cap is
exceeded; oldest first.
_Avoid_: garbage collection, pruning

**Dirty state**:
A named scene is dirty when its live geometry differs from the saved scene. A
local project is dirty when its complete draft differs from the last manual save.
_Avoid_: unsaved changes, modified flag

**Undo**:
Reverting the most recent edit to the world; render options (transmit power,
noise, speed) are not edits and are not undoable.
_Avoid_: rollback, revert (for single-step undo)

**Revert to saved**:
Restoring the world to the last saved or loaded scene, discarding subsequent
edits.
_Avoid_: reset (for this), reload

**Telemetry event**:
A named runtime observation — render timing, session lifecycle, or an API
request — emitted with measurements and structured metadata for logging.
_Avoid_: metric (unqualified), log line

**Coverage gate**:
The minimum total Elixir test coverage (80%) the suite must reach to pass.
_Avoid_: coverage target

**Property test**:
A test that checks an invariant over generated inputs instead of fixed
examples.
_Avoid_: random test (unqualified)

**Smoke test**:
A shallow boot-and-serve check of a fresh release: readiness with the NIF
loaded, the dashboard HTML, and static assets.
_Avoid_: sanity check, integration test (for the release check)

### Spatial measurements

- **Floor estimate:** direct-path teaching calculation on the Z = 0 m endpoint grid.
- **Selected-point probe:** one full receiver calculation at a temporary XYZ
  coordinate and a fixed selected tick, not a grid reading.
- **Strongest-source boundary:** change of direct-field winner between cells,
  not an automatic assignment of the serving transmitter.
- **Walk segment:** consecutive newer tick observations with compatible
  receiver, source, power unit and model provenance.
