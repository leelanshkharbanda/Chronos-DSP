# Architecture

## Overview

Chronos-DSP is a single Elixir/Phoenix application with a Rust NIF for the
sample-level signal path. The local Studio launches a private loopback listener
and browser session. It presents a 3D bench with a height-aware top-down
fallback. The legacy demo keeps its HTTP, CSV, WebSocket and named-scene
contracts. It does not open the private project store.

- `lib/`: control plane (world modeling, channel/path computation, simulation
  orchestration, metrics) and the Phoenix web UI.
- `native/chronos_dsp/`: Rust NIF data plane, compiled by Rustler into
  `priv/native/chronos_dsp.so` during `mix compile`.

## Desktop boundaries

- `Chronos.Desktop` owns native readiness and loopback startup. Its session
  adapter redeems short-lived grants for browser access. The desktop disables
  public raw WebSocket access; browser auth is not a sandbox against locally
  running software.
- `Chronos.Project` and its codec own saved case state and offline replay.
  `Chronos.Project.Store` owns durable local versions and recovery.
  `Chronos.Sweep` runs bounded studies from a frozen case. Preview, progress,
  cancellation and downloads are adapters around that computation.
- `Chronos.DesktopSupport` is separate from launcher startup, project access
  and logging. Its read-only preview and manual candidate verifier are
  described in [Local support](DESKTOP-SUPPORT.md).

## Experiment settings

Studio and transport adapters translate inputs into `Chronos.RunState`.
`SimServer` owns the selected world and clock, then hands the resolved
inputs to `SimFrame` and `Sim`. The native and reference DSP renderers
consume the same packed paths and scalar values. Channel math and its
low-level defaults stay in the physics modules; they do not override a
resolved run. See the [settings matrix](design/run-settings.md) for the
illustrative studio and legacy profiles.

## Module map

