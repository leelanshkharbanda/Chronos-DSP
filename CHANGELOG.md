# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Opt-in timing alignment for synchronized transmitters. One common training
  packet adds coherently over the retained paths. The RF bench and offline
  replay retain raw I/Q when cancellation prevents a lock, without reporting
  BER or corrected payload samples.

- Versioned run settings record the selected tick, models, radio values and
  units. JSON, CSV and WebSocket reruns can opt into the same illustrative
  defaults as the studio without changing the results of older requests.
- Versioned local experiment files with a baseline, variants, exact motion
  checkpoints, and observed results. Includes an Open field wall example and
  a project API for replay without the named-scene store.
- Private local project storage with names, notes, manual-save backups, and
  autosave recovery as a copy. No changes to the public demo scene store.
- Bundled offline `chronos-run` replays portable checkpoints and exports
  versioned JSON, metrics and raw samples CSV, and Markdown.
- Versioned observations identify the ordered DSP paths and their exact input
  coefficients separately from the scene paths, with per-receiver caps and
  explicit unknown omissions.

- Local sweeps replay saved trained-receiver and cochannel policies in Studio
  and the CLI. Configured rows retain raw I/Q, synchronization outcomes,
  fixed serving-source identity, scored bits, and separate SNR/SINR without
  changing existing legacy checkpoint identities.

### Changed

- Browser verification uses a checked-in Playwright lockfile and a documented
  Chromium bootstrap instead of requiring the untracked UI oracle.

### Fixed

- Paused wall and radio edits now keep the displayed tick and noise realization.
  Pin retains that frame, Undo restores the prior geometry at the selected tick,
  and Step advances once without changing the WebSocket stream's tick 0 start.

## [3.2.0] - 2026-12-10

### Added

- **Interactive Receiver Noise Figure (`NF`, `0–100 dB`) Slider** (`SimFrame`, `SimServer.set_noise_figure_db/2`, `SimLive` `"noise_figure_db"`, `Advanced RF` `#noise-figure-slider`, Markdown Link Budget & RF Report): live receiver noise-figure tuning in `Absolute` mode (disabled with an inline `Absolute mode only` hint in `Physical`/`Normalized` modes) that updates the $kTB + \mathrm{NF}$ thermal noise floor and SNR in real time and round-trips through URL share & `.txt` config.
- **3D Node Quick-Focus** (`Scene & Walls` `[data-focus-node]` buttons, `⌘K` `Focus TX1 in 3D` / `Focus RX1 in 3D`, `ThreeScene.focusNodeById/1`): switches to 3D view if needed, defers safely until the 3D camera/frame are ready, frames the target TX/RX node cleanly, and exposes `window.__chronosFocusedNode` (cleared on camera presets).
- Expanded ExUnit suite to **934 tests/properties** (zero warnings) and `scripts/e2e_studio.mjs` to **72 end-to-end assertions** (`rf.noise-figure-and-focus` verifying live `+30 dB` SNR shift on `NF 40 → 10 dB` and 3D node focus on `rx1`).

## [3.1.0] - 2026-12-10

### Added

- **Explicit `tx / refl` Wall Loss Badges in 3D & 2D** (`priv/static/js/three_scene.js`, `priv/static/js/sim_canvas.js`): wall badges now show both through-wall penetration loss and reflection loss side by side (e.g., `metal · 40 dB tx / 0.5 dB refl · 4m`), eliminating ambiguity on reflective metal/concrete surfaces.
- **Responsive Badge Bounds & Overlap Avoidance**: 2D badges measure text width and clamp/wrap inside narrow canvases so neither losses nor wall height clip; 3D `resolveLabelOverlaps()` uses actual measured `offsetWidth`/`offsetHeight` bounding boxes instead of a fixed 110 px threshold.
- **Multipath Summary Rows in Markdown RF Report** (`priv/static/app.js`): exports power-weighted `RMS Delay Spread (στ)` (preserving sub-picosecond spreads in `ps` precision) and `Coherence Bandwidth (Bc = 0.2 / στ)` in `GHz`/`MHz`/`kHz`/`Hz`, distinguishing `N/A (no paths)` on empty scenes from `Flat (zero delay spread)` on single-path channels.
- Expanded `scripts/e2e_studio.mjs` to **71 end-to-end assertions** (`topbar.report-multipath` verifying exported multipath rows).

## [3.0.0] - 2026-12-10

### Added

- **Interactive Cable / Feeder Loss Slider (`0–15 dB`, dynamic max for imported URLs)** (`SimServer.set_cable_loss_db/2`, `SimLive` `"cable_loss_db"` with `replace: true` history preservation, `Advanced RF` `#cable-loss-slider`): completes 100% interactive control of the full Friis RF front-end link budget (`TX Power`, `TX Gain`, `RX Gain`, `Cable Loss`, `Carrier Frequency`, `Channel Bandwidth`, `Modulation / AMC`, `Noise Floor`).
- **1-Click Copy Link Budget Markdown** (`[data-action="copy-link-budget"]` in `Link Budget` header): copies a complete, reconciled Friis Markdown link-budget table (`TX Power`, `TX Gain`, `RX Gain`, `Cable Loss`, `FSPL`, `Excess / wall loss`, `RX Power`, `Noise Floor`, `Link SNR`, `Required SNR`, `Fade Margin`) to the clipboard without collapsing the panel.
- Expanded ExUnit suite to **933 tests/properties** (zero warnings) and `scripts/e2e_studio.mjs` to **70 end-to-end assertions** (`rf.cable-loss-and-copy` verifying live `cable_loss_db` updates and exact clipboard Markdown payload).

## [2.9.0] - 2026-12-10

### Added

- **Channel Bandwidth Selector (20–400 MHz Wi-Fi / 5G NR)** (`SimServer.set_bandwidth_hz/2`, `SimLive` `"bandwidth_hz"`, `Advanced RF` `#bandwidth-select`, `⌘K`, Markdown RF Report): live channel bandwidth switching (`20 MHz`, `40 MHz`, `80 MHz`, `100 MHz`, `160 MHz`, `400 MHz`, plus custom URL-loaded bandwidths in Hz/kHz/MHz) that dynamically updates $kTB$ thermal noise floor and Shannon-Hartley capacity (Mbps) in real time, round-trips through URL share & `.txt` config, and exports unit-precise bandwidth in the Markdown RF Report.
- Expanded ExUnit suite to **932 tests/properties** and `scripts/e2e_studio.mjs` to **69 end-to-end assertions** (`rf.channel-bandwidth` verifying live Shannon-Hartley scaling from `100 MHz → 20 MHz`).

## [2.8.0] - 2026-12-10

### Added

- **Bidirectional Wall Selection Sync (3D/2D ↔ Inspector)** (`lib/chronos_web/live/sim_components.ex`, `priv/static/app.js`, `priv/static/app.css`, `priv/static/js/three_scene.js`, `priv/static/js/sim_canvas.js`): clicking a wall in 3D or 2D opens `Scene & Walls`, highlights its `#wall-card-<id>`, and scrolls it into view; clicking or keyboard-activating a wall card's semantic `[data-select-wall]` button highlights that wall in both 3D and 2D (preserving `.is-selected` and `aria-pressed` across LiveView validation patches, emitting once per completed 2D click, guarding against `"null"` IDs, and clearing cleanly on `Esc`).
- Expanded `scripts/e2e_studio.mjs` to **68 end-to-end assertions** (`scene.wall-selection-sync` verifying inspector, 3D, and 2D selection state and `Escape` clearing).

## [2.7.0] - 2026-12-10

### Added

- **Real-Time Multi-AP RF Handoff / Roaming Boundary Overlay** (`priv/static/js/three_heatmap.js`, `priv/static/js/sim_canvas.js`): tracks the winning best-server transmitter across every cell of the 64×64 floor grid in RSSI, SNR, and Shadow Loss modes whenever 2+ APs are active, rendering crisp wall-aware roaming boundaries directly into both the 3D `DataTexture` and 2D heatmap canvas using generated palette tokens (`THREE_PALETTE.rx` / `COLORS.rx`) with zero extra WebGL draw calls; publishes `document.documentElement.dataset.chronosHandoffCells` from the active visible view (including cached 2D redraws).
- Expanded `scripts/e2e_studio.mjs` to **67 end-to-end assertions** (`three.handoff-boundary` verifying exact 3D + 2D parity: `0 → 97 (3D) / 97 (2D) → 0`).

