# Chronos-DSP Completion Roadmap

> Historical plan from 7 December 2026. Its checkboxes, test counts and release
> labels describe that checkpoint, not current availability. For the current
> local and demo entry points, see the [Studio guide](../STUDIO.md). See the
> [release evidence map](../RELEASE-GATES.md) and [desktop trials](../DESKTOP-TRIAL.md)
> for tests and unfinished release gates.

Status after v0.3.0 plus the current Unreleased work (2026-12-07): the
simulator is a working, deployable single-node demo. The control plane, Rust
NIF, Elixir reference, LiveView dashboard, CI, release workflow,
container/deploy configuration, and docs are in place. The remaining work is
product depth and performance, not scaffolding.

## Where it stands

- Elixir control plane: `World`, `Geometry`, `Channel`, `Scenario`, `Sim`,
  `SimFrame`, `SimServer`, `SimSupervisor`, `Scene`, `Metrics`, `Runtime`.
- Rust NIF data plane with a pure-Elixir reference that mirrors its RNG and
  sample order.
- Live dashboard: Canvas 2D scene with top-down/isometric views plus the
  opt-in 3D viewer, vendored ECharts telemetry, play/pause/step/reset, speed,
  noise, and `orbit` / `open_field` / `statistical_tdl` scenarios.
- Per-connection supervised sessions, bounded tick/noise inputs, frame-error
  isolation, artifact magic validation, health/readiness endpoints.
- CI for Elixir and Rust, tag-triggered multi-arch GHCR release, Docker,
  Compose, Fly.io, Render, and deployment docs.
- MIT license.
- Test inventory: 678 Elixir tests plus 45 StreamData properties (723 total),
  8 Rust tests, all passing. Coverage includes channel/scenario geometry, DSP
  reference/NIF parity, packing, modem, scene bounds, frame/server/supervisor
  behavior, LiveView controls, and health endpoints.

## Completed in v0.2.0

- [x] Add CI for `mix format --check-formatted`,
  `mix compile --warnings-as-errors`, `mix test`, and Rust `fmt`/`clippy`/`test`.
- [x] Add release tooling: Dockerfile, Compose, Fly.io, Render, GHCR workflow,
  GitHub Release generation.
- [x] Add `@moduledoc`/`@doc` coverage for the public modules touched in this
  release.
- [x] Add a differential NIF/reference design: same xorshift64* RNG, delay
  interpolation, Doppler rotation, and noise scaling.
- [x] Add differential tests comparing NIF and reference output across seeds
  and noise powers, plus a fallback-equivalence test.
- [x] Replace PixiJS/CDN assets with Canvas 2D and vendored ECharts.
- [x] Add scenario switching, speed/noise controls, and supervised sessions.
- [x] Bound metrics history and BER history.
- [x] Validate NIF artifacts before load; fall back outside production and fail
  fast in production.
- [x] Add health/readiness JSON and deployment documentation.
- [x] Add MIT license and changelog.

## Immediate follow-ups (v0.2.x)

1. **Keep CI green.** The suite is green locally; verify the GitHub Actions
   matrix (Erlang 28.3.1/Elixir 1.19.5 and Rust 1.89) matches the release image
   and stays green on `master`.
2. **Pin and verify the Rust toolchain.** `.tool-versions` is the source of
   truth for asdf/mise; keep it on a version that can read the v4 Cargo
   lockfile, and keep `cargo test`/`clippy` in the release gate.
3. ~~**Add property tests.**~~ Done: StreamData round-trips for `Packing`,
   geometry invariants, and scene bounds, plus Rust binary-decoder fuzzing
   (45 properties in the Elixir suite).
4. **Document the deployment files as the contract.** Keep
   `docs/DEPLOYMENT.md` aligned with `Dockerfile`, `docker-compose.yml`,
   `fly.toml`, and `render.yaml` whenever those change.
5. ~~**Add a release smoke test.**~~ Done: `bin/smoke` boots a fresh release,
   waits for `/readyz`, and checks the dashboard HTML and static assets to
   catch missing assets or a NIF that failed to load.

## Physics depth (next major value)