| Module | Responsibility |
| --- | --- |
| `Chronos.World` | Immutable-by-replacement world state: `Node` (`:tx`/`:rx`) and planar `Wall` structs, lookup, kinematic `step/2`, and `to_scene/3` serialization. |
| `Chronos.Geometry` | Vector, plane, reflection, polygon containment, and segment/polygon intersection math. |
| `Chronos.Channel` | Orchestrates the four path models (LOS, reflections, diffraction, transmission) per receiver; occlusion tests; strongest-first path cap across all transmitters; shared-option validation. |
| `Chronos.Channel.Physics` | Shared propagation conventions: free-space gain (normalized or physical Friis), dB conversion, transmit-power gain (`:tx_power`), link-budget mode (`:link_budget`), antenna gains (`:tx_gain_dbi`/`:rx_gain_dbi`), the absolute-power terms (`:noise_figure_db`, `:bandwidth_hz`, `:cable_loss_db`) with `noise_power_dbm/1`, `received_power_dbm/2,3`, `aggregate_power_dbm/1`, and `snr_db/2`, path length, Doppler, static carrier phase, finite guards, and `validate_opts!/1`. |
| `Chronos.Channel.Path` | Path struct: delay/gain/Doppler/phase plus kind, bounce order, polyline, and interactions. |
| `Chronos.Channel.MultiBounce` | Image-source reflections over distinct-wall sequences up to `:max_bounces`, deduplicated before the cap. |
| `Chronos.Channel.Diffraction` | ITU-R P.526 knife-edge paths (default) and opt-in UTD paths around blocking-wall edges. |
| `Chronos.Channel.Transmission` | One transmission path per blocked segment, summing crossed-wall transmission losses. |
| `Chronos.Material` | Illustrative 11-material catalogue: reflection, transmission, and diffraction losses in dB. |
| `Chronos.RunState` | Owns effective run settings, studio defaults, field validation, legacy default profiles and versioned settings recordings. |
| `Chronos.Scenario` | Built-in `orbit` / `open_field` / `statistical_tdl` worlds, viewport bounds, per-tick kinematics, and the channel options a scenario implies. |
| `Chronos.Packing` | Little-endian binary format for complex blocks (8 bytes/sample) and paths (24 bytes/path). |
| `Chronos.DSP` | NIF entry point, artifact presence/magic validation, one-time fallback warning, and fail-fast in production. |
| `Chronos.DSP.Native` | Rustler declarations: `nif_loaded/0`, `render_rx_block/5`. |
| `Chronos.DSP.Reference` | Pure-Elixir renderer with the same tick order and xorshift64* RNG as the NIF. |
| `Chronos.Sim` | Renders one complex block per receiver, packing that receiver's paths. |
| `Chronos.SourcePolicy` / `SourceExperiment` | Validate explicit source and receiver choices. Render each independent waveform separately or render one synchronized waveform over all retained paths, then add noise once for the receiver. Source policy v2 pairs a common training packet with the existing timing receiver. |
| `Chronos.Modem` | QPSK modulation/demodulation and BER. |
| `Chronos.Metrics` | Mean complex power and bounded history. |
| `Chronos.LinkMeasurement` | Finite-block expected clean signal and Auto selection, separate from the noisy block and legacy path-power sum. `Channel.Physics` supplies calibration and noise; `DSP` identifies the renderer that produced the observation. |
| `Chronos.Export` | Deterministic RFC 4180 CSV formatting for metrics rows and complex samples. |
| `Chronos.SceneStore` | File-backed named scenes: traversal-safe names, atomic writes, atom-safe ids, material-aware walls, capped storage with oldest-first eviction (ephemeral, ADR 0001). |
| `Chronos.Scene` | Stable XY bounds from nodes/walls and projection into pixels. |
| `Chronos.SceneEdit` | Pure server-side validation/application of drag commits (node move, wall translation, vertex move): bounds clamp, min-edge guard, z preserved. |
| `Chronos.PanelEdit` | Pure server-side validation/application of panel property edits (attenuation/Auto, z, material, add/remove wall); bounds and catalogue guards. |
| `Chronos.SceneSnapshot` | Normalized geometry snapshot (node/wall positions, material, attenuation; no `time_s`/velocities) used to compute the dirty-state indicator. |
| `Chronos.SimFrame` | JSON-safe frame (`from_world/2`); `metrics_and_dsp/2` (API) and `metrics/2` (CSV export) skip scene/display geometry; `default_tx_block/1` is the shared deterministic QPSK test block. |
| `Chronos.SimServer` | GenServer owning one session: world, tick, scenario, seed, sample rate, tick interval, noise power, transmit power, link-budget mode; `update_world/2`/`get_world/1` for editing (keeps an initial-world baseline). Emits session lifecycle telemetry. |
| `Chronos.SimSupervisor` | `DynamicSupervisor` for per-connection sessions (`:temporary` children). |
| `Chronos.RateLimit` | Hammer 7 ETS limiter (`:fix_window_per_key`) shared by HTTP and WebSocket connect checks; single-node by design (ADR 0001). |
| `Chronos.Runtime` | App version, build/runtime env, NIF status, timestamp, uptime for health JSON. |
| `Chronos.Config` | Production environment helpers: fail-closed `FORCE_SSL` resolution, scheme normalization, and port parsing for `config/runtime.exs`. |
| `Chronos.Config.UrlPort` | Optional `PHX_URL_PORT` normalizer (warns and falls back to `443` or `PORT` on invalid input). |
| `Chronos.Telemetry` | Idempotent `:telemetry` handler attachment; logs Chronos events via stdlib Logger with structured metadata (no JSON-formatter dependency). |
| `ChronosWeb.SimLive` | LiveView that starts/stops a session and pushes frames to the client hooks (`SimCanvas`, `ThreeScene`, and `DspCharts` subscribe to `sim_frame`; `UndoKeys` binds undo). |
| `ChronosWeb.HealthController` | `/healthz` and `/readyz`. |
| `ChronosWeb.SimulationController` | `POST /api/simulate`: stateless JSON metrics + DSP snapshot. |
| `ChronosWeb.ExportController` | `GET /api/export/{metrics,history,samples}`: CSV-only export. |
| `ChronosWeb.SceneController` | `GET/POST/DELETE /api/scenes`: named-scene CRUD with uniform JSON errors. |
| `ChronosWeb.ApiParams` | Endpoint-wide `/api/*` request rules, JSON parsing and transport translation; run settings resolve in `Chronos.RunState`. |
| `ChronosWeb.TelemetryPlug` | Emits `[:chronos, :api, :request]` start/stop events (duration, method, path, status) for `/api/*` requests; halt-safe. |
| `ChronosWeb.ClientIp` | `RemoteIp` wrapper: rewrites `conn.remote_ip` from trusted proxy headers when `CLIENT_IP_SOURCE` is configured; also parses socket `connect_info` headers. |
| `ChronosWeb.RateLimitPlug` | Per-IP endpoint-class and global Hammer budgets for `/api/*`, plus the WebSocket connect brake; JSON 429 with `Retry-After`. |
| `ChronosWeb.ApiSocket` | Raw `Phoenix.Socket.Transport` WebSocket at `/api/socket/websocket`: owns one `SimServer`, streams `SimFrame` JSON, structured errors, halt-on-slow-consumer backpressure. |
| `ChronosWeb.ErrorHTML` | HTML error pages (`404`, `405`, `406`, `413`, `500`, and fallback) for browser requests. |
| `ChronosWeb.ErrorJSON` | Uniform `{"error": message}` JSON error rendering. |
| `ChronosWeb.Endpoint` / `Router` | Static asset serving, LiveView and `/api/socket` WebSocket mounts, browser/API pipelines. |