## [2.6.0] - 2026-12-10

### Added

- **2D Spatial Coverage % Delta Parity (`SimCanvas`)**: aligned `SimCanvas.buildHeatmap` to the exact same 64×64 endpoint grid and sampled `boundsKey` as 3D `three_heatmap.js` so switching views on an unchanged frame reports identical coverage % (`0.0%` delta), displays live `ΔCov` on the 2D legend, and ensures only the active visible view publishes `__chronosCoverageState`.
- **Walk-Test Structured JSON Export** (`lib/chronos_web/live/sim_components.ex`, `priv/static/app.js`): added a `JSON` export button (`[data-walk-action="export-json"]`) downloading `chronos-walk-test-tick<N>.json` with per-sample `carrier_freq_hz` and `scenario` metadata, summary statistics (omitting invalid RSSI aggregates for mixed-unit buffers), and full recorded sample arrays.
- Expanded ExUnit suite to **931 tests/properties** and `scripts/e2e_studio.mjs` to **66 end-to-end assertions** (`walktest.export-json` verifying live download, schema, and `Promise.all` safety).

## [2.5.0] - 2026-12-10

### Added

- **Live Spatial Coverage % Delta (`ΔCov`) on Pin Baseline** (`priv/static/js/three_heatmap.js`, `priv/static/app.js`, `priv/static/app.css`): pinning a baseline in `Controls` snapshots the active RSSI/SNR coverage %, metric, threshold tier, and survey floor bounds, displaying a live color-coded `[data-heat-cov-delta]` badge (e.g. `(+35.0%)` when adding `tx2` in Metal Warehouse) directly inside the 3D heatmap coverage readout and including metric/threshold-qualified coverage comparisons in the exported Markdown RF Report.
- Expanded `scripts/e2e_studio.mjs` to **65 end-to-end assertions** (`three.baseline-cov-delta` verifying exact `covAfter - covBefore` match `41.5% → 76.5% = +35.0%` and badge removal on `Clear baseline`).

### Fixed

- Enforced fixed-bounds (`boundsKey`) and current-frame (`frameTick`) matching so `ΔCov` never compares different survey rectangles or exports stale 3D coverage after switching to Top-down.
- Reconciled client-side baseline coverage state automatically on LiveView reconnect/rejoin and informed users via toast when pinning while the heatmap is hidden.

## [2.4.0] - 2026-12-10

### Added

- **Interactive Ray-Inspector Click/Hover-to-Highlight** (`priv/static/app.js`, `priv/static/app.css`, `priv/static/js/three_scene.js`, `priv/static/js/sim_canvas.js`): hovering or clicking any path row in `Scene & Walls` → `Ray Inspector` isolates and highlights that exact propagation ray in both 3D and 2D (dimming other rays to 18% opacity, bypassing the 3D gain gate for the explicitly selected ray, tracking path identity by `(tx_id, kind, bounces)` across live gain-sorted frames, clearing immediately on second click or `Esc`, and displaying a distinct `:focus-visible` ring for keyboard navigation).
- **10th Guided RF Lab (`multi-ap-survey`)**: pins 2.4 GHz Metal Warehouse with SNR heatmap and 3D Fresnel zones to guide users through Multi-AP site-survey coverage expansion.
- Expanded `scripts/e2e_studio.mjs` to **64 end-to-end assertions** (`rail.ray-highlight` verifying lock/unlock toggle and `multi-ap-survey` lab entry).

## [2.3.0] - 2026-12-10

### Added

- **Multi-AP Per-AP Serving Summary** (`lib/chronos/channel.ex`, `lib/chronos/sim_frame.ex`, `lib/chronos_web/live/sim_components.ex`, `priv/static/app.js`, `priv/static/app.css`): tags every propagation path with its originating `tx_id`, rendering a live per-AP serving chip strip (`[data-ap-summary]`, e.g. `tx1 · 2p★  tx2 · 2p`) inside the `Scene & Walls` Ray Inspector whenever multiple transmitters are active (highlighting the strongest serving AP and hiding automatically in single-AP scenes).
- **2D Best-Server Floor Probe Parity** (`priv/static/js/sim_canvas.js`): hovering the 2D top-down heatmap in Multi-AP scenes displays the winning best-server AP ID (`tx1`, `tx2`, …) matching the 3D floor probe, automatically refreshing on frame/undo changes under a stationary pointer and hiding when returning to single-AP mode.
- Expanded ExUnit suite to **930 tests/properties** (with zero compiler warnings across all source and test files) and `scripts/e2e_studio.mjs` to **63 end-to-end assertions** (`rail.multi-ap-summary` verifying Playwright-visible AP chips in `Scene & Walls` and hiding on removal).

### Fixed

- Resolved the remaining underscored-variable warnings in `test/chronos/sim_server_test.exs`.

## [2.2.0] - 2026-12-10

### Added

- **Live RF Link-Budget Breakdown** (`lib/chronos_web/live/sim_components.ex`, `priv/static/app.js`, `priv/static/app.css`): collapsible `Link Budget` panel (`#link-budget-grid`, `phx-update="ignore"`) in the `Controls` rail showing live TX power, FSPL, Excess/wall loss (computed against the full free-space budget including TX/RX antenna gains and cable loss), RX power (RSSI), Noise floor, Link SNR, Required SNR (with active MCS/AMC label), and Fade Margin (synced with `linkHealth()` thresholds), plus `Excess / Multipath Loss` in the exported Markdown RF Report.
- **Shortcut Sheet Sync & `W` Walk-Test Hotkey**: updated the `?` keyboard shortcut reference with `M` (3D Tape Measure), `A` (2D Draw Wall), and `W` (Toggle Walk-Test Recording), removing the conflicting `W` binding from `ThreeScene.handleStageKeyDown`.
- Expanded ExUnit suite to **929 tests/properties** and `scripts/e2e_studio.mjs` to **62 end-to-end assertions** (`controls.link-budget-breakdown`).

### Fixed

- Preserved both open and collapsed states of `[data-link-budget-panel]` across 100 ms LiveView patches in `onBeforeElUpdated`.
- Laid out `.link-budget-grid` as single-column label/value rows so long AMC modulation labels never clip at 260 px rail width.

## [2.1.0] - 2026-12-10

### Fixed

- **Desktop Stage Clipping Guard** (`priv/static/app.css`): enforced `min-width: 0; max-width: 100%;` across the stage column, scene/telemetry panels, and walk-test strip so active `Walk-Test` HUD text in `Scene & Walls` can never push the left column behind the right inspector rail.
- **3D Stage Overlay Hierarchy** (`priv/static/app.css`): tucked `.scene-3d-hud` cleanly below `.scene-3d-craft-hud` on both desktop and mobile (with `.scene-3d-heat-legend` pinned bottom-left on mobile), and widened `.scene-3d-heat-legend` with `white-space: nowrap` tabular numerals so RSSI/SNR ranges never wrap awkwardly across 3 lines.
- **Compact Overview Chart Legibility** (`priv/static/js/dsp_charts.js`): reduced Spectrum Y-axis tick density (`splitNumber: 3`), Waveform Y-axis (`splitNumber: 2`), and Constellation X/Y `tickInterval` (`-bound / 0 / +bound`) with breathing room (`grid.right: 18`) so labels never crowd or clip at 112 px height.
- **Wall Reflection Loss Clarity** (`lib/chronos_web/live/sim_components.ex`): prefixed the wall-card reflection loss readout (`auto · refl 0.5 dB`) to clearly distinguish reflection loss from the wall header's transmission loss (`40.00 dB`).
- Expanded `scripts/e2e_studio.mjs` to **61 end-to-end assertions** (`desktop.no-stage-clip` strictly verifying visible `.panel.scene-panel`, `.panel.telemetry`, `.scene-3d-craft-hud`, and non-overlapping `.scene-3d-hud` bounds).

## [2.0.0] - 2026-12-10

### Added

