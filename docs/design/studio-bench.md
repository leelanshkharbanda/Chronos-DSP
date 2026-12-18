# Studio design record: the measurement bench

18 December 2026. Astra replaced the first concept under the project owner's
delegated design authority. This is the reviewed design direction, not a
new user signoff. Source records: `549603b`
(`docs/wayfinder/measurement-bench/DECISION.md`) and `40d5ae2` (its
`REVIEW.md`). The offline render review checked light and dark at 1280×800
and 1600×1000; sample data came from a real native saved lab but the review
used an SVG stage and simulated storage/worker state. It was not production
interaction, WebGL, physical-device or participant evidence.

The lab should lead with TX, RX, the route and the frame the person can edit.
Reserve the largest uninterrupted area for the stage. Keep Play, Step, tick
and seconds together. Keep camera controls on the stage. Put exact object
properties near selection, and plots with their equivalent table in a
resizable dock. Comparison names changed inputs before showing deltas. Local
projects, recovery and study ledgers are separate views with durable identity.

| Placement | Decision | Production check to repeat |
| --- | --- | --- |
| Keep on bench | Play/Pause, Step, selected tick, Pin, Compare, Undo/Redo and stage projection/Fit. | [Measurement bench](../../scripts/e2e_measurement_bench.mjs) and [Studio](../../scripts/e2e_studio.mjs). Pause and compare at the same tick. |
| Move to context | Exact scene values and advanced radio in Properties; waveform, cursor, equivalent table, freeze and export in Evidence; project cases and versions in Projects. | [World editing](../../scripts/e2e_world_authoring.mjs), [wave evidence](../../scripts/e2e_wave_evidence.mjs), [local projects](../../scripts/e2e_local_projects.mjs). |
| Move off the main stage | Changed-input comparison, ordered studies with Stop/resume and recovery as a separate project. | [Measurement bench](../../scripts/e2e_measurement_bench.mjs) and [local sweeps](../../scripts/e2e_local_sweeps.mjs). |
| Retire inside private bench | Duplicate global controls, duplicate export entry points, separate marketing and metric-card grid, overlays that obscure transport. Keep legacy demo controls on its own route. | [Workbench parity](../../scripts/e2e_studio.mjs) plus native bench view. Check that removal does not hide data or break legacy routes. |

Check these eight states at both composition widths and in both themes:

1. **Empty:** new install with no local projects; start a lab or create one.
2. **Loading:** native handshake or frame pending; no fake value or false readiness.
3. **Paused bench:** stage, exact tick, properties and real evidence agree.
4. **Editing/dense:** narrow view retains transport and exposes Properties as
   a focusable overlay; stage and dock can resize, wall coordinates remain readable.
5. **Comparison:** pinned and active differ; show path changes, input identity
   and distinct measurements rather than one blended power number.
6. **Invalid/unavailable:** newer or invalid project file, unsupported measurement,
   stale trace and WebGL fallback are not labelled zero or complete.
7. **Recovery:** saved and interrupted revisions have separate previews;
   recovery preserves the original.
8. **Partial or stopped sweep:** completed rows, failure reason, Stop and Resume
   stay available without claiming unrecorded results.

The compact viewport is a layout check. Record actual browser zoom, keyboard
focus and WebGL mode separately. An independent student and engineer still
need to try the task on physical targets with no coaching. Browser automation
and a screenshot matrix do not satisfy that gate.