## Supervision tree

```text
Chronos.Supervisor (one_for_one)
├── Phoenix.PubSub (Chronos.PubSub)
├── Chronos.RateLimit (Hammer ETS counters + periodic cleanup)
├── Chronos.SimSupervisor (DynamicSupervisor, one_for_one)
│   └── Chronos.SimServer (temporary, one per LiveView or WebSocket session; monitors owner)
└── ChronosWeb.Endpoint
```

`SimLive.mount/3` starts a session only for connected sockets. The session
monitors the LiveView process and stops on `:DOWN`; `SimLive.terminate/2` also
stops it explicitly. A crashed session is not restarted, because its world and
tick are UI-local state.

## Data flow

1. `SimLive` starts a `SimServer` with a scenario id, seed `1`, tick interval,
   and noise power.
2. `SimServer` owns the selected world and tick. Play and Step advance
   once before the studio renders. Wall and radio edits render that selection
   without moving the receiver or drawing a different noise realization.
   Pin keeps the selected frame, geometry and inputs. Undo restores the
   previous edit's bounds and motion at the current tick; Reset restores the
   starting selection. Streaming keeps its tick 0 first protocol by
   rendering before advancing. Both use the fixed `Scenario.advance_tick/2`
   transition, also used by `Scenario.advance_ticks/3` to reach a selected
   tick. A session started from an explicit world steps by velocity.
3. `SimFrame`:
   - computes display paths directly from `Channel` (LOS lines, reflection,
     diffraction, and transmission polylines);
   - builds a deterministic QPSK block, packs it, and calls `Sim.render/3`;
   - demodulates the first receiver's samples and computes BER, path count, and
     mean received power;
   - builds a DSP snapshot (128 constellation points, 128 waveform samples,
     64-bin radix-2 FFT magnitude; the exact naive DFT is kept for
     non-power-of-two lengths).
4. `Sim.render/3` asks `Channel.paths_for_rx!/3` for each receiver, packs paths,
   and calls `Chronos.DSP.render_rx_block/5`.
5. `Chronos.DSP` uses the NIF when loaded; otherwise it falls back to
   `Reference` outside production and raises when `:require_nif` is true.
6. `SimLive` assigns the frame and pushes it as the `sim_frame` event.
   `SimCanvas` draws it with Canvas 2D, `ThreeScene` renders the opt-in 3D
   view, `DspCharts` updates ECharts and keeps a 120-point BER history, and
   `UndoKeys` maps Ctrl/Cmd+Z to the undo event.