- **Real-Time RF Coverage Iso-Contour Boundary Overlay** (`priv/static/js/three_heatmap.js`, `priv/static/js/sim_canvas.js`): renders a crisp 4-neighbor coverage-threshold iso-contour perimeter directly inside the 3D `DataTexture` and 2D floorplan heatmap with zero extra WebGL draw calls, dynamically tracking the active coverage threshold tier (`High` / `Nominal` / `Edge`), Multi-AP additions, and wall moves; exposes `document.documentElement.dataset.chronosHeatContourCells`.
- **1-Click Undoable Architectural Floorplan Templates** (`PanelEdit.apply_template/3`, `SimLive` `"apply_template"`, `Scene & Walls`, `⌘K`): instant bounds-fitted `Room` (4 drywall walls with a 25% doorway gap), `Corridor` (parallel concrete hallway + glass partition), and `Office` (concrete core + perpendicular glass partitions) layouts with distinct template-scoped wall IDs, 1-step `⌘Z` undo restoring exact pre-edit survey bounds, and commit-gated server toasts.
- Expanded ExUnit suite to **925+ tests/properties** and `scripts/e2e_studio.mjs` to **60 end-to-end assertions** (`scene.floorplan-template`).

### Fixed

- Fixed Y-axis row sampling in `three_heatmap.js` (`row / (N - 1)` matching unflipped `DataTexture` UV orientation) so 3D heatmap shading and coverage contours align identically with 3D walls, floor probe, and the 2D floorplan.
- Preserved and restored exact pre-edit survey bounds on `undo` after `keep_bounds: true` edits (templates / Multi-AP).
- Gated `"Applied <Template> layout"` toast on a committed simulation edit so it never fires when the simulation is stopped.

## [1.9.0] - 2026-12-10

### Added

- **Live 3D & 2D Color-Coded Walk-Test Breadcrumb Trail** (`priv/static/js/three_walktrail.js`, `priv/static/js/sim_canvas.js`, `priv/static/app.js`): recording a Walk-Test now paints a real-time quality-colored RF survey trail on both the 3D scene (pre-allocated zero-allocation `LineSegments` + `Points` GPU buffers) and the 2D top-down floorplan, with unit-aware RSSI scaling (`dBm`, relative `dB`, and normalized linear power), neutral coloring when the active metric is unavailable, recording-segment breaks on Stop/Resume so unrecorded movement is never joined, RX-less scene guards, and outage-preserving bucket thinning on long walks (>300 samples).
- Expanded `scripts/e2e_studio.mjs` to **59 end-to-end assertions** (`walktest.trail` verifying live trail painting and immediate clearing in both 3D `chronosWalkTrailCount` and 2D `chronosWalkTrail2dCount`).

### Fixed

- Coalesced 2D Walk-Test trail updates with `SimCanvas.scheduleDraw()` to eliminate double synchronous paints per frame during Top-down recording.
- Sourced 3D Walk-Test fallback colors directly from generated `THREE_PALETTE` tokens instead of hand-authored constants.

## [1.8.0] - 2026-12-10

### Added

- **Multi-AP 3D First Fresnel Zones** (`priv/static/js/three_fresnel.js`): renders independent per-TX First Fresnel Zone ellipsoids (cyan/amber/red clearance coloring per link) from every active transmitter to the receiver, exposing `host.fresnelCount` and `document.documentElement.dataset.chronosFresnelCount`.
- **Best-Server AP ID in 3D Floor Probe** (`priv/static/js/three_heatmap.js`): when hovering the 3D floor heatmap in Multi-AP scenes (`txs.length > 1`), the live probe readout displays the winning best-server AP ID (`tx1`, `tx2`, …) alongside the local RSSI/SNR/shadow value, distance, and wall count.
- Expanded `scripts/e2e_studio.mjs` to **58 end-to-end assertions** (`three.multi-fresnel` verifying live `chronosFresnelCount` transitions `1 → 2 → 1` on AP add/remove).

### Fixed

- Deleted Fresnel keys from `host.materials` instead of assigning `null` in `disposeFresnel` and `syncFresnelLegacyPointers`, preventing a WebGL teardown throw during `ThreeScene.destroyed()`.
- Pruned removed-AP Fresnel geometry/materials before the hidden early return in `updateFresnel` so stale meshes are released immediately even when Fresnel is toggled off.

## [1.7.0] - 2026-12-10

### Added

- Multi-AP Site-Survey Mode (`World.remove_node/2`, `PanelEdit.add_tx/2`, `PanelEdit.remove_tx/2`, cap 4 TXs / min 1 TX): add wireless access points (`Add AP (TX)` in `Scene & Walls` or `⌘K`) with opposite-quadrant / non-overlapping placement, unbounded unused ID allocation, server-authoritative toasts, 1-step `⌘Z` undo, and best-server 3D/2D heatmap & spatial coverage % boost.
- Expanded `scripts/e2e_studio.mjs` to **57 end-to-end assertions** (`scene.add-remove-tx` proving Metal Warehouse coverage jumps from `41.5% → 76.5%` on the fixed survey floor area when adding `tx2`).

### Fixed

- Preserved fixed survey floor bounds across AP additions/removals (`SimServer.update_world/3` `keep_bounds: true`) so spatial coverage % always compares the exact same floor area.
- Switched `.node-z-grid` to a clean full-width single-column layout and added `white-space: nowrap` to `.wall-meta` so TX height inputs, `Remove` buttons, and wall geometry/loss readouts stay crisp down to 260 px rail width.

## [1.6.0] - 2026-12-10

### Added

- Adaptive Modulation & Coding (`Auto (AMC)`): automatically steps live across `BPSK`, `QPSK`, `16-QAM`, and `64-QAM` using coherent multipath SNR (including static carrier phase cancellation, safe log subtraction for tiny noise floors, and zero-path BPSK fallback), wired end-to-end across `Modem.select_amc/1`, `SimFrame`, `SimServer`, `RunState`, `ApiParams`, `#modulation-select`, `⌘K` palette, and the 9th Guided RF Lab (`Adaptive Modulation (AMC) · Live MCS Stepping` in Metal Warehouse).
- 45° Shift-Snap Architectural Wall Drawing in 2D `SimCanvas`: hold `Shift` while drawing walls to lock to exact `0° / 45° / 90° / 135°` angles with ray-clamped boundary preservation (never tilts diagonals at scene edges), live `· 45° snap` badge, and live `Shift` keydown/keyup preview updates.
- Expanded `scripts/e2e_studio.mjs` to **56 end-to-end assertions** (`dsp.modulation-amc` verifying live `AMC · BPSK` HUD + constellation badge) and updated `README.md`.

## [1.5.0] - 2026-12-10

### Added

- Multi-Modulation Engine (`BPSK`, `QPSK`, `16-QAM`, `64-QAM`): Gray-coded, unit-average-power constellations in `Chronos.Modem`, balanced full-alphabet 128-symbol QAM TX blocks, 1-tap complex ZF equalizer (AGC + carrier phase recovery) for QAM slicing in `SimFrame`, per-scheme required SNR (`7.0 / 10.0 / 16.5 / 22.5 dB`), `POST /api/simulate` validation, `RunState` URL/config round-trip (omitting default `:qpsk`), `#modulation-select` in `Advanced RF`, `⌘K` Modulation commands, dynamic Constellation crosshair targets & EVM calculation, and Markdown RF Report inclusion.
- Expanded `scripts/e2e_studio.mjs` to **55 end-to-end assertions** (`dsp.modulation-qam16` live HUD margin + constellation badge check).

### Fixed

- Fixed `.scene-3d-label.is-measure` undefined `--accent` token (`var(--cyan)`), added `scrollbar-gutter: stable` on `.side` and `All 6` chart grid, clamped restored `--chronos-rail-w` on load, and added ellipsis overflow protection on `.delta-badge` and `.stat-chip`.

## [1.4.0] - 2026-12-10

### Added

- Synced Coverage Threshold Presets (`high` = −65 dBm / 20 dB, `nominal` = −75 dBm / 10 dB, `edge` = −85 dBm / 3 dB): click the 3D heatmap coverage readout (`.scene-3d-heat-coverage`) to cycle thresholds live across both 3D and 2D heatmaps (single rebuild per change, non-interactive in Shadow Loss mode).
- Undoable `Clear all` walls action (`PanelEdit.clear_walls/1`, LiveView `clear_walls` with server-authoritative `"Walls cleared"` toast, `Scene & Walls` button, and `⌘K` Command Palette entry) so users can clear any floorplan and sketch custom rooms from scratch with 1-step `⌘Z` undo.
- 2 new Guided RF Labs (`Urban Canyon · Multipath Reflections` and `Metal Warehouse · 40 dB Shadow Cliff`, bringing total RF Labs to 8) wired into both the topbar popover and `⌘K` Command Palette.
- Expanded `scripts/e2e_studio.mjs` to **54 end-to-end assertions** (including monotonic coverage-tier verification across `high`/`nominal`/`edge`, `Clear all` + Undo, and live Metal Warehouse lab activation).

