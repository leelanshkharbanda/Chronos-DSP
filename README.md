# Chronos-DSP

[![CI](https://github.com/leelanshkharbanda/Chronos-DSP/actions/workflows/ci.yml/badge.svg?branch=master)](https://github.com/leelanshkharbanda/Chronos-DSP/actions/workflows/ci.yml)

Chronos-DSP is a local lab for wireless propagation. Build a scene, keep the
same simulation tick while changing one input, then compare the paths and
received signal. A portable project saves the experiment, not just a picture
of the scene.

If you have a staged native Unix package, start with the [local Studio guide](docs/STUDIO.md).
It covers the one-wall exercise, saving and recovering projects, and replaying
a saved case without a browser or internet connection. Apple silicon macOS,
Windows x64 and Linux x64 are targets, not qualified minimum specifications.
See the [desktop target trials](docs/DESKTOP-TRIAL.md) before installing.

A separate legacy developer/demo path retains the built-in scenarios, named
scenes, HTTP, CSV, and WebSocket interfaces. The public demo does not serve
private projects. The rest of this README documents both the simulation and
the developer/demo entry points.

## Features

- **Deterministic geometric channel** (`Chronos.Channel`): line-of-sight,
  specular reflections off planar wall polygons (first order and higher, via
  the image-source method), knife-edge diffraction around blocking walls,
  transmission through walls, wall occlusion, `1/r` free-space amplitude
  normalized at one metre (opt-in Friis physical mode), material-driven
  attenuation in dB, and Doppler from relative velocity projected onto each
  path. Path count is capped so a busy scene stays bounded.
- **QPSK DSP** (`Chronos.Modem`, `Chronos.DSP`): QPSK modulation/demodulation,
  fractional-delay interpolation, Doppler phase rotation, complex AWGN,
  received power, and BER. Noise uses an explicit xorshift64* seed, so runs are
  reproducible.
- **Rust NIF with a real fallback** (`native/chronos_dsp`,
  `Chronos.DSP.Reference`): `render_rx_block/5` runs on a dirty CPU scheduler.
  The Elixir reference mirrors the NIF's sample order, interpolation, rotation,
  and RNG. The NIF is required in production and optional in dev/test; artifact
  magic is checked before loading so a missing or foreign binary degrades
  cleanly instead of crashing.
- **Native Studio and legacy dashboard** (`ChronosWeb.SimLive`): the private
  desktop bench has a 3D stage with a height-aware Canvas 2D fallback, a
  measurement inspector and evidence dock, local projects, and saved studies.
  The legacy dashboard retains its public teaching controls. Both serve
  three.js and ECharts locally; no CDN or frontend build step is needed.
- **Controls**: play/pause, single step, reset, noise
  (off/low/medium/high), scenario switching (`orbit`, `open_field`,
  `statistical_tdl`), a sample-rate select (48 kHz default, 10 MHz, 100 MHz),
  a link-budget select (`absolute` studio default, `normalized`, `physical`), TX/RX
  antenna-gain sliders (-10..30 dBi, step 0.5, disabled in `normalized` mode
  where the gains have no effect), and (on the statistical scenario) an
  illustrative delay-scale input with a read-only profile/rms-delay-spread
  readout.
  Paused geometry and radio edits keep the selected tick. Pin captures that
  frame, and Undo restores the previous edit without advancing time.
- **Supervised sessions**: every browser connection owns a `Chronos.SimServer`
  under `Chronos.SimSupervisor`; sessions are `:temporary`, monitor their owner,
  advance in fixed 0.1 s simulation steps, and stop on disconnect. Studio
  targets 100 ms between live frames; system delays can make playback slower.
- **Operational endpoints**: JSON liveness (`/healthz`) and readiness
  (`/readyz`), the latter failing with `503` when the NIF is required but not
  loadable.
- **Headless JSON API** (`POST /api/simulate`): run a built-in scenario without
  a browser, with bounded, validated parameters and uniform JSON errors. See
  [JSON API](#json-api).
- **WebSocket streaming** (`/api/socket/websocket`): subscribe to a
  `SimServer` session and receive `SimFrame` JSON without LiveView. See
  [WebSocket streaming](#websocket-streaming).
- **CSV export** (`GET /api/export/{metrics,history,samples}`): metrics, tick
  history, and complex samples as CSV. See [CSV export](#csv-export).
- **Portable experiment files**: the versioned [Open field wall project](docs/PORTABLE_PROJECT.md)
  saves a baseline and variant with complete simulation checkpoints, settings
  and observed samples. The project API can reopen and rerun a case offline.
- **Saved-case sweeps**: run a [local Studio or offline study](docs/SWEEPS.md)
  over materials, carriers, receivers, ticks and seeds. Saved RF policies keep
  their serving source and receiver model; results distinguish raw I/Q,
  scored payload bits, failed acquisition, SNR and SINR.
- **Named-scene store** (`GET/POST/DELETE /api/scenes`): capped, ephemeral
  file-backed scenes for the anonymous showcase (ADR 0001). See
  [Named scenes](#named-scenes).
- **Quality gates**: StreamData property tests, an >=80% coverage gate,
  `:telemetry` events with structured logging, and a release smoke test
  (`bin/smoke`). See [Tests and checks](#tests-and-checks).

Physics scope: the channel covers line-of-sight, multi-order reflections
(default up to two bounces), knife-edge diffraction, wall transmission, and a
material catalogue with per-material reflection, transmission, and diffraction
losses. Diffraction is the ITU-R P.526-style knife-edge model by default; an
opt-in UTD model (`diffraction_model: :utd`, P.526 §6) carries the complex
wedge field with illustrative polarization and material options, and never
replaces the default silently. An opt-in statistical TDL mode replaces
geometric multipath with the ITU-R M.1225 reference profiles (Indoor A is the
built-in scenario), plus an explicitly illustrative delay-scaling control. The
sample rate is a render
option from 1 kHz to 100 MHz (default 48 kHz): at 48 kHz the geometric channel
is flat (`T_s >> sigma_tau`), and the high-rate mode (>= 10 MHz) is what
resolves path delays into real taps, so geometric frequency selectivity can be
demonstrated rather than only statistical profiles. The statistical mode
remains a reference-profile demonstration without claiming a calibrated
measurement. Legacy API calls without versioned settings use their documented defaults.
The Studio defaults to Absolute; Relative and Friis-relative modes do not
report calibrated dBm. The material losses are illustrative. The Studio uses
3D editing and exact numeric controls, with a height-aware 2D projection.
The raw baseband demonstration supports BPSK, QPSK and QAM variants; the separately
selected [timing receiver](docs/design/timing-receiver.md) reports its own
acquisition and BER evidence. This is not OFDM, FEC, or field calibration.

## Architecture

```text
Browser
  LiveView events (toggle / step / reset / noise / scenario / view)
  WebGL2 3D scene + height-aware Canvas 2D fallback
  ECharts telemetry
          │
          ▼
ChronosWeb.SimLive ──owns──► Chronos.SimSupervisor (DynamicSupervisor)
          │                        └── Chronos.SimServer (one per session)
          │                               ├── Chronos.Scenario (orbit | open_field | statistical_tdl)
          │                               ├── Chronos.SimFrame
          │                               │     ├── Chronos.Channel + Geometry (paths)
          │                               │     └── Chronos.Sim
          │                               │           ├── Chronos.DSP (Rust NIF)
          │                               │           └── Chronos.DSP.Reference
          │                               └── tick / seed / noise / bounds
          ▼
Phoenix endpoint
  GET /healthz   GET /readyz   GET / (LiveView)
```

The Rust NIF is compiled and copied into `priv/native/` by Rustler during
`mix compile`; `cargo` must be on `PATH`.

## Developer and demo quickstart

For the private desktop package, use the [local Studio guide](docs/STUDIO.md).

Legacy demo container:

```bash
docker run --rm -p 4000:4000 -e SECRET_KEY_BASE="$(openssl rand -base64 48)" ghcr.io/leelanshkharbanda/chronos-dsp:latest
```

Open <http://localhost:4000>. Building from local source instead:

Requirements:

- Erlang/OTP 28.3.1 and Elixir 1.19.5-otp-28 (see `.tool-versions`; the project
  declares `elixir: "~> 1.15"`). The Docker image builds against Erlang 28.3.3,
  the closest published 28.3.x patch; see
  [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).
- Rust 1.89.0 (pinned in `.tool-versions` and CI; the crate uses the 2021
  edition and a Cargo lockfile v4).
- [asdf](https://asdf-vm.com/) or [mise](https://mise.jdx.dev/).

```bash
git clone https://github.com/leelanshkharbanda/Chronos-DSP.git
cd Chronos-DSP
asdf install        # or: mise install
bin/setup           # toolchains + mix deps.get/compile + cargo build
mix phx.server
```

Open <http://localhost:4000>. The dashboard connects, starts an `orbit` session,
and begins ticking. The engine badge shows `Native NIF` or `Reference fallback`
depending on whether the artifact loaded.

If you only want Elixir dependencies:

```bash
mix deps.get
mix compile        # Rustler builds the NIF here
mix phx.server
```

## Studio Workspace & Keyboard Shortcuts

Run `mix phx.server` and open the dashboard (<http://localhost:4000>) for the
studio workspace: a 3D scene stage with an inspector rail, a telemetry dock,
and a command palette.

**Built-in scenarios** (Controls rail): 7 scenarios — `orbit` (Orbit + corner
walls), `open_field`, `statistical_tdl` (ITU-R M.1225 Indoor A), `corridor`
(L-corridor), `office_glass` (Glass partition), `urban_canyon` (Urban canyon),
and `warehouse` (Metal warehouse).

**3D stage** (v1.0.0): free-orbit 3D view (vendored three.js + OrbitControls,
WebGL2 with a Canvas 2D fallback). Drag TX/RX in 3D — **Shift+Drag Z-elevation**:
Shift+drag changes Z height; click a wall to select it in the inspector; hover a
path for gain/delay/Doppler readouts. Layers: **3D First Fresnel Zone** (`F`)
and **3D Antenna Radiation Lobes** (`A`), RF heatmap (3D floor coverage with
peak/floor readout) and a **floor probe** — hover the floor to read local power
— plus wavefront pulses. Multi-Band Carrier 915 MHz–60 GHz with
frequency-dependent wall penetration loss (RF disclosure, `#carrier-freq`). The
Top-down 2D view is the Canvas 2D fallback and the wall-drag surface.

**Multi-Modulation & Auto (AMC)**: switch carrier modulation between **BPSK**,
**QPSK**, **16-QAM**, **64-QAM**, and **Auto (AMC)** live rate adaptation — AMC
steps between schemes as SNR changes entering and exiting wall shadows.

**3D RF Tape Measure** (`M`, v1.2.0): toggle the 3D tape measure (`M` or the
command palette `Measure RF Distance`), click two floor points, and read the
distance with live **FSPL** (at the current carrier) and first-Fresnel radius
**r₁** — `… m · FSPL … dB · r₁ … m`. Focus the 3D canvas and press `Esc` to
clear it.

**2D Draw Wall Tool** (v1.1.0–v1.2.0): in Top-down 2D, click **Draw Wall**
(`.draw-wall-btn`), pick a material from the 11-material RF brush
(`.draw-wall-material`: concrete, brick, drywall, glass, metal, plaster,
plywood, reinforced concrete, soil, water, wood), then drag across the
floorplan to add the wall — hold Shift while dragging for a **Shift-drag 45°
snap** to axis/diagonal walls. The Scene inspector lists each wall's length and
transmission loss (`m · … dB`); **Undo** removes it cleanly.

**Spatial RF coverage %** (v1.3.0): both the 3D and 2D heatmaps show a live
**coverage %** readout (`.scene-3d-heat-coverage` / `[data-heat-coverage-pct]`,
0–100) — the share of floor cells above the coverage threshold.

**1-Click Architectural Floorplan Templates** (`Room`, `Corridor`, `Office` in **Scene & Walls** & `⌘K`, undoable) and **RF Coverage Iso-Contour Boundary Overlay** on 3D & 2D heatmaps (v2.0.0): bounds-fitted layouts with a doorway gap, concrete hallway, and glass partitions.

**Multi-AP Site-Survey Mode**: use **Add AP (TX)** / **Add Access Point (TX)** to add transmitters (up to 4 transmitters) and **Remove** to delete an extra AP; best-server logic drives the 3D/2D heatmaps and the live spatial coverage % readout, so each added AP boosts covered floor area. In Multi-AP scenes the **3D First Fresnel Zones** render independently per AP (cyan/amber/red clearance per link) and the **3D Floor Probe** reports the best-server AP ID (`tx1`/`tx2`/…) alongside the local value, distance, and wall count. The **Ray Inspector** also shows a **Multi-AP Per-AP Serving Summary** (`[data-ap-summary]`) listing each AP's serving share in multi-AP scenes, with **2D Best-Server Floor Probe parity** so the top-down view reports the winning AP the same way as 3D.

**Multi-AP RF Handoff / Roaming Boundary Overlay** (v2.7.0): amber-gold wall-aware best-server boundary lines appear on both 3D & 2D heatmaps when 2+ APs are active.

**Bidirectional Wall Selection Sync (3D/2D ↔ Inspector)** (v2.8.0): clicking a wall in the 3D or 2D view highlights its Scene inspector card, clicking a wall card selects the wall in the scene, and `Esc` clears the selection.

**Channel Bandwidth Selector (20–400 MHz Wi-Fi / 5G NR presets)** in **Advanced RF** & `⌘K` (v2.9.0): pick the channel bandwidth (20–400 MHz); the Shannon capacity (`[data-hud-capacity]`) and thermal noise floor scale live with the selected bandwidth.

**Interactive Cable / Feeder Loss Slider (`0–15 dB`)** and **1-Click Copy Link Budget Markdown** (v3.0.0): drag the feeder-loss slider in **Advanced RF** to add 0–15 dB of cable/feeder loss live (reflected in the absolute-mode received power), and copy the full link budget — TX power through fade margin — as Markdown with one click from the Link Budget panel.

**Wall Loss Badges & Multipath RF Report** (v3.1.0): explicit `tx / refl` wall loss badges on 3D & 2D canvases, and multipath `RMS Delay Spread (στ)` + `Coherence Bandwidth (Bc)` in exported Markdown RF Reports.

**Interactive Receiver Noise Figure (`NF`) Slider & 3D Node Quick-Focus** (v3.2.0): drag the receiver noise figure slider in **Advanced RF** to vary `NF` live, and quick-focus a node in the 3D scene from **Scene & Walls** to jump the camera to that transmitter/receiver.

**Telemetry dock** (v1.0.0): Overview (constellation/waveform/spectrum), All 5
panels, and single-panel tabs (Constellation, Waveform, Spectrum, CIR/PDP,
BER, `|H(f)|`). The `|H(f)|` panel shows **$B_c$ + Deep-Fade Notch Markers**.
**Real-Time RF Spectrogram Waterfall** replaces the spectrum chart on toggle
(`[data-waterfall-toggle]`). Badges: constellation shows live **EVM %**; CIR
shows **σ_τ (rms delay spread)** with path count; `|H(f)|` shows **$B_c$**.
**Freeze** pins the current trace as a ghost compare trace; **Unfreeze** clears
it. **Expand** toggles the dock layout; **Resizable Splitters** resize the rail
and dock panes by dragging.

**Multipath Ray Inspector** (Scene rail): per-path rows (gain/delay/Doppler)
with a `[data-ray-count]` total (`N paths`). **Interactive Ray-Inspector
Click/Hover-to-Highlight** in 3D & 2D: click (or hover) a `[data-ray-rows]`
row to lock-highlight that path in the 3D and 2D views; clicking the same row
again clears the highlight.

**Walk-Test Recorder** (`#walk-test`): record a walk test, view **Outage %**
(frame SNR outage), switch SNR/BER metric, and export **CSV** or **JSON**
(`chronos-walk-test-tick<N>.json`). While recording, a **Live 3D & 2D Walk-Test Breadcrumb Trail** color-codes each walked point by live SNR/RSSI quality on both the 3D scene and the 2D floorplan (with **2D `ΔCov` parity** on the top-down view), and clears immediately on Clear.

**Live RF Link-Budget Breakdown** (Controls rail, `#link-budget-grid`): TX power → FSPL → Excess/wall loss → RSSI → Noise floor → SNR → Fade margin, and the `W` Walk-Test shortcut starts/stops recording.

**10 Guided RF Labs** (`[data-lab-menu]` → `[data-lab-popover]` and `⌘K`): guided
experiments including `mmwave-28` (28 GHz multi-band carrier), `urban-canyon`,
`warehouse-metal`, `amc-orbit` (Auto (AMC) live MCS stepping), and
`multi-ap-survey` (multi-AP site-survey best-server coverage). Picking a lab
shows its banner.

**Exports**: PNG snapshot, JSON scene copy, and Markdown Report Export
(`[data-action="export-report"]`).

**Config file round-trip** (v1.2.0, Share rail): **Download .txt**
(`#download-config-btn`) saves `chronos-config.txt` (plain-text `key=value`
lines including `scenario=`); **Load .txt** imports it back through the same
config parser.

**Keyboard shortcuts** (`?` opens the shortcut sheet, `Esc` closes dialogs):

| Key | Action |
| --- | --- |
| `⌘K` / `Ctrl+K` | Command palette |
| `?` | Shortcut sheet |
| `Space` | Play / Pause |
| `S` | Step |
| `R` | Reset |
| `H` | Toggle RF Heatmap |
| `W` | Toggle Walk-Test Recording |
| `T` | Freeze / Unfreeze telemetry trace |
| `1` / `2` / `3` | Perspective / Top / Isometric camera |
| `F` | 3D First Fresnel Zone toggle (camera Fit is now only via the view button) |
| `A` | 3D Antenna Radiation Lobes toggle |
| `M` | 3D RF Tape Measure toggle (FSPL + Fresnel r₁; `Esc` on the focused 3D canvas clears) |
| `Shift`+Drag | Z-elevation (change TX/RX Z height in 3D) |
| `⌘Z` / `Ctrl+Z` | Undo |
| `⌘⇧Z` / `Ctrl+Shift+Z` / `Ctrl+Y` | Redo |

The table describes shortcuts where the associated control is available. The
[local Studio guide](docs/STUDIO.md#work-without-a-pointer) has keyboard
alternatives in the private bench.

End-to-end studio check (scenarios, controls, and viewports):

[Install the pinned browser and start a local verification endpoint](qa/browser/README.md).
Then run:

```bash
node scripts/e2e_studio.mjs [url] [outDir]
```

Defaults to `http://127.0.0.1:4000/`; pass an `outDir` to save
`e2e_desktop.png`, `e2e_tablet.png`, and `e2e_mobile.png` screenshots. Exits
non-zero on any console error, page exception, or failed assertion. (72 assertions in v3.2.0, including `walktest.export-json`, `desktop.no-stage-clip`, `controls.link-budget-breakdown`, `rail.multi-ap-summary`, `rail.ray-highlight`, `three.baseline-cov-delta`, `three.handoff-boundary`, `scene.wall-selection-sync`, `rf.channel-bandwidth`, `rf.cable-loss-and-copy`, `rf.noise-figure-and-focus`, and `topbar.report-multipath`.) v2.5.0 adds **Live Spatial Coverage % Delta (`ΔCov`) on Pin Baseline**: pinning a baseline from the Controls rail shows the live coverage change (`+x.x%`) in the 3D heat legend until cleared. v2.6.0 adds the Walk-Test **JSON** export (`chronos-walk-test-tick<N>.json`, guarded by `walktest.export-json`) and **2D `ΔCov` parity** between the 3D and top-down heatmaps. v2.7.0 adds the **Multi-AP RF Handoff / Roaming Boundary Overlay** on both 3D & 2D heatmaps when 2+ APs are active, guarded by `three.handoff-boundary`. v2.8.0 adds **Bidirectional Wall Selection Sync (3D/2D ↔ Inspector)**, guarded by `scene.wall-selection-sync`. v2.9.0 adds the **Channel Bandwidth Selector (20–400 MHz Wi-Fi / 5G NR presets)**, guarded by `rf.channel-bandwidth`. v3.0.0 adds the **Interactive Cable / Feeder Loss Slider (0–15 dB)** and **1-Click Copy Link Budget Markdown**, guarded by `rf.cable-loss-and-copy`. v3.1.0 adds explicit `tx / refl` wall loss badges on 3D & 2D canvases and multipath `RMS Delay Spread (στ)` + `Coherence Bandwidth (Bc)` in exported Markdown RF Reports, guarded by `topbar.report-multipath`. v3.2.0 adds the **Interactive Receiver Noise Figure (`NF`) Slider** and **3D Node Quick-Focus**, guarded by `rf.noise-figure-and-focus`.

## JSON API

`POST /api/simulate` runs a built-in scenario headlessly and returns its
metrics and a DSP snapshot. Parameters come from the JSON body only — query
strings are rejected on mutating `/api/*` requests, and top-level fields
starting with `_` are reserved (this closes Phoenix's `_method`/`_format`
overrides). The body must be `application/json` and at most 1 MB.

| Field | Type | Range | Default |
| --- | --- | --- | --- |
| `tick` | integer | 0–1,000,000 | required |
| `scenario` | string | `orbit`, `open_field`, `statistical_tdl` | `orbit` |
| `seed` | integer | 0–4,294,967,295 | `1` |
| `sample_rate` | number | 1,000–100,000,000 | `48000` |
| `noise_power` | number | 0–1 | `0.01` |
| `tx_power` | integer | 0–30 dBm | `10` |
| `link_budget` | string | `normalized`, `physical`, `absolute` | `absolute` |
| `tx_gain_dbi` | number | -10–30 dBi | `0` |
| `rx_gain_dbi` | number | -10–30 dBi | `0` |
| `noise_figure_db` | number | 0–100 dB | `5` |
| `bandwidth_hz` | number | 1–1e12 Hz | `sample_rate` |
| `cable_loss_db` | number | 0–1000 dB | `2` |
| `delay_scale` | number | 0.1–1000 | `1.0` |

The table shows the unversioned contract. For new reruns, include
`"settings_version": 1` to match the studio's illustrative settings and get
the effective inputs with units. See [run settings and compatibility](docs/design/run-settings.md)
for defaults, carrier presets, modulation, models, and the CSV and streaming forms.
`Chronos.RunState` owns the default seed; versioned renders derive the same
noise realization from the base seed and selected tick.

`delay_scale` applies only to `statistical_tdl` (it is rejected for the
geometric scenarios). It multiplies the M.1225 profile's excess tap delays and
is **illustrative time scaling - not a calibration**: it does not claim the
profile was measured at the scaled bandwidth. `sample_rate` is a render
option from 1 kHz to 100 MHz (default 48 kHz); see [Sample rate](#sample-rate).

```bash
curl -s localhost:4000/api/simulate \
  -H 'content-type: application/json' \
  -d '{"tick": 10, "scenario": "orbit", "seed": 7}'
```

The response is `{tick, time_s, metrics, dsp}`: `metrics` carries `ber`,
`path_count`, `received_power`, `rx_id`, `link_budget_mode`, `fspl_db`,
`tx_gain_dbi`, `rx_gain_dbi`, and `bandwidth_hz`; in `absolute` mode it
also carries `received_power_dbm`, `noise_power_dbm`, `snr_db`,
`shadow_loss_db` (excess loss on the strongest path beyond free-space
loss), and the per-path lists `path_received_power_dbm` / `path_snr_db`;
`dsp` carries `constellation`
(128 `[re, im]` pairs), `waveform` (128 real samples), and `spectrum` (64
magnitudes). Errors use a uniform `{"error": message}` JSON shape for 400,
404, 406, and 413; browsers that send `Accept: text/html` still receive HTML
error pages. `/api/*` is rate limited per client IP and globally: over-budget
requests get `429` with `{"error":"rate limited"}` and a `Retry-After` header
(see [API hardening](docs/design/api-hardening.md)). There is no
authentication.

### WebSocket streaming

Non-LiveView clients can stream frames over
`ws://<host>/api/socket/websocket`, one `Chronos.SimServer` session per
connection:

```json
{"op": "subscribe", "scenario": "orbit", "tick_ms": 100}
```

`scenario` (default `orbit`), `tick_ms` (20–2000, default 100), `seed`
(0–4,294,967,295), `sample_rate`, `noise_power`, and `tx_power` are optional.

The socket replies `{"type":"subscribed",...}`, then one
`{"type":"frame", ...}` per tick (the same frame as the dashboard, with a
`type` discriminator). `{"op":"stop"}` ends the session, `{"op":"ping"}`
answers `{"type":"pong"}`, malformed messages get
`{"type":"error","code":...,"message":...}`, and a dead session pushes
`{"type":"closed"}` before the socket closes. The full contract, validation
rules, and backpressure policy are in
[docs/design/api-hardening.md](docs/design/api-hardening.md).

## Link budget

The link budget has three modes, selected by `:link_budget` (channel opt),
`link_budget` (JSON body), or the dashboard select:

- `normalized` (default) keeps the historical free-space amplitude `1/d`,
  unit gain at one metre, so existing scenes and goldens are bit-identical.
- `physical` uses the Friis amplitude
  `(λ / (4πd)) * sqrt(Gt * Gr)`, where `Gt = 10^(tx_gain_dbi / 10)` and
  `Gr = 10^(rx_gain_dbi / 10)`. `:tx_gain_dbi` and `:rx_gain_dbi` default to
  `0` and may be negative; the dashboard sliders and the JSON API accept
  `-10..30` dBi (0.5 dBi steps in the UI). The sliders are disabled in
  `normalized` mode, where the gains have no effect; their values are kept
  across mode switches, reset, and scenario changes.
- `absolute` uses the same Friis spreading as `physical` and adds the
  dBm readout: received power, thermal noise, and SNR (below).

Transmit power stays the existing amplitude factor `10^((P - 10) / 20)`, so
power and antenna terms compose multiplicatively. Free-space path loss is
`FSPL = 20 log10(4πd / λ)` at 2.4 GHz: 40.0520 / 46.0726 / 60.0520 / 80.0520 dB
at 1 / 2 / 10 / 100 m (+6.0206 dB per distance doubling). The textbook link
`Pt = 20 dBm`, `Gt = Gr = 0 dBi`, `d = 10 m` gives `Pr = -40.0520 dBm`. These
are analytic checks, not measurement calibration, and the normalized default
is not an absolute-power reference.

### What the link measurements mean

The studio's Link Budget and JSON `metrics.radio` show four different powers:

| Quantity | What it measures |
| --- | --- |
| Path power sum | Add the individual path powers without phase or overlap. The absolute result matches the legacy `metrics.received_power_dbm`. |
| Expected clean signal | Average the expected clean power over the rendered block. Contributions from the same input symbol add as complex values before squaring. Contributions from different independent input symbols add in power. |
| Observed RX block | Mean squared magnitude of the actual rendered samples, before equalization and with the selected noise draw. Legacy `metrics.received_power` carries this power in the linear sample domain. |
| Expected noise | The noise power the renderer is told to add. It is a model input, not a noisy-sample measurement. |

Auto compares the expected clean signal with the expected noise. The
selection uses `>= 10.0 dB` for QPSK, `>= 16.5 dB` for 16-QAM, and
`>= 22.5 dB` for 64-QAM. Below those levels it picks BPSK. The selection
SNR is unavailable when there is no signal or no noise: `snr_state` explains
why and Auto picks BPSK or 64-QAM respectively. This demo does not predict
a particular BER or promise a usable link. Fixed modulation still reports the
estimated SNR, but does not report an Auto selection SNR.

The versioned JSON response reports the propagation version, the engine that
rendered the block, and the selected receiver's ordered `metrics.dsp_path_set`.
These are packed render inputs, not the separately capped paths in the scene.
See [path attribution in headless exports](docs/HEADLESS.md#which-paths-produced-the-samples)
for the exact fields and what a path cap can and cannot count.

The estimate assumes independent, zero-mean symbols with unit average power,
not the particular demo payload. It averages all 128 output samples over
`128 / sample_rate` seconds, including startup before an echo arrives. It
uses the renderer's linear fractional delay, path phase, Doppler, and zero
input outside the block. It does not simulate pulse shaping or a continuous
transmission before the selected block. Absolute mode uses cable loss in the
clean estimate and thermal noise plus receiver noise figure in the denominator.
The other modes use relative linear power and the configured noise. They do
not report dBm for these measurements. A zero absolute power has no finite
dBm value and is serialized as null.

For a stationary 10 m path at 2.4 GHz with 0 dBm TX power, no antenna gain,
20 MHz bandwidth, 5 dB NF and 48 kHz sampling, the independent Friis path
power is about −60.0520 dBm and the modelled noise is −95.9897 dBm. Startup
and interpolation put the 128-sample estimate about 0.048 dB below Friis.
Auto therefore uses about 35.89 dB (64-QAM); adding 15 dB of cable loss
leaves about 20.89 dB (16-QAM). See
[`test/chronos/link_measurement_test.exs`](test/chronos/link_measurement_test.exs)
for this check and independent impulse, phase, and delay checks. Set
`CHRONOS_REQUIRE_NATIVE_TEST=1` to require the tests to run both DSP engines.

### Absolute power

`absolute` mode (`:link_budget` equals `:absolute`) keeps the Friis path
amplitude and reports a dBm budget:

- Received power per path: `Pr = Pt + Gt + Gr - FSPL - cable_loss`
  (plus the path's own material/diffraction loss, which is already in its
  amplitude gain). `received_power_dbm` is the aggregate: each path power is
  converted to mW, summed, and converted back to dBm, so two equal paths are
  `+3.0103 dB` above one.
- Thermal noise: `N = -174 dBm/Hz + 10 log10(B_hz) + NF`, using the
  room-temperature (290 K) noise floor.
- Legacy SNR: `Pr - N`, per path (`path_snr_db`) and for the path-power sum (`snr_db`). Neither field drives Auto.
- Shadow loss: `shadow_loss_db` is the strongest path's excess loss beyond
  the free-space reference (`Pr` at that path's geometric length), clamped
  at `>= 0.0` dB; `nil` when there are no paths. `bandwidth_hz` carries the
  effective noise bandwidth used for `N`.

The options are `:noise_figure_db` (default `5`, range `0..100`),
`:bandwidth_hz` (default: `:sample_rate`, range `1..1e12`), and
`:cable_loss_db` (default `2`, range `0..1000`), all validated finite. The
JSON API accepts `noise_figure_db`, `bandwidth_hz`, and `cable_loss_db`
alongside `link_budget: "absolute"`, and the metrics appear in the API
response and the dashboard readout. With `B = 20 MHz` and `NF = 5 dB` the
noise power is `-95.9897 dBm` (~`-96 dBm`).

The defaults follow the ITU-R M.1225 Table 6 template (receiver noise figure
5 dB, indoor antenna gains 2 dBi, cable loss 2 dB) and are **illustrative, not
calibration**: the template is a starting point for indoor profiles, not a
measured claim about this model. Chronos keeps the antenna-gain defaults at
0 dBi for backward compatibility; the 2 dBi template value is documented
here rather than silently applied.

## Sample rate

`sample_rate` is a render option shared by the channel/DSP calls, the JSON API,
the CSV export query strings, and the dashboard select: a finite number from
1 kHz to 100 MHz, default 48 kHz (`Chronos.SampleRate`). The sample period is
`T_s = 1 / sample_rate`.

- At 48 kHz `T_s` is 20.8 µs, far longer than any indoor excess delay (the
  largest M.1225 tap is 2510 ns), so every path lands on the same sample and
  the geometric channel is flat. That is physically correct, not a bug.
- At 10 MHz (`T_s = 100 ns`) the delays become comparable to the sample
  period, and at 100 MHz (`T_s = 10 ns`) they resolve into distinct taps:
  Indoor A bins to 0, 5, 11, 17, 29, 31. The same seed and world therefore
  show selectivity at high rate and none at 48 kHz.
- The cost is honest: a fixed-length block covers a shorter time span at a
  higher rate, and rendering the same span costs proportionally more samples.
  The NIF is the hot path. The range is a demonstration limit, not a
  calibration claim. Path delays are packed as `f64`, so 10 ns tap spacing
  survives the DSP wire format.

## CSV export

Three read-only, CSV-only endpoints (`Accept: text/csv`) export simulation
results. Parameters come from the query string; errors use the same
`{"error": message}` JSON shape as the JSON API, and a JSON `Accept` header
returns 406. There is no authentication; the `/api/*` rate limits described
above also apply to these export endpoints.

| Endpoint | Returns | Key parameters |
| --- | --- | --- |
| `GET /api/export/metrics` | one metrics row | `ticks` 0–100000 (default 0), `seed`, `scenario`, `tx_power`, `sample_rate`, `link_budget`, `tx_gain_dbi`, `rx_gain_dbi`, `version` |
| `GET /api/export/history` | one row per sampled tick | `from`/`to` 0–100000 (defaults 0/100), `step` ≥ 1 (default 1), ≤ 1000 rows, `seed`, `scenario`, `tx_power`, `sample_rate`, `link_budget`, `tx_gain_dbi`, `rx_gain_dbi`, `version` |
| `GET /api/export/samples` | first receiver's complex samples | `ticks`, `seed`, `scenario`, `limit` 1–512 (default 128), `tx_power`, `sample_rate`, `link_budget`, `tx_gain_dbi`, `rx_gain_dbi` |

`scenario` is `orbit` (default), `open_field`, or `statistical_tdl`; `seed` is
0–4294967295; `tx_power` is an integer 0–30 dBm (default 10) that scales the
rendered signal power while the noise floor stays unchanged; `sample_rate` is
1000–100000000 Hz (default 48000), so high-rate exports resolve tap delays.
The optional `delay_scale` applies to statistical models. Each tick advances
the scenario by 0.1 s.
History steps the world incrementally from `from`, so its cost is bounded by
`to` rather than re-simulating from zero per row.

Metrics and history CSV share a versioned column contract, selected by the
`version` query parameter:

| `version` | Columns |
| --- | --- |
| `3` (default) | the version 2 columns followed by `rx_power_dbm,noise_power_dbm,snr_db` |
| `1` | `tick,time_s,rx_id,path_count,received_power,ber` |
| `2` | the version 1 columns followed by `link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi` |

Omitting `version` is the same as `version=3`. Version 1 (`version=1`) keeps the
legacy columns byte-identically, and version 2 (`version=2`) appends the
link-budget readout that `Chronos.SimFrame.metrics/2` reports for the same
request (the active mode, the free-space path loss at the first
transmitter-receiver separation, and the antenna gains in dBi) after the
legacy columns, so a v2 consumer can still read the v1 prefix positionally.
Version 3 (the default) appends the absolute-mode dBm fields
`rx_power_dbm,noise_power_dbm,snr_db` after the version 2 columns. Any other
`version` value returns 400. Samples CSV columns are always `index,re,im`.

```bash
curl -s 'localhost:4000/api/export/history?from=0&to=50&step=5&scenario=orbit' \
  -H 'accept: text/csv'
```

Add `settings_version=1` for new CSV reruns using the same resolved inputs
and samples as the studio and JSON. Keep `X-Chronos-Settings` with the CSV if
you need the effective settings. Unversioned requests keep their historical
behavior. Edited-world portable replay remains a follow-up.

## Offline project replay

Use the bundled `bin/chronos-run` to replay a portable project and export
JSON, metrics CSV, complex samples, or a Markdown report without starting a
browser. See the [offline command guide](docs/HEADLESS.md) for the wall
example, formats and exit statuses.

The [local project store](docs/LOCAL_PROJECTS.md) provides named manual saves,
private autosaves, and recovery as a copy in the authenticated desktop Studio.
The [RF Experiment bench](docs/LOCAL_PROJECTS.md#capture-a-portable-rf-experiment)
captures raw or timing-aligned reception with independent or synchronized
sources without changing the raw stage preview.

## Named scenes

`GET/POST/DELETE /api/scenes` stores named scenes as JSON files (one per scene)
for the showcase. `POST` parameters come from the JSON body; the endpoint-wide
`/api/*` rules reject query strings on writes and reserved `_`-prefixed fields.
Errors use the uniform `{"error": code}` JSON shape (`invalid_name`,
`invalid_scene`, `name_taken`, `not_found`, `storage_error`).

Storage is capped and **ephemeral by design** (ADR 0001): at most 100 scenes,
10 MiB total, 64 KiB per scene, 1 KiB descriptions, 256 vertices per wall;
writing beyond a cap evicts the oldest scenes (oldest first, by modification
time). The default directory
lives inside the release, so scenes are lost on redeploy unless `SCENE_DIR`
points at a persistent volume. Any visitor may delete any scene (single-tenant
showcase, no ownership). See [DEPLOYMENT.md](docs/DEPLOYMENT.md).

```bash
curl -s localhost:4000/api/scenes -H 'content-type: application/json' \
  -d '{"name":"my_scene","nodes":[{"id":"tx1","type":"tx","pos":[0,0,0],"vel":[0,0,0]}],"walls":[]}'
```

## Tests and checks

```bash
MIX_ENV=test mix coveralls                # Elixir suite + coverage gate (>= 80%)
(cd native/chronos_dsp && cargo test)     # Rust unit tests
bin/test                                  # both of the above

mix format --check-formatted
(cd native/chronos_dsp && cargo fmt --check)
(cd native/chronos_dsp && cargo clippy --all-targets --all-features -- -D warnings)

bin/profile                               # throughput profile script
bin/smoke --local                         # release smoke test (no docker)
```

The Elixir suite includes StreamData property tests; the Rust crate has 8 unit
tests. The Elixir suite includes channel/scenario geometry, the
material catalogue and multi-bounce/diffraction/transmission models, uniform
option validation, DSP reference and NIF parity, packing, modem, scene bounds,
frame/server/supervisor behavior, LiveView controls, the headless JSON API, CSV
export (metrics/history/samples), the capped named-scene store, and their
uniform error shapes, and health endpoints. Property tests cover packing
round-trips and binary-decoder fuzzing, geometry invariants, scene bounds, and
channel-option validation. Coverage is gated at 80% via ExCoveralls
(`coveralls.json`), enforced in CI and `bin/test`. The release smoke test
(`bin/smoke`) boots a fresh build and verifies NIF-loaded readiness, the
dashboard HTML, and static assets; the release workflow runs it against the
pushed image before creating the GitHub Release. See
[docs/OPERATIONS.md](docs/OPERATIONS.md).

Telemetry: render timing (`chronos.sim.render`), session lifecycle
(`chronos.session`), and `/api/*` request metrics (`chronos.api.request`) are
emitted as `:telemetry` events and logged through the stdlib Logger with
structured metadata (no JSON-formatter dependency). See the Telemetry section
in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Docker

The release image is a multi-stage build: Rust compiles the NIF, Elixir builds
the release, and the runtime image contains only the release plus the native
artifact. The container listens on `PORT` (default `4000`).

```bash
docker build -t chronos-dsp .

docker run --rm -p 4000:4000 \
  -e SECRET_KEY_BASE="$(openssl rand -base64 48)" \
  -e PHX_HOST=localhost \
  -e FORCE_SSL=false \
  chronos-dsp
```

`SECRET_KEY_BASE` must be at least 64 bytes and is the only required secret;
the signing salts are derived from it when unset. Production defaults to
forced SSL with HSTS (`FORCE_SSL=true`), so put a real deployment behind a
TLS-terminating proxy. `/healthz` and `/readyz` are excluded from the redirect,
which keeps container and platform probes working. Full instructions, Compose,
Fly.io, Render, environment variables, and troubleshooting are in
[docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

Published images: `ghcr.io/leelanshkharbanda/chronos-dsp:<tag>` and `:latest`.

## Environment variables

Production (`MIX_ENV=prod`) reads these at boot in `config/runtime.exs`.

| Variable | Required | Default | Purpose |
| --- | --- | --- | --- |
| `SECRET_KEY_BASE` | yes (prod) | — | Phoenix endpoint secret, minimum 64 bytes. Boot fails if missing or shorter. |
| `LIVEVIEW_SIGNING_SALT` | no | derived from `SECRET_KEY_BASE` | LiveView token signing salt. Set explicitly to rotate it independently. |
| `SESSION_SIGNING_SALT` | no | derived from `SECRET_KEY_BASE` | Cookie session signing salt. |
| `CHECK_ORIGIN` | no | derived from `PHX_HOST`/scheme/port | Comma-separated browser origins allowed for LiveView/WebSocket. Malformed entries are ignored. |
| `CLIENT_IP_SOURCE` | no | `none` | Trust forwarded client-IP headers behind a proxy: `fly` (`Fly-Client-IP`) or `render` (`X-Forwarded-For`). Leave unset when directly exposed. |
| `CLIENT_IP_HEADERS` | no | from `CLIENT_IP_SOURCE` | Comma-separated header override, e.g. `cf-connecting-ip` on Render. |
| `CLIENT_IP_PROXIES` | no | — | Comma-separated trusted proxy CIDRs for right-to-left `X-Forwarded-For` parsing. |
| `PHX_HOST` | no | `localhost` | Public host for URL generation. Accepts a bare host or URL. |
| `PORT` | no | `4000` | HTTP listen port. |
| `PHX_SERVER` | no | `true` in prod | Set `false`/`0` to skip starting the endpoint (release tasks). |
| `FORCE_SSL` | no | `true` in prod | Forces HTTPS/HSTS. Set `false` for plain-HTTP local containers. |
| `PHX_SCHEME` | no | `https` when `FORCE_SSL`, else `http` | Used when `FORCE_SSL` is unset. |
| `PHX_URL_PORT` | no | `443` when forced SSL, else `PORT` | Public URL port (not the listen port). |
| `RUNTIME_ENV` | no | `prod` | Label returned by the health endpoints. |
| `LOG_LEVEL` | no | `info` | `debug`, `info`, `notice`, `warning`, `error`, or `critical`. |
| `SCENE_DIR` | no | `priv/scenes` inside the release | Named-scene store directory. Ephemeral by default (ADR 0001); point at a persistent volume to survive redeploys. See [Named scenes](#named-scenes). |
| `ERLANG_ROOT` | no | Erlang root | Base for Rustler include/lib paths at build time. |
| `ERL_EI_INCLUDE_DIR` | no | `$ERLANG_ROOT/usr/include` | Override Rustler `erl_nif.h` include path. |
| `ERL_EI_LIBDIR` | no | `$ERLANG_ROOT/usr/lib` | Override Rustler link path. |

In dev/test the endpoint uses `http://127.0.0.1:4000` (test: `4001`), does not
force SSL, and does not require secrets.

## Scenarios

| Id | Name | What it exercises |
| --- | --- | --- |
| `orbit` (default) | Orbit + corner walls | Receiver circles a transmitter in front of two walls; LOS, reflections, path loss, and Doppler all change each tick. |
| `open_field` | Open field | Same orbit without walls; clean line-of-sight baseline. |
| `statistical_tdl` | Statistical TDL (Indoor A) | Same orbit with the ITU-R M.1225 Indoor A statistical TDL channel instead of geometric multipath; the delay-scale input stretches the profile's excess delays for demonstration. Illustrative time scaling - not a calibration. |

## Project layout

```text
lib/chronos/              channel + path models, material catalogue, geometry,
                          world, scenarios, DSP, packing, modem, metrics,
                          export, scene store, scene projection, frames,
                          supervision, telemetry logging
lib/chronos_web/          endpoint, router, health controller, API controllers
                          (simulate/export/scenes), LiveView, layout,
                          API telemetry plug
native/chronos_dsp/       Rust crate (rustler NIF, 8 unit tests)
priv/static/              app.js (LiveView hooks), app.css, vendored ECharts
config/                   compile-time and runtime configuration
test/                     ExUnit suites for channel, DSP, geometry, modem,
                          packing, scene, frames, server, LiveView, health,
                          telemetry, JSON API, CSV export, scene store, plus
                          StreamData property tests
docs/                     architecture, deployment, operations, security,
                          ADRs, agent docs, plans
bin/                      setup, test, smoke, profile helpers
```

## Contributing

Setup, checks, and PR expectations live in [CONTRIBUTING.md](CONTRIBUTING.md).
Issues use the bug/feature forms under `.github/ISSUE_TEMPLATE/`; the triage
vocabulary is in [docs/agents/triage-labels.md](docs/agents/triage-labels.md)
and tracker conventions in
[docs/agents/issue-tracker.md](docs/agents/issue-tracker.md). Domain language
is fixed by [GLOSSARY.md](GLOSSARY.md).

## License

MIT. See [LICENSE](LICENSE).