## Studio frame consumers

- Elapsed simulation time is not render identity. Play and Step advance the
  tick and record one walk observation. Paused wall, position and radio edits
  refresh the selected sample on the stage and BER/waterfall without adding a
  walk observation. Geometry changes re-anchor the walk; a mode change starts
  a new segment on its next observation.
- Reset, scenario selection and reopening a configuration start a new plot
  timeline. BER and waterfall history clear; an active walk keeps its recorded
  observations and starts a new segment without counting a position jump.
  Freeze keeps the captured chart trace, regardless of new frames.
- The studio's `frame_revision` identifies a pushed render, even when its tick
  and bounds match an older render. The stages reuse or rebuild their coverage
  grids according to their inputs and publish the revision they actually
  rendered. The RF report omits the coverage comparison until the grid matches
  the selected revision. A drag preview is not a committed coverage result.
  The WebSocket and export formats do not carry the studio revision.
- Scene drawing, path hover and ray tables present the latest geometry, not a
  sample history. Stage pulses are a wall-clock visualization, not observations.

### Spatial scene model

Both stages draw the same endpoint grid from `spatial_coverage.js`; only their
texture/raster adapters handle orientation. `spatial_stage.js` publishes the
active, current revision and checks compatible baseline units. `SpatialProbe`
renders a temporary point using the actual receiver pipeline and an immutable
selection from the supervised session. `spatial_walk.js` handles accepted tick
transitions and segmented observations before any plot or export. These
measurements have a [separate model and verification contract](SPATIAL.md).

## Channel model

`Chronos.Channel` composes four path models that share the conventions in
`Chronos.Channel.Physics`:

| Model | Module | Produces |
| --- | --- | --- |
| Line of sight | `Chronos.Channel` | `kind: :los` when the direct segment is clear |
| Reflections | `Chronos.Channel.MultiBounce` | `kind: :reflection`, orders 1..`:max_bounces` |
| Diffraction | `Chronos.Channel.Diffraction` | `kind: :diffraction` around a blocking wall |
| Transmission | `Chronos.Channel.Transmission` | `kind: :transmission` through a blocking wall |