1. ~~Multi-wall / higher-order reflections (2nd and 3rd order) with a path
   cap.~~ Done in `Chronos.Channel.MultiBounce` (orders 1..`:max_bounces`,
   default 2) with a `:max_paths` cap in `Chronos.Channel`.
2. ~~Diffraction (UTD) around wall edges and a penetration-loss model.~~ Done
   as an ITU-R P.526-style knife-edge model
   (`Chronos.Channel.Diffraction`) plus wall transmission
   (`Chronos.Channel.Transmission`). The physics lock (#21,
   [design](../design/physics-depth.md), [ADR 0003](../adr/0003-physics-depth-models.md))
   specifies the corrected model: signed obstruction height, no material
   double-count, and per-wall edge selection (independent per-wall paths).
   Multiple-edge models (#75) and full UTD as an opt-in
   `:diffraction_model` (#66) have since shipped.
3. Frequency-selective channel: per-path delay spread and a tapped delay line.
   Locked direction (#21): static carrier phase per path, optional ITU-R
   M.1225 statistical TDL profiles, and an illustrative delay-scaling control;
   the high-sample-rate mode has since shipped (#68).
4. ~~Material library (concrete, glass, drywall) with attenuation
   coefficients.~~ Done in `Chronos.Material`; the values are illustrative, so
   calibrated coefficients are still future work.
5. Link budget: antenna gains, transmit power, and the Friis wavelength term
   behind an opt-in physical mode, with the normalized default preserved
   (#21, #63). No calibration claims; the absolute-power mode has since
   shipped (#69), followed by antenna-gain sliders (#70).
6. Height-aware rendering, staged per the #20 design lock
   ([spec](../design/interactive-editing.md)): height-aware 2D now — z shown
   through node size/color and wall labels, edited via a panel field. The
   physics lock (#21) kept that mode; the isometric Canvas toggle (#71) and
   full 3D (#72) have since shipped. v0.5 moves editing to the 3D stage
   (ADR 0006); until it lands, editing is on the 2D canvas. The
   3D viewer uses the vendored three.js r185 escape hatch (WebGL2-gated,
   Canvas 2D fallback) per `docs/research/3d-rendering.md` (branch
   `research/3d-rendering`). ECharts GL rejected.

## Performance and scale

1. Profile the NIF hot path (`bin/profile`) and consider SIMD for the inner
   sample/path loop.
2. Batch multi-receiver rendering and reuse shared path computations.
3. Replace per-frame binary packing with direct term passing where Rustler
   supports it, or reuse binaries.
4. Add a benchmark suite with regression thresholds in CI.
5. Decide whether large scenes need GPU/offload; not required for the demo.

## Product/API

1. Headless REST or JSON API: submit a world, receive samples/metrics.
2. Export metrics history, scene snapshots, and receiver samples.
3. Interactive placement of TX/RX/walls and parameter sliders.
4. Persistence: save/load scenes, named scenarios, seed management.
5. Authentication and multi-user sessions only if hosted publicly; otherwise
   keep the local-first single-tenant model.
6. ~~Consider WebSocket streaming for non-LiveView clients.~~ Done: the raw
   `/api/socket/websocket` endpoint (#23) streams `SimFrame` JSON with
   backpressure.

## Quality and operations

1. ~~Coverage target (≥80% on the control plane) and a coverage gate.~~ Done:
   `coveralls.json` enforces ≥80% in `bin/test` and CI.
2. Structured logging and telemetry for render timing and session lifecycle.
3. Load test with many concurrent LiveViews; document connection limits.
4. Add a staging deployment using the same image with `RUNTIME_ENV=staging`.
5. Add issue/PR templates and a contribution guide.

## Decision points

- Hosted demo vs local-first tool? (affects auth, persistence, rate limits)
- Accuracy-first (calibrated ray tracing) vs teaching-first (visual clarity)?
- Keep the Rust core MIT, or split a separately licensed engine?
- Is real-time audio/RF output a goal, or is batch simulation enough?

## Sequencing

1. v0.2.x: CI verification, toolchain pin, and docs alignment (property tests
   and the release smoke test have shipped).
2. v0.3: multi-bounce/diffraction behind a path cap, plus benchmarks. (The
   multi-bounce/diffraction work landed earlier; benchmarks remain.)
3. v0.4: API/export and persistence if the product direction requires them.