## [1.3.0] - 2026-12-10

### Added

- Two new built-in RF scenarios (`urban_canyon` with reinforced-concrete & brick street facades, and `warehouse` with 40 dB metallic racking aisles + drywall partition), wired into the Controls rail, `⌘K` Command Palette, and full ExUnit bounds/kinematics tests.
- Live Spatial RF Coverage % readout computed at zero extra loop cost inside both the 3D (`three_heatmap.js`) and 2D (`sim_canvas.js`) heatmap grids (`Cov XX.X% ≥ -75 dBm`, `Cov XX.X% ≥ 10 dB`, `Shadowed XX.X%`), with multi-TX parity across 3D and 2D.
- Expanded `scripts/e2e_studio.mjs` from 44 to **51 end-to-end assertions** (covering `urban_canyon`, `warehouse`, spatial coverage %, 3D tape measure lock & Escape clear, 2D glass brush draw + wall-meta + Undo, Share `.txt` download, and Command Palette `Measure`), plus updated `README.md`.

### Fixed

- Fixed a 2D ray-segment determinant sign bug and multi-edge double-counting in `priv/static/js/three_heatmap.js` so 3D and 2D heatmaps, floor probes, and spatial coverage % match accurately behind every wall.
- Reset 2D spatial coverage when importing transmitter-free configs, sized the 2D legend backdrop to enclose the coverage readout cleanly, and added `max-width` / `justify-content: flex-end` to `.scene-3d-craft-hud` so toolbar controls never clip.

## [1.2.0] - 2026-12-10

### Added

- Interactive 3D RF Tape Measure (`priv/static/js/three_measure.js`, `M` hotkey, `Measure` 3D toolbar button, `⌘K` palette): click two floor points to measure 3D distance `d (m)`, Free-Space Path Loss `FSPL (dB)` at the active carrier frequency, and 1st Fresnel zone radius `r₁ (m)` with live updates on carrier changes and `Escape` clear.
- 2D Draw Wall Material Brush & Live Angle Readout: select any of the 11 canonical RF materials while drawing walls on the floorplan, with live `length · angle° · Material` preview badges.
- Wall card geometry & frequency-scaled attenuation readout (`length m · loss dB`, vertex-order-independent) in the `Scene & Walls` inspector.
- 1-click `.txt` RunState Config Download & Load File round-trip in the `Config` / `Share` panel (with stale-read guard and deferred blob revocation).

### Fixed

- Preserved `Measure` mode visibility & disabled OrbitControls across deferred 3D initialization and camera preset tweens.
- Tightened 3D craft toolbar spacing so top-left path summaries keep clean breathing room.

## [1.1.0] - 2026-12-10

### Added

- Interactive 2D Draw Wall Tool: toggle `Draw Wall` on the top-down floorplan (`SimCanvas`), click-and-drag (mouse, touch, or pen) with live dashed preview and length readout (`m`), bounds clamping, short-drag toast feedback, `Escape` cancel, and one-step undoable commit (`SceneEdit.add_wall_at/4` + LiveView `add_wall_at`).
- Global `A` keyboard shortcut to toggle 3D Antenna Radiation Patterns from anywhere outside inputs, plus `SHORTCUT_ROWS` and `⌘K` Command Palette entries.

### Fixed

- 2D heatmap legend now clears the scale bar cleanly on all viewport sizes, and `.draw-wall-btn` stacks below the heatmap metric selector on narrow canvases (`< 560px`).
- Hardened `SceneEdit.parse_point/1` against oversized integer / non-finite payloads before float conversion and clamped drawn wall coordinates to editable scene bounds.

## [1.0.0] - 2026-12-10

### Added

- 3D Fresnel Zone clearance visualization and 3D Antenna Radiation Patterns (directional lobes for off-axis path gain).
- Shift+Drag TX/RX antenna Z-elevation editing in the 3D stage with live Fresnel preview.
- Multi-Band Carrier: 915 MHz / 2.4 GHz / 5.8 GHz / 28 GHz / 60 GHz band selector, threaded through FSPL, Doppler, wavelength, and wall penetration.
- ITU-R P.2040-inspired frequency-scaled wall penetration loss: `Material.transmission_loss_db/2` adds a per-material slope (dB per decade above the 2.4 GHz reference catalogue values), and the 2D heatmap, 3D heatmap, and 3D floor probe use the same frequency-scaled loss as the transmission ray model.
- `|H(f)|` frequency-response chart with coherence bandwidth $B_c$ and deep-fade notch markers on the transfer function.
- Real-Time RF Spectrogram Waterfall: spectrogram heatmap showing time/frequency energy from the rendered samples.
- Multipath Ray Inspector: click a rendered ray to inspect its kind, bounces, length, delay, Doppler, gain, and per-path power/SNR.
- Walk-Test Recorder: records receiver position and received power along a drag path and reports outage % (fraction of samples below an SNR/power threshold).
- 6 Guided RF Labs: step-by-step interactive experiments covering free-space loss, wall penetration, multipath fading, Fresnel clearance, antenna patterns, and frequency scaling.
- Resizable Splitters: drag-to-resize panels for the 3D stage, telemetry dock, and inspector rail.
- Report Export: PNG (canvas), JSON (frame/metrics), and Markdown report export for a shareable session summary.

## [0.6.1] - 2026-12-10

### Changed

- Zero-bundler 3D ES module decomposition: extracted `priv/static/js/three_heatmap.js` and `priv/static/js/three_pulses.js` from `three_scene.js` (-446 lines).
- CSS cleanup & responsive polish: removed dead legacy `.export-*` CSS rules, fixed docked `All 5` 5-column chart grid, and polished tablet (`820x1180`) and mobile (`390x844`) studio layouts with zero horizontal overflow.

### Fixed

- Deferred hidden ECharts initialization and Command Palette `phx-value-id`/`phx-value-mode` fixes.

### Added

- Added reusable Playwright prove-it-works E2E suite (`scripts/e2e_studio.mjs`, 31/31 assertions, 0 console errors) and updated `README.md` with Studio Workspace & Keyboard Shortcuts docs.

## [0.6.0] - 2026-12-10

### Changed

- 3D interactive RF lab upgrades: fat ray hit-proxies, live floating ray hover card, real-time 3D floor RF probe readout (dBm, distance, wall count), and 3D wall-click -> `Scene & Walls` inspector card sync.
- New RF showcase scenarios: `corridor` (L-corridor concrete occlusion/diffraction) and `office_glass` (glass partition vs concrete pillar shadow contrast).
- Broadcast-grade telemetry: live Constellation RMS EVM (%), CIR RMS delay spread (σ_τ), and Freeze/Compare ghost trace overlay (`T` hotkey + Command Palette).
- Top-down 2D Canvas parity: live floor RF coverage heatmap with wall shadowing and TX height, material-differentiated wall widths, and bidirectional PDP/inspector sync.

## [0.5.1] - 2026-12-10

### Changed

- Neutral carbon obsidian design token system (WCAG AA compliant) and a Linear-inspired, viewport-native desktop studio workspace with hairline KPI strip and tabbed inspector rail (`Controls`, `Scene & Walls`, `Config`).
- Interactive 3D RF propagation stage: live 64x64 ground RF coverage heatmap with exact wall-shadowing (`transmission_loss_db`) and dB legend (`H`), animated wavefront pulses and TX emission rings (`W`), extruded material-differentiated walls, dipole antenna masts, expansive fading darkroom grid, and bidirectional 3D <-> PDP hover sync.
- Instrument-grade ECharts telemetry dock (`Overview`, `All 5`, single-chart focus, `Expand`), QPSK reference reticles, spectrum peak callout, BER 0.05 threshold line, live header micro-badges, and per-chart `ResizeObserver`.
- Command Palette (`Cmd/Ctrl+K`), keyboard shortcut sheet (`?`), global hotkeys, bespoke form controls, and toast notifications.

## [0.5.0] - 2026-12-09

### Changed

- v0.5 polish (`v0.5-polish`): the `absolute` link budget is now the default signal chain with a retuned `orbit` scenario; the P1 Obsidian RF Lab token system meets WCAG AA; the interactive 3D primary stage supports XY+Z drag, path hover, keyboard navigation, and reduced motion; the ECharts telemetry deck was rebuilt with pinned baseline deltas; URL state and a plain-text config replace the shared global scene store UI; WebSocket subscribe has full option parity with the dashboard/JSON API; CSV export moves to the v3 contract; Fly.io deployments set `CLIENT_IP_SOURCE=fly` with session admission bounds.