- Free-space amplitude is `1 / distance` in the default `:normalized`
  link-budget mode, normalized so a one-metre path has unit gain. The opt-in
  `:link_budget` `:physical` mode replaces it with the Friis amplitude
  `(λ / (4πd)) * sqrt(Gt * Gr)`, where `Gt = 10^(tx_gain_dbi / 10)` and
  `Gr = 10^(rx_gain_dbi / 10)` (`:tx_gain_dbi` / `:rx_gain_dbi` default `0`,
  negative allowed). The normalized default keeps every existing render
  bit-identical (see [Link budget](../README.md#link-budget)). The `:tx_power`
  opt (integer `0..30` dBm, default `10`) is the transmit-power term of the
  link budget: every path gain is multiplied by
  `10 ** ((tx_power - 10) / 20)`, and the default calibrates the one-metre
  unit-gain normalization. It composes multiplicatively with the physical
  antenna terms; a calibrated free-space reference is −40.05 dB at 1 m /
  2.4 GHz. The physical mode is still relative, not an absolute dBm budget;
  the opt-in `:absolute` mode uses the same Friis spreading and adds the dBm
  readout (`Pr = Pt + Gt + Gr - FSPL - cable loss`, thermal noise
  `-174 dBm/Hz + 10 log10(B) + NF`, and per-path/aggregate SNR).
- A wall blocks the LOS path when the segment intersects its polygon. A point
  on the polygon boundary counts as inside the polygon, so a bounce or a
  transmission that lands exactly on an edge is a hit.
- Reflections use the image-source method: mirror the transmitter across the
  walls of an ordered sequence, intersect the mirrored segment with the last
  wall, then back-track the bounce points. Every bounce point must lie inside
  its wall polygon and every leg must be clear of the other walls.
- Reflection gain is `1 / total_distance` multiplied by the linear loss of
  every wall the path touches.
- Diffraction uses the corrected ITU-R P.526 knife-edge model by default:
  signed obstruction height, exact Eq. 30 Fresnel loss, no material
  double-count, the edges of one finite screen power-summed, and series walls
  combined by Deygout. Opt-in `:utd` (P.526 §6) carries the complex wedge field
  in the path's `gain`/`phase` with illustrative polarization and material
  options; it is documented in `Chronos.Channel.Diffraction`.
- Transmission paths exist only when the direct segment is blocked. There is one
  per blocked segment, and it accumulates the transmission loss of every wall
  it crosses exactly once.
- Walls carry a material (`Chronos.Material`) with reflection, transmission, and
  diffraction losses in dB. An explicit `attenuation_db` on a wall overrides
  the material's reflection loss only when finite and non-negative; the other
  two always come from the material. The catalogue values are illustrative,
  not calibrated measurements.
- In propagation revision 2, Doppler is the negative rate of change of the
  path length divided by wavelength, consistent with the carrier phase.
  The transmitter velocity is projected onto the first leg and the receiver
  velocity onto the last. Receding lowers frequency. Revision 1 keeps the
  previous sign for portable replay and unversioned transports. See
  [independent propagation references](physics-reference.md).
- `Channel.paths_for_rx/3` caps the paths it returns (`:max_paths`, default 32)
  and keeps the strongest ones first. `:diffraction` and `:transmission` can be
  switched off per call.
- **Opts note — `:tx_power`:** validated by `Physics.validate_opts!/1`
  (integer `0..30` dBm; negatives, floats, and wrong types raise
  `ArgumentError`) and applied in `Physics.path_gain/3` *before* paths are
  packed for the DSP. Both the Rust NIF and the Elixir reference renderer
  therefore consume identically scaled paths, so parity is preserved without
  touching either renderer. Received power scales by
  `10 ** ((tx_power - 10) / 10)`; the additive noise floor is unchanged. The
  default `10` dBm anchors the existing unit-gain normalization, keeping all
  golden/parity fixtures bit-identical. The API surface clamps to the same
  range through `ChronosWeb.ApiParams` (`validate_tx_power/1` for the
  `POST /api/simulate` JSON body; `parse_query_integer/5` with
  `default_tx_power/0` and `tx_power_range/0` for the export query strings).
- **Opts note — link budget:** `:link_budget` is `:normalized` (default),
  `:physical`, or `:absolute`, validated by `Physics.validate_opts!/1`
  alongside `:tx_gain_dbi` / `:rx_gain_dbi` (finite, magnitude ≤ 1000 dBi,
  negative allowed) and the absolute-power opts `:noise_figure_db`
  (0..100 dB), `:bandwidth_hz` (1..1e12 Hz, default `:sample_rate`), and
  `:cable_loss_db` (0..1000 dB). Physical/absolute mode is applied in
  `Physics.path_gain/3` before packing, so the NIF and the reference renderer
  keep parity without changes. Metrics report `link_budget_mode`, `fspl_db`
  (free-space path loss at the first transmitter-receiver separation),
  `tx_gain_dbi`, and `rx_gain_dbi`; `:absolute` additionally reports
  `received_power_dbm`, `noise_power_dbm`, `snr_db`, and the per-path
  `path_received_power_dbm` / `path_snr_db`. The CSV metrics columns are
  versioned (#73): `version=1` (default) keeps the legacy columns and
  `version=2` appends the link-budget ones.
- Frequency selectivity is available through the statistical TDL profiles and
  the high-sample-rate mode (see [physics-depth.md](design/physics-depth.md)).
  `ThreeScene` renders the world in 3D and `SimCanvas` renders the height-aware
  2D projection. Both send edits to shared scene validation. The renderer
  does not own committed geometry.

## DSP contract

`render_rx_block(tx_block, paths_block, sample_rate, noise_power, seed)`:

- `tx_block`: little-endian `{f32 re, f32 im}` per sample.
- `paths_block`: little-endian `{f64 delay_s, f32 gain, f32 doppler_hz, f64 phase}` per
  path.
- Output: the same complex layout as `tx_block`, one output sample per input
  sample.
- The renderer linearly interpolates fractional delays, multiplies each path by
  `gain * exp(j * (2π * doppler_hz * t + phase))`, sums paths, and adds complex
  Gaussian noise with power `noise_power` (variance split across I/Q).
- Randomness is xorshift64* with the seed XORed by `0x9E3779B97F4A7C15`; the
  Elixir reference reproduces the NIF's sequence for differential testing.

## Native artifact handling

`Chronos.DSP.nif_loaded?/0` checks for `chronos_dsp` / `libchronos_dsp` with
`.so`, `.dylib`, `.dll`, or no extension in `priv/native`, then reads the first
four bytes and accepts ELF, Mach-O (32-bit and 64-bit, both endiannesses),
universal/fat Mach-O (`CAFEBABE` / `BEBAFECA`), or PE magic. Only then does it
call `Native.nif_loaded/0`, rescuing `:nif_not_loaded` and
`UndefinedFunctionError`. Tests can force the answer with the
`:nif_loaded_override` application env.

## Web/UI

- No Node build step. `priv/static/app.js` registers `SimCanvas` and
  `DspCharts`, connects the LiveView socket, and is served as a static file.
- Phoenix, LiveView, and ECharts scripts are served from the app or vendored
  under `priv/static/vendor/`; there are no CDN dependencies.
- The scene hook uses `ResizeObserver`, caps device pixel ratio at 2.5, and
  draws on `requestAnimationFrame`. ECharts updates are coalesced per frame.
- `/healthz` and `/readyz` use the `:api` pipeline; `/` is a LiveView in the
  `:browser` pipeline with CSRF protection and secure headers.
- `POST /api/simulate` is a stateless JSON endpoint in the `:api` pipeline.
  `ChronosWeb.ApiParams` parses JSON bodies, rejects query strings on mutating
  `/api/*` requests and reserved `_`-prefixed fields, and runs before
  `Plug.MethodOverride`. The optional `tx_power` body field (integer 0..30
  dBm, default 10) is validated by `ApiParams.validate_tx_power/1` and scales
  the rendered signal power; the optional `link_budget` body field
  (`normalized` default, `physical`, `absolute`) is validated by
  `ApiParams.validate_link_budget/1`, and the absolute-power fields
  `noise_figure_db`, `bandwidth_hz` (default: the sample rate), and
  `cable_loss_db` by `validate_noise_figure/1`, `validate_bandwidth/1`, and
  `validate_cable_loss/1`. Errors render through `ChronosWeb.ErrorJSON`
  (`{"error": message}`) with JSON as the default fallback format; HTML error
  pages are kept for browsers.
- `GET /api/export/{metrics,history,samples}` are read-only CSV endpoints in the
  `:export` pipeline (CSV-only negotiation). They reuse `SimFrame.metrics/2`
  (no DSP snapshot) and source the scenario whitelist from `Scenario.ids/0`.
  All three accept the same `tx_power` query parameter (integer 0..30 dBm,
  default 10) via `ApiParams.parse_query_integer/5`.
  History steps the world incrementally and caps output at 1000 rows; errors
  share the uniform JSON shape.
- Production defaults to forced SSL with HSTS
  (`FORCE_SSL=true`/`PHX_SCHEME=https`). `/healthz` and `/readyz` are excluded
  from the redirect so internal probes work; `FORCE_SSL=false` is available for
  local containers. See [DEPLOYMENT.md](DEPLOYMENT.md).

## Telemetry

Chronos emits `:telemetry` events and logs them through the stdlib `Logger`
with structured metadata. **Design decision:** no JSON-formatter dependency is
added; metadata (`event`, `duration_ms`, `route`, `status`, scenario/session
ids, render options) rides on ordinary Logger events, so any formatter or
backend can consume it. A JSON formatter can be layered on later without
changing the event contract.

| Event | Emitter | Measurements | Metadata |
| --- | --- | --- | --- |
| `[:chronos, :sim, :render, :start]` | `Chronos.Sim.render/3` (`:telemetry.span`) | `system_time` | `receiver_count`, `sample_rate`, `seed` |
| `[:chronos, :sim, :render, :stop]` | same span | `duration` (native time) | start metadata + `noise_power` |
| `[:chronos, :sim, :render, :exception]` | same span, on raise | span exception measurements | start metadata + `kind`, `reason`, `stacktrace` |
| `[:chronos, :session, :start]` | `Chronos.SimServer.init/1` | `system_time` | `scenario`, `session` (pid), `custom_world` |
| `[:chronos, :session, :stop]` | `Chronos.SimServer.terminate/2` | `system_time`, `duration` | `scenario`, `session` (pid) |
| `[:chronos, :api, :request, :start]` | `ChronosWeb.TelemetryPlug` | `system_time` | `method`, `path` |
| `[:chronos, :api, :request, :stop]` | same plug, `register_before_send` | `duration` (native time) | `method`, `path`, `status` |

- `Chronos.Telemetry.attach/0` is called from `Chronos.Application.start/2`.
  It is idempotent (detaches any previous handler with the same id first) and
  logs `:stop` events at `info`, everything else at `debug`.
- The API plug sits after `Plug.Telemetry` and before the router, and only
  emits for `/api/*` paths. A mid-pipeline plug cannot wrap downstream plugs
  in `:telemetry.span/3`, so it emits the equivalent start/stop events
  directly; `register_before_send` also runs for halted conns, so error
  responses still produce a stop event with their status.
- Durations are native-time integers; the logging handler converts them to
  `duration_ms` for readability.

## Known limitations

- Reflections are distinct-wall sequences up to `:max_bounces` (default 2);
  there are no repeated-wall bounces. Diffraction is the knife-edge model by
  default; the opt-in `:utd` model is a 2D-specialized teaching approximation,
  not a calibrated full-3D UTD. The built-in scenarios use one transmitter and
  one receiver, though `World` and `Channel` support multiple nodes.
- Canvas is a height-aware top-down projection. Z affects actual geometry
  and path delays even when the drawing is planar. Use the inspector for
  exact coordinates when either view makes a gesture ambiguous.
- The physical link-budget mode is relative: the one-metre normalization is
  calibrated to the 10 dBm default, so its output is not an absolute dBm
  reference. The `absolute` mode adds the dBm/noise/SNR readout, but its
  M.1225 Table 6 template defaults are illustrative, not calibration.
  Antenna gains are editable in `-10..30` dBi from the dashboard sliders
  (disabled in `normalized` mode) and the JSON API.
- The physics-depth roadmap is locked in
  [design/physics-depth.md](design/physics-depth.md) (ADR 0003) and its slices
  (#61–#73, #75) have landed; this page describes the code as it exists in the
  repository.
- A connected simulation session is in memory. The authenticated desktop
  adapter saves portable checkpoints, autosaves and backups separately in
  `Chronos.Project.Store`. Anonymous named scenes use a different capped store,
  normally ephemeral unless a host mounts `SCENE_DIR`. Neither provides
  hosted accounts or collaborative editing.
- CSV export is CPU-bound and anonymous, but it sits under the same `/api/*`
  per-IP and global rate limits as the rest of the API (see
  [api-hardening.md](design/api-hardening.md)). Metrics and
  samples re-simulate from t=0 per request (the orbit kinematics are not
  expressible as one big step without changing the floating-point trajectory);
  samples renders all receivers and keeps the first. History steps incrementally
  and caps output at 1000 rows, but a worst-case range (`to=100000`, `step=100`)
  still does ~100k steps plus 1000 render passes. Bounds: ticks 0..100000,
  history rows ≤ 1000, samples limit 1..512. Caching stepped worlds and
  first-receiver-only rendering are performance-track candidates (see #25).
