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
   networking blocked. Use the
   [support reproduction checklist](DESKTOP-SUPPORT.md#match-and-replay-a-support-report)
   to match the report to its exact build. An empty production trust store
   **must** reject a manual update candidate. Signed upgrade and recovery
   remain separate release gates. Record actual names/versions/licenses of
   shipped components using the [notice gate](DISTRIBUTION-NOTICES.md).

### Apple silicon source checkpoint

On macOS 27.2.1 (arm64), exact revision
`bc857924ad11d1d2dd04b5e122cdef8f455e4c7b` passed with OTP 28.3.1 (ERTS 16.2),
Elixir 1.19.5 and Rust 1.89.0. Design tokens, repository formatting and the
warnings-as-errors build passed. The full suite and coverage run each passed
46 properties and 1,068 tests with no failures; coverage reached 83.7%.
Rust formatting, all eight release-profile tests and release-profile Clippy
(all targets and features, warnings as errors) passed offline.

The separate [Studio terminal harness](../scripts/e2e_studio.mjs) passed 74/74
assertions with zero console or page errors. It used pinned Playwright 1.65.2
and Chromium over loopback with the native DSP library required and loaded.

This is not installation, signing, clean-device or human-trial evidence.
The separate [unsigned c8f6887 Mac app trial](MACOS-TRIAL-INSTALL.md#successor-with-keyboard-world-editing-and-sweep-power-comparison) retains its own receipt.

### Follow a change to its owner

| Change | Actual Studio path | Owner and offline proof |
| --- | --- | --- |
| Change the carrier, paused | **Properties → Controls → Carrier**. The selected tick is fixed; record the exact Hz. | [SimLive](../lib/chronos_web/live/sim_live.ex) translates the input; [RunState](../lib/chronos/run_state.ex) validates and resolves settings; [SimServer](../lib/chronos/sim_server.ex) owns selected state. Save the variant. [Project](../lib/chronos/project.ex) and [CLI](../lib/chronos/cli.ex) replay the frozen carrier, tick and receiver. Assert JSON settings and matching CSV values/units. |
| Change a wall material, paused | **Properties → Scene & Walls**. Choose the wall's material without moving it or changing the tick. | [PanelEdit](../lib/chronos/panel_edit.ex) guards the edit; [World](../lib/chronos/world.ex) holds the material ID; [Material](../lib/chronos/material.ex) describes illustrative loss. Save a second case; render both from the CLI, then run a bounded material/carrier sweep and compare its raw row to the corresponding individual run. |
| Compare, freeze, export | Pin the actual case; open **Compare** then the Evidence data table and export. | [SimFrame](../lib/chronos/sim_frame.ex) supplies the selected observations. [Frame-consumer browser tests](../scripts/e2e_frame_consumers.mjs) and [waveform tests](../scripts/e2e_wave_evidence.mjs) keep plot, table and CSV attributable. Show missing/incompatible quantities explicitly. |
| Interrupt a save | Edit one input after manual Save; compare versions, recover as a copy and reopen original. | [Project Store](../lib/chronos/project/store.ex) owns commit publication and recovery. [Local project browser test](../scripts/e2e_local_projects.mjs) observes real independent IDs and exports. Do not replace the manual save implicitly. |

## Real assistive-runtime check

On Debian 13.7 x86-64, actual Firefox ESR 153.5.1 and Orca 48.1 used a
fresh authenticated native Studio in a loopback-only environment.
The verification drove real keyboard input and observed the speech
requests accepted by Speech Dispatcher 0.12.0 with its dummy output.
It did not use a human participant, a hardware speaker, a simulated
DOM focus event, VoiceOver or NVDA.

Firefox's accessibility mapping for a pre-mounted `role=status`
announcer produced the intended text but Orca suppressed the first
updates. The accepted neutral, pre-mounted live region uses explicit
polite/atomic semantics without that status-bar mapping. The same
test then confirmed “Pinned Open field at tick 7.”, “Baseline cleared.”,
and the guided “Pinned Open field at tick 7. Next: Add concrete wall.”
It verified that the toolbar retained focus, the guided control moved
focus to “Add concrete wall,” and the comparison still exposed “What
changed?” and its power evidence. Repeated clear and pin operations
were each accepted once. This qualifies the tested runtime behavior
only.

To repeat the assistive check, use a fresh user/browser profile with Orca
and Firefox ESR enabled and run `./bin/chronos-studio` from the tested native
Linux release on loopback. Start **One wall, same tick** at tick 7 and use
only Tab and Enter:

1. Use the toolbar's **Pin baseline**; verify the spoken confirmation and
   that focus stays on the same control, now **Clear pin**. Clear it and
   verify the spoken confirmation again.
2. Use **Pin baseline for this lab**. Verify the distinct name, confirmation
   and next-action instruction. The actual focused control should now
   be **Add concrete wall**. Activate it and **Compare**. Find **What changed?**
   and the units in **Power evidence**.
3. Clear and pin again on the same frame. Confirm the message is announced
   without advancing time or swallowing an equal repeat. Record the actual
   runtime, browser and screen reader versions and the observed speech,
   not just an accessibility-tree snapshot.

The independent Linux package used the same three product source files
as the composed Orca fix: the root layout
(`0668d0dc…`), `SimLive` (`4fb37482…`), and browser script
(`3ddea9d5…`). The recorded live served script matched the verified
package file. Do not substitute this test for the student and engineer
walkthroughs, or treat Firefox+Orca as a claim about other assistive
stacks.

### Studio comparison focus at real Firefox zoom

Tested the built-in One Wall lab with native Studio, Firefox ESR 153.5.1 and
Debian 13.7 x86-64. A disposable Xvfb display and browser profile used the
normal private launcher on loopback. With the native window held at
1,380×920, real Firefox keyboard zoom changed the CSS viewport from
1,380×835 to 690×418 and device-pixel ratio from 1 to 2. Both browser
profiles recorded full-page zoom 2.0; a smaller viewport or device-scale
emulation was not substituted.

Both themes reproduced hidden comparison focus at 200% on the unchanged
`930eccc` package: the heading stayed above the viewport, and Back to bench
put focus below it. The follow-up canary paired the same native runtime with
the exact app.js from product revision `5ac5f5b`. Both installed and served
bytes matched SHA-256
`3f94955d88651dd4c5b1bb46bf1723e101ea27827003b3fb1dbcec00d46767ad`.

Keyboard-only Start, Pin, Add concrete wall, Compare and Back to bench
passed in both themes at both zoom levels. At 200%, the heading was visible
and center hit-testing succeeded at y 105.3–134.3, below the toolbar. Back
to bench and Open active frame returned to the visible guide Compare control
at y 198.3–219.3. The tested controls and tables did not overflow
horizontally, Escape returned focus from Properties, and the result stayed
at tick 7: pinned −44.09 dBm, active −57.38 dBm, delta −13.29 dB. This
browser test is separate from the Orca speech trial above; it is not
screen-reader use at zoom or a human walkthrough. UI08 remains open.

## Gates not satisfied by the recorded trials

No physical clean-device minimum, signed production upgrade or
independent student/engineer walkthrough is asserted here. Keep development
builds, virtual machines, unsigned install/rollback, and default-browser/
screen-reader observations labelled separately. For current exact trials see
[Desktop trials](DESKTOP-TRIAL.md) and the package-specific records.
