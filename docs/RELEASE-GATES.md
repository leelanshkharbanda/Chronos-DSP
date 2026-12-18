# Release evidence map

A feature working in a native trial is not evidence of a clean signed
installation, a lower supported OS version, or an unassisted human task. Keep
one record per exact bundle and target. Record the source revision, bundle
hash, runtime and native library versions, OS and CPU, browser and network
mode, commands, result, and unresolved limits. Do not reuse a status from
another revision or a different dependency lock.

| Owner role | Records and acceptance gates |
| --- | --- |
| Studio maintainer | Keep the [bench decision and control placement](design/studio-bench.md) current. Check visible errors, keyboard use, focus, rendering, comparison provenance and saved files against the actual package. |
| Simulation maintainer | Verify physics on independently derived references and both engines. Check selected tick, receiver, settings, order, units and tolerances in JSON, CSV and the Studio. Label illustrative models and unsupported cases. |
| Package maintainer per OS | Audit the exact shipped native and runtime files. Verify notices and byte digests, system-only startup, local-only access, clean shutdown, upgrade, rollback and uninstall data preservation. Do not describe unsigned trials as signed releases. |
| Release/signing owner | Approve distributor public-key pins, verify installer signatures and publish only after all target gates. Never accept a key bundled by an update candidate. Record the selected minimum version for each qualified target. |
| Test facilitator | Observe one student and one engineer independently on the [participant task](labs/one-wall/participant.md). Record actual device, accessibility setup, wrong turns and help. An automated browser test is not a participant. |

## Reproduce from source and from the package

1. Run the repository's [contribution gates](../CONTRIBUTING.md): tokens,
   formatting, warnings-as-errors, Elixir coverage and tests, Rust tests and
   lints, Studio browser QA and independent review. Record the exact source
   revision and lockfiles. Do not substitute a reference fallback for a
   required native test.
2. In a staged native package, run the [desktop startup checks](DESKTOP-TRIAL.md)
   with a fresh profile and no external network. Test a busy port, startup
   failure, second launch, save/import/recovery, and graceful shutdown.
3. Follow the [local Studio guide](STUDIO.md) and the [wall replay commands](HEADLESS.md).
   On the saved file, compare the selected tick and next ten against a
   second installation. Use the separate [one-wall verifier](../scripts/verify_wall_replay.py)
   for the supplied control fixture. Keep authored and golden evidence
   separate. Check real measured units before comparing numbers.
4. Preview, run, stop and resume a [sweep](SWEEPS.md). Confirm all original
   results remain and only missing rows execute. Check the
   [workload protocol](WORKLOAD-QUALIFICATION.md) for process, frame, latency
   and real-time soak evidence when present on the tested revision, not for
   a global capacity promise.
5. Verify a local [support preview and saved report](DESKTOP-SUPPORT.md) with
   networking blocked. An empty production trust store **must** reject a
   manual update candidate. Signed upgrade and recovery remain separate
   release gates. Record actual names/versions/licenses of shipped components
   using the [notice gate](DISTRIBUTION-NOTICES.md).

### Follow a change to its owner

| Change | Actual Studio path | Owner and offline proof |
| --- | --- | --- |
| Change the carrier, paused | **Properties → Controls → Carrier**. The selected tick is fixed; record the exact Hz. | [SimLive](../lib/chronos_web/live/sim_live.ex) translates the input; [RunState](../lib/chronos/run_state.ex) validates and resolves settings; [SimServer](../lib/chronos/sim_server.ex) owns selected state. Save the variant. [Project](../lib/chronos/project.ex) and [CLI](../lib/chronos/cli.ex) replay the frozen carrier, tick and receiver. Assert JSON settings and matching CSV values/units. |
| Change a wall material, paused | **Properties → Scene & Walls**. Choose the wall's material without moving it or changing the tick. | [PanelEdit](../lib/chronos/panel_edit.ex) guards the edit; [World](../lib/chronos/world.ex) holds the material ID; [Material](../lib/chronos/material.ex) describes illustrative loss. Save a second case; render both from the CLI, then run a bounded material/carrier sweep and compare its raw row to the corresponding individual run. |
| Compare, freeze, export | Pin the actual case; open **Compare** then the Evidence data table and export. | [SimFrame](../lib/chronos/sim_frame.ex) supplies the selected observations. [Frame-consumer browser tests](../scripts/e2e_frame_consumers.mjs) and [waveform tests](../scripts/e2e_wave_evidence.mjs) keep plot, table and CSV attributable. Show missing/incompatible quantities explicitly. |
| Interrupt a save | Edit one input after manual Save; compare versions, recover as a copy and reopen original. | [Project Store](../lib/chronos/project/store.ex) owns commit publication and recovery. [Local project browser test](../scripts/e2e_local_projects.mjs) observes real independent IDs and exports. Do not replace the manual save implicitly. |

## Gates not satisfied by the recorded trials

No physical clean-device minimum, signed production upgrade or
independent student/engineer walkthrough is asserted here. Keep development
builds, virtual machines, unsigned install/rollback, and default-browser/
screen-reader observations labelled separately. For current exact trials see
[Desktop trials](DESKTOP-TRIAL.md) and the package-specific records.
