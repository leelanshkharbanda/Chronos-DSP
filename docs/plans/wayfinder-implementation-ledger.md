# Wayfinder implementation and evidence ledger

Source: [Wayfinder map #103](https://github.com/leelanshkharbanda/Chronos-DSP/issues/103) and [owner implementation handoff](https://github.com/leelanshkharbanda/Chronos-DSP/issues/103#issuecomment-7839857020).
Baseline: Chronos-DSP 3.2.0, `752e6d11b35166e957f37fb277104995b4955209`.

This is a delivery checklist, not a new product spec. Issue decisions describe scope, not shipped behavior.
No check is accepted until an evidence link identifies the tested commit, entry point, observed result, platform/engine where applicable, and any unmet gate.

## Order and acceptance gates

- **A foundations:** selected frame and clock ([#104](https://github.com/leelanshkharbanda/Chronos-DSP/issues/104#issuecomment-7839818739)), effective settings ([#105](https://github.com/leelanshkharbanda/Chronos-DSP/issues/105#issuecomment-7839820123)), and ownership ([#119](https://github.com/leelanshkharbanda/Chronos-DSP/issues/119#issuecomment-7839828106)). Do a failing user-level reproduction first.
- **UI approval:** draft the whole workflow, both themes and accessibility states in parallel with A. Review it with the owner before implementing the redesign. The approval alone does not prove usability.
- **B wall milestone:** the measurement contract, portable baseline/edited cases, shared-frame CLI and student/engineer replay on a second machine. This is not the full lab.
- **C and D:** after B, finish project recovery/authoring separately from independent propagation/receiver validation. Coverage requires tested multi-source behavior.
- **E:** extend tested single-run replay to sweeps. Capacity evidence needs representative E/D workloads and installed builds.
- **F:** trial packaging early. Final release qualification needs signed offline install, upgrade, recovery and rollback on Apple silicon macOS, Windows x64 and Linux x64. Dev runs, cross-builds and skipped native tests do not establish those claims.

Only use small, tested checkpoints on the dedicated integration branch. No release, deployment, default-branch push, or planning-issue state change follows from this ledger.

## Checklist

The acceptance text follows the owner handoff. B spans A03–A05. Q tracks release-wide checks. Pending rows are not claimed as complete.

### A / fair comparison (A03–A05 form milestone B)

- [ ] **A01 Stop time while editing.** Reproduce tick 7 in LiveView. Pin the actual frame, including its world and noise seed. Keep it fixed through wall edits, radio changes and Undo. Make Step advance exactly once. The only intended difference between the two cases is the wall. Undo restores the original samples.
  - Owner: SimServer, SimLive. Depends on: —. Decisions: [#104](https://github.com/leelanshkharbanda/Chronos-DSP/issues/104#issuecomment-7839818739). Evidence: pending.
- [ ] **A02 Resolve inputs once.** Record all effective settings and their units. Decide how older URLs and clients retain their defaults. Reject or explain unsupported options. Carry the carrier, modulation and delay scaling into each supported rerun. A settings matrix covers omitted, explicit, invalid and unsupported values. Matching inputs produce the same noise floor.
  - Owner: RunState, Scenario, adapters. Depends on: —. Decisions: [#105](https://github.com/leelanshkharbanda/Chronos-DSP/issues/105#issuecomment-7839820123), [#119](https://github.com/leelanshkharbanda/Chronos-DSP/issues/119#issuecomment-7839828106). Evidence: pending.
- [ ] **A03 Explain each result.** Separate path power, measured block power and noise. Identify the receiver, paths used, seed, tick, engine and model version. Explain what Auto actually uses. One path, cable loss, multipath cancellation and noise-only examples each state the expected quantity and tolerance.
  - Owner: Channel.Physics, SimFrame, Sim. Depends on: A02. Decisions: [#106](https://github.com/leelanshkharbanda/Chronos-DSP/issues/106#issuecomment-7839821098). Evidence: pending.
- [ ] **A04 Replay both versions.** Capture baseline and edited world in a portable file. Restore the chosen tick on another laptop. Use one render for headless metrics, matching complex samples and a readable report. Reopen offline. Compare each overlapping sample at export precision. A changed wall must change the reproduced path set.
  - Owner: Project file, headless runner. Depends on: A01–A03. Decisions: [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607). Evidence: pending.
- [ ] **A05 Teach the exercise.** Provide an Open field walkthrough, known wall position, expected path changes and an explanation of why metrics differ. Include a command-line rerun and a downloadable worked example. A student and an engineer independently explain the change and reproduce both cases without help.
  - Owner: Lab example, docs. Depends on: A01–A04; 2 installations; user trials. Decisions: [#111](https://github.com/leelanshkharbanda/Chronos-DSP/issues/111#issuecomment-7839824830). Evidence: pending.

### UI / studio workflow and design approval

- [ ] **UI01 Review the design before building.** Map first launch, guided lab, freeform edit, run, compare, sweep, reopen and recovery. Show the full workflow at laptop and large-display sizes. Inventory existing controls and mark each to keep, relocate or remove. Obtain design approval before building the redesign. Include both themes, keyboard order, loading, empty, error, recovery and dense-result states.
  - Owner: Studio workflow, shared tokens. Depends on: Design review then owner approval; can start with A. Decisions: [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090), [#111](https://github.com/leelanshkharbanda/Chronos-DSP/issues/111#issuecomment-7839824830), [#112](https://github.com/leelanshkharbanda/Chronos-DSP/issues/112#issuecomment-7839825680). Evidence: pending.
- [ ] **UI02 Give projects a starting point.** Offer New, Open, Recent, Recover and guided labs. Make the last saved state, current project, active variant, engine and offline status clear. Explain broken or incompatible files without overwriting them. A first-time student finds the wall lab. A returning engineer opens a specific variant and recovers a newer autosave without losing the original.
  - Owner: Project entry, persistence. Depends on: UI01; C01. Decisions: [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.
- [ ] **UI03 Organize the studio around the experiment.** Keep a large central stage, contextual inspector and resizable plots. Group Play, Pause, Step, tick, Pin and Undo where they remain visible. Consolidate export actions. Keep advanced radio options discoverable in the same workspace. Switch between guidance and advanced controls without resetting the scene. Selecting a wall or node reveals its properties. Panel sizes and focus survive a tick and a view change.
  - Owner: Studio, stage, inspector, plots. Depends on: UI01; A01. Decisions: [#112](https://github.com/leelanshkharbanda/Chronos-DSP/issues/112#issuecomment-7839825680), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.
- [ ] **UI04 Keep the scene readable.** Prioritize selected geometry and paths. Reveal labels, loss details and optional overlays on demand. Use shape and text as well as color. Provide Fit, clear selection, keyboard movement and inspector equivalents. With a dense wall layout, locate a transmitter, explain a blocked path and edit an exact height without losing the camera. Repeat in 2D.
  - Owner: SceneEdit, stage adapters. Depends on: UI01; C02–C03. Decisions: [#112](https://github.com/leelanshkharbanda/Chronos-DSP/issues/112#issuecomment-7839825680), [#115](https://github.com/leelanshkharbanda/Chronos-DSP/issues/115#issuecomment-7839834409), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.
- [ ] **UI05 Make plots inspectable.** Use synchronized tick cursors, explicit axes, units, accessible tables, freeze, zoom, reset and export. Label the active receiver and distinguish estimates from observations. Keep zero, missing, unsupported and stale values distinct. A user identifies the same sample in a plot, table and export. A frozen plot stays frozen during live updates and makes its tick visible.
  - Owner: Telemetry/plots, exports. Depends on: UI01; A03–A04. Decisions: [#106](https://github.com/leelanshkharbanda/Chronos-DSP/issues/106#issuecomment-7839821098), [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.
- [ ] **UI06 Create a comparison workspace.** Show pinned and current variants, changed inputs, aligned ranges, labelled deltas and receiver identity. Let users return to either scene. Warn about mismatched quantities, seeds and bounds. A user explains the two wall-power deltas, detects a changed seed, and returns to the original scene with the camera and selection intact.
  - Owner: Comparison, project snapshots. Depends on: UI01; A04. Decisions: [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.
- [ ] **UI07 Design sweep and failure states.** Preview cases and cost. Show queued, running, cancelled, failed, partial and complete work. Keep Stop accessible. Offer recovery for interrupted runs, unavailable native DSP, failed exports and unsaved work. Cancel a sweep, restart the app, resume it and locate one failed case. Users can explain what was saved, what failed and how to retry.
  - Owner: Sweep, recovery and UI. Depends on: UI01; C01; E02. Decisions: [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#116](https://github.com/leelanshkharbanda/Chronos-DSP/issues/116#issuecomment-7839854795), [#117](https://github.com/leelanshkharbanda/Chronos-DSP/issues/117#issuecomment-7839855585), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.
- [ ] **UI08 Verify both themes and accessibility.** Use shared design tokens for light and dark UI, charts and stages. Check readable numerical precision, units, contrast, colorblind-safe encodings, reduced motion, screen-reader labels and keyboard focus. Test a compact laptop and a large display. Record student and engineer walkthroughs for launch, editing, plots, sweeps, recovery and comparison. Include keyboard-only and screen-reader paths. Fix and repeat failed tasks before release.
  - Owner: Tokens, keyboard, assistive testing. Depends on: UI02–UI07; student/engineer trial. Decisions: [#112](https://github.com/leelanshkharbanda/Chronos-DSP/issues/112#issuecomment-7839825680), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.

### C / project durability and authoring

- [ ] **C01 Protect saved work.** Add named local projects, notes, variants, Save As, autosave and backups. Keep projects separate from the evictable scene store. Track dirty state for experiment settings as well as saved geometry. A forced exit, disk-full error or interrupted migration leaves a recoverable copy. A newer file opens safely or explains incompatibility.
  - Owner: Project file, autosave and backup. Depends on: A01–A04. Decisions: [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949). Evidence: pending.
- [ ] **C02 Author a world.** Start blank or from a scenario. Support exact coordinates, dimensions, floor scale, wall materials, node types, antenna settings and motion. Decide which floor-plan formats earn support. Create the exercise without a built-in scenario. Invalid geometry is explained before it can replace a valid world.
  - Owner: SceneEdit, World, inputs. Depends on: A01; A04. Decisions: [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#112](https://github.com/leelanshkharbanda/Chronos-DSP/issues/112#issuecomment-7839825680). Evidence: pending.
- [ ] **C03 Make editing predictable.** Align preview with commit. Preserve camera, selection and panel state across ticks. Reconcile keyboard shortcuts, add redo, and define reset, revert and pause separately. Repeat an edit by pointer, keyboard and numeric entry. Switch stages, undo and redo without a position jump.
  - Owner: SceneEdit, PanelEdit, stage adapters. Depends on: C02. Decisions: [#112](https://github.com/leelanshkharbanda/Chronos-DSP/issues/112#issuecomment-7839825680), [#119](https://github.com/leelanshkharbanda/Chronos-DSP/issues/119#issuecomment-7839828106). Evidence: pending.
- [ ] **C04 Support different laptops.** Test keyboard navigation, focus order, screen-reader descriptions, tabular results, contrast, zoom, reduced motion and loss of WebGL. Keep height-aware 2D usable. Complete the first lab with no mouse and with WebGL disabled. Restore focus and recover after a stage failure.
  - Owner: Studio, stage and assistive testing. Depends on: UI01; C02–C03. Decisions: [#112](https://github.com/leelanshkharbanda/Chronos-DSP/issues/112#issuecomment-7839825680), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.

### D / scientific models

- [ ] **D01 Validate propagation.** Write independent cases for distance, power scaling, wall transmission, reflection phase, grazing edges, multiple blockers, Doppler, path delay and statistical profiles. Record path caps, material assumptions and limitations. Each claim links to its derivation, expected value, tolerance and native and fallback results. Keep illustrative models visibly labelled.
  - Owner: Channel, DSP reference and native. Depends on: A03–A04. Decisions: [#106](https://github.com/leelanshkharbanda/Chronos-DSP/issues/106#issuecomment-7839821098), [#110](https://github.com/leelanshkharbanda/Chronos-DSP/issues/110#issuecomment-7839823966). Evidence: pending.
- [ ] **D02 Develop the receiver.** Separate raw block BER from timing-aligned results. Cover integer and fractional delay, phase, training, equalization, edge samples and noise. Keep the existing raw QPSK and QAM-only correction contracts. Reproduce a noise-free delay, an interference null and a seeded noise curve. Report bits counted, discarded intervals and uncertainty.
  - Owner: Modem, DSP, Sim. Depends on: A03–A04; reference fixtures. Decisions: [#106](https://github.com/leelanshkharbanda/Chronos-DSP/issues/106#issuecomment-7839821098), [#113](https://github.com/leelanshkharbanda/Chronos-DSP/issues/113#issuecomment-7839826508). Evidence: pending.
- [ ] **D03 Model more than one radio.** Choose a transmitter and receiver explicitly. Distinguish a shared waveform from independent sources, interference and serving-transmitter selection. Track gains and power per source. Swapping node names preserves the physical result. Two-source and two-receiver cases report which signals contributed.
  - Owner: World, SimFrame, Channel, DSP. Depends on: A03–A04; reference fixtures. Decisions: [#106](https://github.com/leelanshkharbanda/Chronos-DSP/issues/106#issuecomment-7839821098), [#114](https://github.com/leelanshkharbanda/Chronos-DSP/issues/114#issuecomment-7839827280). Evidence: pending.
- [ ] **D04 Qualify spatial estimates.** Document what the floor map approximates. Agree on sampled height, wall crossings, bands, noise and handoff. Align 2D and 3D grids, probes, visibility and baseline comparisons. All 4,096 cells agree across stages. Compare selected probes with receiver calculations and disclose differences by model.
  - Owner: Scene model, stage adapters. Depends on: D01, D03. Decisions: [#110](https://github.com/leelanshkharbanda/Chronos-DSP/issues/110#issuecomment-7839823966), [#114](https://github.com/leelanshkharbanda/Chronos-DSP/issues/114#issuecomment-7839827280), [#115](https://github.com/leelanshkharbanda/Chronos-DSP/issues/115#issuecomment-7839834409). Evidence: pending.
- [ ] **D05 Extend the lab library.** Ship short, versioned exercises for free space, materials, interference, motion, timing, noise and coverage. Include expected trends, exceptions and questions a learner can answer. Each exercise opens offline and has a reproducible headless reference. A model change requires an explanation before updating reference values.
  - Owner: Local lab library, runner and docs. Depends on: A05; D01–D04. Decisions: [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607), [#110](https://github.com/leelanshkharbanda/Chronos-DSP/issues/110#issuecomment-7839823966), [#111](https://github.com/leelanshkharbanda/Chronos-DSP/issues/111#issuecomment-7839824830), [#113](https://github.com/leelanshkharbanda/Chronos-DSP/issues/113#issuecomment-7839826508), [#114](https://github.com/leelanshkharbanda/Chronos-DSP/issues/114#issuecomment-7839827280), [#115](https://github.com/leelanshkharbanda/Chronos-DSP/issues/115#issuecomment-7839834409). Evidence: pending.

### E / sweeps and scripted analysis

- [ ] **E01 Plan a sweep.** Choose variables, units, ranges, fixed values, replications and seed policy. Show the run count and resource estimate. Treat a history through time separately from a sweep across settings. A material and carrier sweep matches individual reruns in any execution order. Invalid combinations are reported up front.
  - Owner: Experiment planner, effective settings. Depends on: A04. Decisions: [#105](https://github.com/leelanshkharbanda/Chronos-DSP/issues/105#issuecomment-7839820123), [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607), [#116](https://github.com/leelanshkharbanda/Chronos-DSP/issues/116#issuecomment-7839854795). Evidence: pending.
- [ ] **E02 Run without losing progress.** Bound concurrent jobs and memory. Provide progress, cancellation, checkpoints, resume, partial results and per-case errors. Preserve interactive control while a sweep runs. Interrupt a run, resume it and verify there are no missing or duplicated cases. The studio still accepts Stop.
  - Owner: Execution, recording and cancellation. Depends on: E01; durability foundation. Decisions: [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#116](https://github.com/leelanshkharbanda/Chronos-DSP/issues/116#issuecomment-7839854795), [#117](https://github.com/leelanshkharbanda/Chronos-DSP/issues/117#issuecomment-7839855585). Evidence: pending.
- [ ] **E03 Compare and export.** Align plots by tick and receiver. Annotate changed settings, distinguish incompatible units and separate mixed walk segments. Offer tables, raw samples, summaries and a report with provenance. Recalculate a plotted delta from exported rows. Switching link-budget modes never averages linear power with dBm.
  - Owner: Comparison and export. Depends on: A04; D04; E01–E02. Decisions: [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607), [#115](https://github.com/leelanshkharbanda/Chronos-DSP/issues/115#issuecomment-7839834409), [#116](https://github.com/leelanshkharbanda/Chronos-DSP/issues/116#issuecomment-7839854795). Evidence: pending.
- [ ] **E04 Support scripts.** Document project import, a noninteractive run, output selection, schema versions, exit status and error messages. Keep existing HTTP, CSV and streaming clients compatible or provide migration steps. Run the example offline on a clean machine with no browser open. Verify invalid input, cancellation and version errors.
  - Owner: Headless entry point and migration docs. Depends on: A04; E01–E03. Decisions: [#105](https://github.com/leelanshkharbanda/Chronos-DSP/issues/105#issuecomment-7839820123), [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607), [#116](https://github.com/leelanshkharbanda/Chronos-DSP/issues/116#issuecomment-7839854795). Evidence: pending.

### F / desktop distribution

- [ ] **F01 Package each target.** Choose supported OS and processor combinations. Bundle the runtime, Phoenix assets and matching native library. Decide how the window or browser opens. Build, sign and verify installers for each supported target. Install on clean macOS, Windows and Linux machines without developer tools or Docker. Launch offline and run the wall comparison using the native engine.
  - Owner: Launcher, release build and smoke tests. Depends on: Trials can start with A; qualify after B–E. Decisions: [#107](https://github.com/leelanshkharbanda/Chronos-DSP/issues/107#issuecomment-7839821902), [#120](https://github.com/leelanshkharbanda/Chronos-DSP/issues/120#issuecomment-7839856443). Evidence: pending.
- [ ] **F02 Own the local process.** Handle loopback access, startup secrets, origin checks, port conflicts, second launches, sleep, restart and shutdown. Limit untrusted imports and avoid exposing local projects to anonymous visitors. A busy port or a missing native library yields a recovery action. Quitting stops the process. Local work stays private by default.
  - Owner: Launcher, local process and import boundaries. Depends on: A04; F01. Decisions: [#107](https://github.com/leelanshkharbanda/Chronos-DSP/issues/107#issuecomment-7839821902), [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#118](https://github.com/leelanshkharbanda/Chronos-DSP/issues/118#issuecomment-7839835423). Evidence: pending.
- [ ] **F03 Maintain installations.** Provide version checks, integrity verification, offline update, project migration, rollback, uninstall choices, dependency and license inventory, private diagnostics and a support path. Upgrade then roll back a saved project on every target. Confirm uninstall retains user data unless explicitly removed.
  - Owner: Updater, installer and support docs. Depends on: C01; F01–F02. Decisions: [#107](https://github.com/leelanshkharbanda/Chronos-DSP/issues/107#issuecomment-7839821902), [#108](https://github.com/leelanshkharbanda/Chronos-DSP/issues/108#issuecomment-7839822949), [#118](https://github.com/leelanshkharbanda/Chronos-DSP/issues/118#issuecomment-7839835423), [#120](https://github.com/leelanshkharbanda/Chronos-DSP/issues/120#issuecomment-7839856443). Evidence: pending.
- [ ] **F04 Set resource limits.** Benchmark small, dense and multi-receiver projects on named hardware. Record startup, input latency, frame time, memory, sweep throughput and cancellation. Publish supported sizes and truncation behavior. Verify long sessions and overload recovery. Treat the existing 100 ms tick cadence separately from measured input latency.
  - Owner: Runtime benchmark and capacity docs. Depends on: D03; E02; F01. Decisions: [#107](https://github.com/leelanshkharbanda/Chronos-DSP/issues/107#issuecomment-7839821902), [#114](https://github.com/leelanshkharbanda/Chronos-DSP/issues/114#issuecomment-7839827280), [#116](https://github.com/leelanshkharbanda/Chronos-DSP/issues/116#issuecomment-7839854795), [#117](https://github.com/leelanshkharbanda/Chronos-DSP/issues/117#issuecomment-7839855585). Evidence: pending.

### Q / release evidence and maintenance

- [ ] **Q01 Remove duplicated rules.** Document ownership for run settings, session time, received results, project files, scene editing and coverage. Migrate one behavior at a time. Delete its old path once callers and tests agree. Trace a new radio setting and a changed material. There is one owner of each rule and a test at the same interface callers use.
  - Owner: RunState, SimServer, selected result, SceneEdit owners. Depends on: A01–A03; observe ongoing C–E ports. Decisions: [#119](https://github.com/leelanshkharbanda/Chronos-DSP/issues/119#issuecomment-7839828106). Evidence: pending.
- [ ] **Q02 Make checks reproducible.** Pin the browser test dependency outside untracked tooling. Run token checks, warnings-as-errors, Elixir tests and coverage, Rust checks, native parity, studio tests and review. Add representative performance and installed-build checks. A clean checkout can reproduce the gates. A missing native run cannot count as native parity. Exercise the wall flow across two supported machines.
  - Owner: CI and installed evidence. Depends on: A04; finalize after C–F. Decisions: [#107](https://github.com/leelanshkharbanda/Chronos-DSP/issues/107#issuecomment-7839821902), [#109](https://github.com/leelanshkharbanda/Chronos-DSP/issues/109#issuecomment-7839833607), [#117](https://github.com/leelanshkharbanda/Chronos-DSP/issues/117#issuecomment-7839855585), [#120](https://github.com/leelanshkharbanda/Chronos-DSP/issues/120#issuecomment-7839856443). Evidence: pending.
- [ ] **Q03 Publish trustworthy guidance.** Reconcile the README, glossary, older roadmap, architecture notes, shortcuts, error help and examples with shipped behavior. Document file compatibility, supported models, limits and changes. A reader can install, compare, script a rerun, recover a project and submit a redacted reproduction using only shipped documentation.
  - Owner: README, glossary, examples, support. Depends on: A–F shipped behavior. Decisions: [#111](https://github.com/leelanshkharbanda/Chronos-DSP/issues/111#issuecomment-7839824830), [#118](https://github.com/leelanshkharbanda/Chronos-DSP/issues/118#issuecomment-7839835423), [#119](https://github.com/leelanshkharbanda/Chronos-DSP/issues/119#issuecomment-7839828106), [#120](https://github.com/leelanshkharbanda/Chronos-DSP/issues/120#issuecomment-7839856443). Evidence: pending.
- [ ] **Q04 Decide when to ship.** Separate per-change checks from platform release trials. Assign responsibility for regressions and dependency updates. Repeat novice and engineer walkthroughs and record failure points. Release evidence covers install, recovery, modeling, replay, accessibility, load and upgrade on every supported target. No known silent result changes or data loss.
  - Owner: Release evidence owner. Depends on: UI08; C–F and Q01–Q03. Decisions: [#120](https://github.com/leelanshkharbanda/Chronos-DSP/issues/120#issuecomment-7839856443), [#121](https://github.com/leelanshkharbanda/Chronos-DSP/issues/121#issuecomment-7839877090). Evidence: pending.

## Evidence rules

- User-entry regressions: reproduce at the same interface first (existing LiveView, CLI or transport). Use unchanged geometry, units and seed except for the intentional factor. Contrast model estimates, sampled quantities and labelled limits.
- Per-change gates: token drift, formatting, warnings-as-errors, Elixir tests plus coverage for integration, Rust test/format/clippy, browser E2E, and independent review. Assert native availability before interpreting native parity.
- Keep raw transcripts, real project contents, machine-specific paths and diagnostic logs out of the public branch. Reference redacted results or committed fixtures only.
- Track numeric tolerances per model, tested OS versions and actual resources in the relevant work stream. Do not inherit an unrelated tolerance or advertise an untested workload.
## Reproduce the implementation checks

Start from an isolated checkout with the toolchain in `.tool-versions`.
On a clean machine, install Mix dependencies using `mix deps.get`. Local git
worktrees may link an existing immutable dependency source directory per
[AGENTS](../../AGENTS.md); keep build, Rust and scene output per worktree. Never
stage the dependency link or temporary output, and do not run `mix deps.get`
against someone else's linked dependency directory.

```sh
MIX_ENV=test mix tokens.check
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix test
MIX_ENV=test mix coveralls
cargo test --manifest-path native/chronos_dsp/Cargo.toml
cargo fmt --manifest-path native/chronos_dsp/Cargo.toml --check
cargo clippy --manifest-path native/chronos_dsp/Cargo.toml --all-targets --all-features -- -D warnings
MIX_ENV=test mix run --no-start --no-compile -e 'true = Chronos.DSP.Native.nif_loaded()'
```

For the browser suite, run the app separately with `MIX_ENV=test mix phx.server`
and run `node scripts/e2e_studio.mjs http://localhost:4001` from the same
checkout. Current Playwright provisioning is documented in the runner; pinning
it in checked-in reproducible tooling is Q02, not verified by a developer's
existing Playwright cache. Only one default test endpoint can own port 4001.
Confirm the endpoint belongs to the revision under test. Do not reuse a server
from another worktree as evidence. Run an independent standards/spec review
after assembling each code batch.