## [0.4.0] - 2026-12-07

### Added

- `Chronos.Channel.Diffraction`: true UTD diffraction (ITU-R P.526-16 §6, finitely conducting wedge) behind the opt-in `:diffraction_model` option (#66). `:diffraction_model` is `:knife_edge` (default, bit-identical to the corrected knife-edge model) or `:utd`; UTD keeps the same blocking-edge/Deygout geometry but carries the **complex** diffracted field in the existing path record as polar form - magnitude in `gain`, argument plus the delay phase in `phase` - so the 24-byte packing, the Rust NIF, and `Chronos.DSP.Reference` are unchanged. `:polarization` selects `:soft` (default, perpendicular), `:hard` (parallel), or `:average` (arithmetic mean of the two complex coefficients); `:relative_permittivity` (default 5.3) and `:conductivity_s_per_m` (default 0.01) are validated, concrete-like illustrative values used only by UTD through `eta = eps_r - j 18e9 sigma / f` and the face reflection coefficients `R0`/`Rn`. The cotangent singularity uses the P.526 Eq. 102 finite limit (exactly on a boundary included), the n = 2 / R = 0 case reproduces the exact knife-edge loss within 0.034 dB over v in [-4.932, 4.932] (measured max 0.033115 dB), and the model is documented as a 2D straight-edge/perpendicular-plane specialization with the skew caveat, not a calibrated prediction. The material catalogue is untouched.
- Full 3D scene with vendored three.js r185 (`three.module.min.js`, `three.core.min.js`, `OrbitControls.js`, `ViewHelper.js`, `CSS2DRenderer.js`) (#72) and modular frontend architecture: `ChronosWeb.SimComponents` extracts declarative LiveView function components and formatters from `SimLive`, while `priv/static/js/{shared,sim_canvas,three_scene,dsp_charts}.js` split the Canvas 2D/isometric renderer, Z-up 3D WebGL2 viewer (`ViewHelper` orientation triad, `CSS2DObject` floating labels, aspect-aware framing, statistical TDL 3D fanned arcs, `.scene-3d-hud`), and 5-chart ECharts telemetry grid (Constellation crosshairs, labeled Waveform/Spectrum/BER, plus Power Delay Profile `#chart-pdp`). Every `phx-change` slider, select, checkbox, and number input is wrapped in `<form onsubmit="return false;">` with entity `phx-value-id` on the form so LiveView updates cleanly without `inputEl.form` errors.
- Isometric Canvas view toggle (#71). An opt-in "Top-down / Isometric" control switches the `SimCanvas` scene to a standard 2:1 isometric projection of the floor plane with z drawn as a vertical screen offset. Walls, paths, and nodes are depth-sorted by world-space centroid along the (1, 1, 1) view axis with deterministic kind/id/index tie-breaks. `unproject` is the exact algebraic inverse of `project` on the z = 0 floor plane, so hit-testing and drags keep editing the same world coordinates; top-down stays the default.
- API hardening and WebSocket streaming (#23). `Hammer` 7 (ETS, per-key fixed windows) rate limits `/api/*` per client IP and globally (`simulate` 60/min, `export` 10/min, `scenes` 20/min, global 600/min; WebSocket connects 10/min per IP plus a 60/min global brake) and returns JSON `429` with `Retry-After`. `remote_ip` rewrites the client address behind Fly (`CLIENT_IP_SOURCE=fly`) or Render (`render` plus `CLIENT_IP_PROXIES`/`CLIENT_IP_HEADERS`), disabled by default. Request bodies are capped at 1 MB and query strings at 8 KiB, and Cowboy/Ranch are configured (`idle_timeout` 30 s, `max_keepalive` 100, one connection supervisor, `max_connections` 2 048 shared by HTTP and WebSocket). The new raw `/api/socket/websocket` endpoint (`ChronosWeb.ApiSocket`) streams `SimFrame` JSON for `subscribe`/`stop`/`ping` ops with structured errors, a 64 KiB inbound frame cap, halt-on-slow-consumer backpressure, and the same owner-monitored `SimServer` lifecycle as LiveView. Design lock: `docs/design/api-hardening.md`; ADR 0005.
- Versioned CSV metrics contract (#73). `GET /api/export/metrics` and `GET /api/export/history` accept `version=1` (the default, byte-identical legacy columns `tick,time_s,rx_id,path_count,received_power,ber`) or `version=2`, which appends the link-budget columns `link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi` from `Chronos.SimFrame.metrics/2` after the legacy ones so the version 1 prefix stays positionally readable. Invalid versions return `400` with the uniform JSON error shape. `Chronos.Export.metrics_csv/2` takes the version (default `1`), and the README documents the column list per version.
- Antenna-gain sliders and API fields (#70). `ChronosWeb.SimLive` gains TX and RX antenna-gain sliders (`-10..30` dBi, step 0.5) beside the link-budget select; they are disabled in `:normalized` mode, where the gains have no effect, and their values are kept across mode switches, reset, and scenario changes. Each change is validated server-side by the shared `ChronosWeb.ApiParams.validate_tx_gain/1` / `validate_rx_gain/1` (the same range as `Chronos.Channel.Physics.antenna_gain_range/0`), applied to `Chronos.SimServer` via `set_tx_gain_dbi/2` / `set_rx_gain_dbi/2` (clamped to the shared range), and re-rendered immediately so the frame metrics and the slider readout agree even while paused. `POST /api/simulate` accepts `tx_gain_dbi` / `rx_gain_dbi` with the same validators and defaults (0 dBi). In `:normalized` mode the gains are inert (the `1/d` convention ignores them).
- `Chronos.Channel.Physics`: absolute-power link budget (#69). `:link_budget` gains `:absolute`, which uses the physical Friis spreading and adds a dBm readout built from `:noise_figure_db` (default 5 dB), `:bandwidth_hz` (default: the sample rate), and `:cable_loss_db` (default 2 dB, applied as a loss), all validated finite with documented bounds. New helpers `noise_power_dbm/1` (`-174 + 10 log10(B) + NF`), `received_power_dbm/2,3` (`Pt + Gt + Gr - FSPL - loss - cable`), `aggregate_power_dbm/1` (mW sum back to dBm), and `snr_db/2` (received minus noise). `Chronos.SimFrame` reports `received_power_dbm`, `noise_power_dbm`, `snr_db`, and the per-path `path_received_power_dbm` / `path_snr_db` in absolute mode; the JSON API accepts `link_budget: "absolute"` plus `noise_figure_db` / `bandwidth_hz` / `cable_loss_db`, and the LiveView select and readout show them. The `:normalized` default and `:physical` metrics stay unchanged, and the CSV metrics columns are unchanged (the versioned contract is #73). The M.1225 Table 6 template defaults (NF 5 dB, indoor antenna gains 2 dBi, cable loss 2 dB) are documented as illustrative, not calibration; antenna-gain defaults stay 0 dBi for backward compatibility.
- High-sample-rate mode (#68). `sample_rate` is now a validated render option across `Chronos.Sim`, `Chronos.DSP` / `Chronos.DSP.Reference` (and the Rust NIF), `Chronos.SimFrame`, `Chronos.SimServer`, `POST /api/simulate`, the CSV export endpoints, and the LiveView. The new `Chronos.SampleRate` documents the supported `1_000..100_000_000` Hz range (default 48 kHz) with presets 48 kHz / 10 MHz / 100 MHz. At 48 kHz the geometric channel is flat (`T_s >> sigma_tau`); at 100 MHz (`T_s = 10 ns`) the M.1225 Indoor A tap delays bin to 0, 5, 11, 17, 29, 31, so geometric frequency selectivity is demonstrable rather than only statistical profiles. `Chronos.Channel.StatisticalTDL.tap_sample_indices/2` derives the bins from the tap table. Invalid rates raise `ArgumentError` uniformly and the API returns `400`. The cost is documented honestly: a fixed-length block covers a shorter time span at a higher rate, and rendering the same span costs proportionally more samples (the NIF is the hot path).
- Statistical TDL showcase scenario and an illustrative delay-scaling control (#65). `Chronos.Scenario` gains the built-in `statistical_tdl` scenario (ITU-R M.1225 Indoor A; `Scenario.channel_opts/1` selects `channel_model: {:statistical, :indoor_a}`), so the scenario whitelist, the `POST /api/simulate` body, the CSV export endpoints, and the LiveView picker all accept it. `:delay_scale` is bounded to `0.1..1000.0` (`Chronos.Channel.StatisticalTDL.delay_scale_range/0`, default `1.0`) and still raises `ArgumentError` outside that range; the JSON API returns `400` for invalid values and rejects `delay_scale` outside `statistical_tdl`. The dashboard shows the delay-scale input plus a read-only Indoor A profile/rms-delay-spread readout, labelled "Illustrative time scaling - not a calibration". Export endpoints keep the scenario whitelist but not the delay-scale parameter in this slice: `statistical_tdl` exports use the default scale (`1.0`), documented in the README. Same seed + same delay scale renders identical frames through the normal `SimServer`/`SimFrame` path.

- Isometric Canvas view toggle (#71): an opt-in "Top-down / Isometric" control in `ChronosWeb.SimLive` switches the `SimCanvas` scene to a standard 2:1 isometric projection of the floor plane with z drawn as a vertical screen offset. Walls, paths, and nodes are depth-sorted by world-space centroid along the (1, 1, 1) view axis before painting, with deterministic kind/id/index tie-breaks. `unproject` is the exact algebraic inverse of `project` on the z = 0 floor plane, so hit-testing, pointer drags, snapping, and panel edits keep editing the same world coordinates; top-down stays the default and keeps its existing code path. Vanilla JS, no new dependency or build step.
- `Chronos.Channel.StatisticalTDL`: opt-in statistical TDL channel from the ITU-R M.1225 profiles (#64). `Chronos.Channel.paths_for_rx/3` gains `:channel_model` (`:geometric` default, or `{:statistical, :indoor_a | :indoor_b | :pedestrian_a | :vehicular_a}`), `:delay_scale` (finite positive, default `1.0`), and uses the existing `:seed` (default `1`) for deterministic tap draws. Each TX-RX pair gets one path per profile tap: reference delay `d/c`, strongest-tap gain `Physics.path_gain(d, 0, opts)`, tap delay `d/c + delay_k * delay_scale`, gain `reference * 10^(power_k/20)`, static carrier phase from its own delay, and Doppler drawn from a documented xorshift64* stream (Flat for indoor, Classical/Jakes for pedestrian and vehicular, `f_D = v/λ` at the profile's ITU speed). The taps are ordinary `Chronos.Channel.Path` values, so the 24-byte packing and both DSP renderers are unchanged; walls do not affect them. The default `:geometric` output is bit-identical. Documented as a reference-profile demonstration (at 48 kHz the geometric channel is flat, `T_s >> σ_τ`), not a calibrated prediction.

- `Chronos.Channel.Physics`: opt-in Friis link-budget terms (#63). The new `:link_budget` option is `:normalized` (default, the historical one-metre unit-gain amplitude `1/d`, bit-identical renders) or `:physical`, which replaces `1/d` with `(λ / (4πd)) * sqrt(Gt * Gr)` where `Gt = 10^(tx_gain_dbi / 10)` and `Gr = 10^(rx_gain_dbi / 10)`, while keeping the existing `tx_power` amplitude factor `10^((P - 10) / 20)` and `global_gain`. New `:tx_gain_dbi` / `:rx_gain_dbi` options default to `0` (negative dBi allowed, validated finite within `float32`-safe bounds). Exposed through the `link_budget` field on `POST /api/simulate` and a control-bar select in `ChronosWeb.SimLive`; gains stay read-only at 0 dBi until #70. Metrics now include `link_budget_mode`, `fspl_db` (free-space path loss at the first transmitter-receiver separation), `tx_gain_dbi`, and `rx_gain_dbi` in `Chronos.SimFrame.metrics/2` / `metrics_and_dsp/2`, the JSON API response, and a LiveView readout. The CSV metrics columns are unchanged (the documented contract stays stable until #73).

### Changed

- Performance design lock (#22): `docs/design/performance.md` and ADR 0004 fix the frame, API, and scene-list targets, the benchmark-suite shape, and the regression thresholds; `scripts/perf_gate.exs` is the zero-dependency smoke gate (`mix run scripts/perf_gate.exs`, not wired into CI yet). Every number is grounded in the #25 research baseline.
- `Chronos.SimFrame` / `Chronos.Sim`: channel paths are computed once per `{receiver, options}` per frame instead of `2R + 1` times. `Sim.render/4` accepts precomputed paths per receiver, so the rendered block and `path_count` reuse one computation; the display pass (`max_paths` 64) stays a separate entry from the DSP pass (default 32) because `MultiBounce` prunes by `max_paths`.
- `Chronos.SimFrame`: the DSP spectrum uses a deterministic radix-2 FFT for power-of-two lengths (64 in the frame) and keeps the exact naive DFT otherwise; displayed magnitudes are unchanged within 1e-9. The DSP snapshot drops from ~239 us to ~75 us on the local harness.
- `Chronos.SceneStore`: `list/0` caches its result in `:persistent_term` keyed by the directory fingerprint (mtime + entry names), invalidated by every write; the read path validates structurally without re-encoding (the write path keeps strict `validate/1`). N=100 goes from 5.6 ms to ~0.12 ms warm locally (~4.2 ms on the first call after a change).

- `Chronos.Channel.Diffraction`: multiple-edge diffraction (#75). The edges of one blocking wall now combine as a finite screen with the P.526 §5.1 scalar power sum via the new `finite_screen_loss_db/1` (`J_comb = -10 log10(sum_i 10^(-J_i/10))`; `J - 10log10(N)` for `N` equal edges), because coherent summation is not available in a scalar-gain model. Successive blocking walls use the Deygout multiple-knife-edge method (P.526 §4.3): the dominant wall (largest main-edge `v`; ties by wall id, then polygon vertex order) contributes its finite-screen loss at the true terminal distances, and the TX-to-edge / edge-to-RX sub-paths recurse over the remaining walls, summing the losses in decibels. Blocking walls now yield ONE combined diffraction path per TX-RX pair, with one `{:diffraction, wall_id, edge_point}` interaction per wall in path order, instead of one independent path per wall that the DSP would double count; a single blocking wall still yields one path. The signed obstruction height and exact Eq. 30 Fresnel loss are unchanged, no material loss is added, and the series model increases loss as blockers are added instead of applying the parallel power sum across walls.

- `Chronos.Channel.Diffraction`: replace the ITU-R P.526 Eq. 31 approximation (and its `J = 0` clamp below `v = -0.78`) with the exact Eq. 30 Fresnel-integral knife-edge loss (#67). `knife_edge_loss_db/1` evaluates `C(v)` and `S(v)` with a fixed, mirrorable scheme: a 16-term power series for `|v| <= 2`, the P.526 §2.7 Boersma rational approximation for `2 < |v| <= 1e4`, and asymptotic tails beyond, so every finite input returns a finite result. Negative `v` is the focusing region: the loss is negative (gain) and ripples toward 0 dB instead of being clamped, e.g. `J(-1) = -1.0010 dB` and `J(-1.2) = -1.3661 dB`; canonical positive values are `J(0) = 6.0206`, `J(1) = 13.8641`, `J(2) = 19.0910 dB`. The signed obstruction height from #61 and all other diffraction behavior are unchanged. The new `fresnel_integrals/1` exposes `{C, S}` for verification against an independent composite-Simpson reference.

- `Chronos.Channel` & `Chronos.DSP`: every propagation path now carries its static carrier phase, `phase = wrap(-2*pi*f_c*delay_s)`, and the DSP rotates each path by `exp(j*(2*pi*doppler_hz*t + phase))` in both the Rust NIF and `Chronos.DSP.Reference` (#62). Reflections add `pi` per bounce (the hard-boundary convention, documented as illustrative because the material catalogue has no complex reflection coefficients); transmission and diffraction add no extra phase. The packed path record grows from 16 to 24 bytes (`delay` f64, `gain` f32, `Doppler` f32, `phase` f64) in `Chronos.Packing` and the Rust decoder, with the same non-finite totality guard plus finite validation for phase. This changes rendered output for scenes with paths (the exported `open_field` samples golden's first row is noise-only and unchanged).

- `Chronos.Channel.Diffraction`: correct knife-edge diffraction to the locked ITU-R P.526 model (#61) — the obstruction height is now signed (negative when the edge is below the TX–RX line, with an edge on the line kept at the `J(0)` grazing floor), the additive material diffraction loss is removed (it double-counted; the catalogue field stays metadata for deferred UTD), each blocking wall keeps its least-loss edge, and blocking walls stay independent per-wall paths (never a parallel power sum). This changes rendered output; the exported `open_field` samples golden is unchanged because that scenario has no walls.

### Fixed

- `Chronos.Geometry`: include the first polygon edge `(v0 -> v1)` in `polygon_edges_2d/1` so boundary and grazing-leg classification are vertex-order independent (#46).
- `Chronos.DSP`: accept 32-bit Mach-O LE (`CE FA ED FE`) and universal/fat Mach-O (`CA FE BA BE`, `BE BA FE CA`) headers in `artifact_magic?/1` (#47).
- `Chronos.Modem`: count missing bits as errors and use `max(length(a), length(b))` as the denominator in `ber/2` (#48).
- `Chronos.DSP.Native` (`native/chronos_dsp`): decode `seed` as `BigInt` (rejecting negatives, masking to `u64`) and reject non-finite `tx` / `paths` fields at the NIF boundary for parity with `Chronos.DSP.Reference` (#49, #50).
- `Chronos.SceneEdit`: enforce bounds + margin and `@min_wall_edge` jointly via `place_vertex/5` on endpoint drags, and return `{:error, :invalid_payload}` for whole-wall drags on zero-vertex walls (#51, #52).
- `Chronos.Export`: prefix leading spreadsheet formula characters (`=`, `+`, `-`, `@`, tab, CR) with an apostrophe in string CSV fields while preserving numeric sign formatting (#53).
- `Chronos.SceneStore`: serialize `delete/1` under the same per-directory `:global` lock as `create/1` and `save/1` (#54).
- `ChronosWeb.ErrorHTML`: render status-specific HTML headings for `405`, `406`, and `413` responses (#55).
- `Chronos.Config` & `Chronos.Config.UrlPort` (`config/runtime.exs`): fail closed with a warning on unrecognized `FORCE_SSL` values (falling back to `PHX_SCHEME` or HTTPS), and warn/fallback on invalid optional `PHX_URL_PORT` values instead of aborting boot (#56, #57).
- `ChronosWeb.SimLive`: guard parse-based event handlers and entity-id/map payloads with a logging catch-all instead of crashing sessions, and push `sim_frame` events after scenario/reset when the `SimServer` is down (#58, #59).

## [0.3.0] - 2026-11-20

### Added

- Undo/reset + Export CSV (issue #37, interactive-editing slice 5 — the final
  editing slice): an undo stack of pre-edit worlds (newest first, capped at
  50, oldest dropped beyond the cap) pushed by the shared drag/panel commit
  path in `ChronosWeb.SimLive`, covering drag commits, sliders, z, material,
  attenuation, and add/remove wall. An Undo button plus an `UndoKeys` hook
  (window Ctrl/Cmd+Z, ignored while text inputs/selects have focus) pop the
  top world back through `SimServer.update_world/2`, re-render through the
  normal `sim_frame` flow, and recompute the dirty dot; undo is geometry-only
  (the tick keeps running) and undo-only for v1 — redo is deferred. A
  `saved_world` assign keeps the restorable world behind the normalized
  dirty baseline; "Revert to saved" restores it, re-baselines (clearing undo
  + dirty), and is disabled/no-op while clean. Reset keeps reloading the
  built-in scenario; reset/load/scenario switch/save all clear the stack. An
  "Export CSV" control-bar button (next to Reset) opens a server-rendered
  menu of metrics/history/samples links to the existing
  `/api/export/{metrics,history,samples}` endpoints with the live
  scenario/seed/tx_power and current tick (history `from=0&to=100&step=1`,
  samples `limit=128`). The endpoints are scenario-based, so while the world
  is custom the menu warns that export reflects the built-in scenario, not
  the edits; noise power and sample rate are fixed by the export API and the
  menu notes this. DSP renderers untouched (parity preserved); no new
  dependencies or build steps.

- Scene save/load UI + dirty state (issue #36, interactive-editing slice 4):
  a "Scenes" panel in `ChronosWeb.SimLive` with a name input + "Save scene"
  button, a scene picker (Load/Delete per scene), an "N/100 scenes" counter,
  and the oldest-first-by-mtime eviction + ephemeral-storage note (ADR 0001).
  The server-side LiveView calls `Chronos.SceneStore` directly (same
  validation, caps, and eviction as `POST/GET /api/scenes`, no HTTP
  round-trip to itself; the JSON controllers remain the public API).
  `Chronos.World.to_scene/3` serializes a world to the scene schema (string
  keys/ids, float vec3 lists, sorted for byte-stable saves); loading reuses
  the atom-safe `SceneStore.scene_to_world/1` and replaces the session world
  through `SimServer.update_world/2`. Every save/load/delete failure
  (invalid or traversal-unsafe name, invalid/oversized scene, missing scene,
  storage error) surfaces a friendly banner instead of crashing; saving at
  the 100-scene cap reports the oldest-first eviction. A dirty dot compares
  the live world against a normalized geometry snapshot
  (`Chronos.SceneSnapshot`: positions, walls, material, attenuation, z —
  never tick/velocity noise), recomputed on drag/panel edits and cleared on
  save/load/reset/scenario switch. Loading, resetting, and switching
  scenarios also clear the new `undo_stack` assign — the hook slice #37
  populates with the ~50-entry undo history. `SceneStore.max_scenes/0`
  exposes the count cap. DSP renderers untouched (parity preserved); no new
  dependencies or build steps.

- `tx_power` channel opt (issue #33, interactive-editing slice 1): transmit
  power in dBm, integer `0..30`, default `10`. Validated uniformly by
  `Chronos.Channel.Physics.validate_opts!/1` (negatives, floats, out-of-range
  integers, and wrong types raise `ArgumentError`) and clamped API-side via
  `ChronosWeb.ApiParams`: a `tx_power` JSON-body field on `POST /api/simulate`
  and a `tx_power` query parameter on all three CSV export endpoints. Every
  path gain is scaled Elixir-side by `10 ** ((tx_power - 10) / 20)` in
  `Physics.path_gain/3` before packing, so the Rust NIF and the Elixir
  reference renderer consume identical scaled paths (parity preserved, no
  renderer changes). Received power scales by `10 ** ((tx_power - 10) / 10)`
  while the additive noise floor is unchanged. The default 10 dBm calibrates
  the existing one-metre unit-gain normalization, so default renders —
  including the golden samples CSV row — remain bit-identical; the link
  budget is a relative one, still not a full FSPL calibration.

- StreamData property tests (`test/chronos/*_property_test.exs`): packing
  round-trips (exact for float32-representable samples, float32 tolerance for
  arbitrary float64) and decoder fuzz over arbitrary bytes, geometry
  invariants (convex-polygon containment, boundary inclusion, segment
  symmetry, reflection involution), scene-bounds containment, and
  `Channel.Physics.validate_opts!/1` valid/invalid option fuzz.
- Coverage gate: ExCoveralls with a minimum of 80% total coverage
  (`coveralls.json`, `mix coveralls` in CI and `bin/test`); the NIF
  declaration module is excluded from coverage.
- Telemetry events with structured Logger-metadata logging (no JSON-formatter
  dependency): `[:chronos, :sim, :render, :start/:stop/:exception]` around
  `Chronos.Sim.render/3`, `[:chronos, :session, :start/:stop]` for
  `Chronos.SimServer` lifecycle, and `[:chronos, :api, :request, :start/:stop]`
  for `/api/*` requests via the new halt-safe `ChronosWeb.TelemetryPlug`.
  `Chronos.Telemetry.attach/0` (idempotent) is called from
  `Chronos.Application.start/2`; see the Telemetry section in
  docs/ARCHITECTURE.md.
- `Chronos.Material`: a material catalogue (brick, concrete, drywall, glass,
  metal, wood, plaster, plywood, reinforced concrete, soil, water) with
  reflection, transmission, and diffraction losses in dB. Walls now carry a
  `material` and may override the reflection loss with an explicit
  `attenuation_db`.
- `Chronos.Channel.MultiBounce`: reflection paths of first order and higher
  found with the image-source method, with per-leg occlusion checks and a
  `:max_bounces` limit (default 2).
- `Chronos.Channel.Diffraction`: ITU-R P.526-style knife-edge diffraction
  around the edges of blocking walls.
- `Chronos.Channel.Transmission`: transmission paths through blocking walls
  whose loss comes from the wall material's transmission loss.
- `Chronos.Channel.Physics`: the propagation conventions shared by the path
  models (free-space gain, dB conversion, path length, Doppler).
- `Chronos.Channel.Path`: a path struct that carries the path kind, bounce
  count, polyline, and interactions alongside the DSP fields.
- Dashboard overlays for diffraction and transmission paths, and wall labels
  showing the material and its effective reflection loss.
- `POST /api/simulate`: a stateless JSON endpoint that runs a built-in scenario
  and returns its metrics and DSP snapshot, with bounded, validated parameters
  (`tick`, `scenario`, `seed`, `sample_rate`, `noise_power`).
- Uniform JSON error rendering (`ChronosWeb.ErrorJSON`) so API 404/406/413
  responses share the `{"error": message}` shape; browsers that accept HTML
  still receive HTML error pages.
- CSV export endpoints (`GET /api/export/metrics`, `/api/export/history`,
  `/api/export/samples`): single-frame metrics, a bounded multi-tick metrics
  history (at most 1000 rows, stepped incrementally), and the first receiver's
  complex samples. CSV-only content negotiation; parameters from the query
  string.
- Named-scene store (`Chronos.SceneStore`) and JSON API (`GET/POST/DELETE
  /api/scenes`): file-backed pretty-JSON scenes with traversal-safe names,
  atomic writes, and atom-safe ids. Capped for the anonymous showcase (100
  scenes, 10 MiB total, 64 KiB/scene, 1 KiB descriptions, 256 vertices/wall)
  with oldest-first eviction and orphan cleanup; ephemeral by default (ADR 0001),
  `SCENE_DIR` for a persistent volume.
- Release smoke test (`bin/smoke`): boots a fresh build (docker image, an
  existing image, or `--local` mix release) and verifies NIF-loaded readiness
  (`/readyz` with `require_nif=true`), `/healthz`, the dashboard HTML, and
  static assets. The release workflow's `smoke` job runs it against the
  just-pushed amd64 image and gates the GitHub Release.
- Contributor documentation: `CONTRIBUTING.md` (setup, checks, PR
  expectations), GitHub issue forms (bug/feature) with `needs-triage` labels
  and a contact-links config, a pull-request template, and an expanded
  `GLOSSARY.md` (scene store, eviction, telemetry event, coverage gate,
  property test, smoke test).

### Changed

- `ChronosWeb.ApiParams` rejects query strings on mutating `/api/*` requests
  and reserved `_`-prefixed body fields on every `/api/*` route, before
  `Plug.MethodOverride` and format negotiation.
- `Chronos.SimFrame.metrics_and_dsp/2` exposes the metrics/DSP computation so
  the API reuses it without building display geometry.
- `Chronos.SimFrame.metrics/2` computes metrics without the DSP snapshot, so
  CSV export avoids the spectrum transform.
- The scenario whitelist is sourced from `Chronos.Scenario.ids/0` in both the
  simulation and export controllers instead of duplicated literals.
- CSV export errors use the uniform `{"error": message}` JSON shape, and the
  export pipeline accepts CSV only (a JSON `Accept` header returns 406).
- Scene walls carry a `Chronos.Material` id; `attenuation_db` is an explicit
  reflection override (finite, non-negative) rather than a baked loss, so
  transmission and diffraction use the wall's material.
- `SCENE_DIR` runtime wiring; DEPLOYMENT.md, fly.toml, and render.yaml document
  the ephemeral scene contract and multi-machine divergence.
- `Chronos.Channel.paths_for_rx/3` now returns line-of-sight, reflection,
  diffraction, and transmission paths, capped by `:max_paths` (default 32) with
  the strongest paths kept first. `:diffraction` and `:transmission` can be
  disabled per call.
- `Chronos.SimFrame` builds its display paths from `Chronos.Channel` instead
  of duplicating the geometry code.

### Fixed

- `Chronos.Packing.unpack_complex/1` and `unpack_paths/1` no longer crash on
  well-sized binaries containing non-finite float bit patterns (±inf, NaN):
  such payloads return `{:error, :invalid_binary}` (non-finite float terms
  are unconstructible on this OTP), matching the Rust decoder's never-crash
  behavior on arbitrary bytes.
- `Chronos.Geometry.segment_plane_intersect/4` is now symmetric in its two
  endpoints: an intersection beyond either endpoint is `:outside` (it was
  `:behind` in one direction and `:outside` in the other). Callers only
  branch on `{:ok, point, t}`, so path results are unchanged.

## [0.2.0] - 2026-10-28

### Added

- `Chronos.Scenario` with two built-in scenes:
  - `orbit`: a receiver circles a transmitter in front of two reflective walls.
  - `open_field`: the same motion in free space, for a line-of-sight baseline.
- Supervised simulation sessions: each browser connection owns a
  `Chronos.SimServer` started under `Chronos.SimSupervisor` (a
  `DynamicSupervisor` with `:temporary` children), and the session stops when
  its owner exits.
- Dashboard controls: play/pause, single step, reset, speed (0.5x/1x/2x/5x),
  noise level (off/low/medium/high), and live scenario switching.
- Canvas 2D scene renderer with device-pixel-ratio scaling, grid, scale bar,
  wall attenuation labels, and distinct LOS/reflection styling.
- Vendored ECharts (`priv/static/vendor/echarts.min.js`) for constellation,
  waveform, spectrum, and BER-history panels, including a 120-sample BER
  history that is cleared when a reset decreases the tick counter.
- Bounded metrics history helper (`Chronos.Metrics.push_history/3`).
- Readiness that reports `require_nif` and returns `503` when the NIF is
  required but not loadable.
- Native artifact validation: `Chronos.DSP.nif_loaded?/0` checks common artifact
  names and verifies the file magic (ELF, Mach-O, or PE) before attempting a
  load, so a stray dummy/foreign file cannot crash development or tests.
- Pure-Elixir reference renderer parity: the same xorshift64* RNG, tick order,
  delay interpolation, Doppler rotation, and noise scaling as the Rust NIF.
- Deployment tooling: multi-stage Docker image, Docker Compose, Fly.io
  configuration, Render blueprint, and `docs/DEPLOYMENT.md`.
- GitHub Actions: CI for Elixir and Rust on `master`, and a tag-triggered
  release workflow that publishes a multi-arch image to GHCR and creates a
  GitHub Release.
- Project documentation: rewritten README, architecture/operations/security
  notes, UI architecture note, and an updated completion roadmap.
- MIT license.

### Changed

- Replaced the PixiJS scene renderer with dependency-free Canvas 2D drawing;
  ECharts is now served from the repository instead of a CDN.
- Simplified the browser bootstrap: one `app.js` registers both LiveView hooks
  and connects the socket, and all third-party scripts are served locally.
- Dashboard layout and styling were rebuilt around the scene/telemetry
  workspace, with light/dark-friendly tokens and a compact control panel.
- `Chronos.SimFrame` frames now include viewport bounds, sorted nodes/walls,
  display paths, metrics, and a DSP snapshot; frame construction failures are
  caught in `Chronos.SimServer` and surfaced to the UI instead of crashing the
  session.
- `Chronos.Scene` derives stable bounds from nodes and wall vertices, expands
  degenerate axes, and raises a clear error for zero-span projections.
- Release configuration now requires only `SECRET_KEY_BASE` (at least 64
  bytes) in production. Signing salts are derived from it when unset,
  `CHECK_ORIGIN` defaults to the configured public origin, and
  `FORCE_SSL`/`PHX_SCHEME`/`PHX_URL_PORT`/`LOG_LEVEL` are supported. SSL with
  HSTS is the default behind a TLS-terminating proxy, and `/healthz`/`/readyz`
  are excluded from the redirect.

### Fixed

- Missing or unloadable NIFs no longer crash development/test; they log once
  and fall back to `Chronos.DSP.Reference`. Production still fails fast when
  `require_nif` is enabled.
- Simulation frame errors no longer take down the owning LiveView.
- Scene projection no longer divides by zero for single-point or axis-aligned
  worlds.
- Metrics history no longer grows without bound when a limit is supplied.

### Removed

- The PixiJS CDN dependency and the old server-rendered SVG dashboard
  prototype.

## [0.1.0] - 2026-02-04

- Initial prototype: Elixir control plane, Rust NIF data plane with Elixir
  fallback, deterministic channel paths, QPSK modem, and a first LiveView
  dashboard.
