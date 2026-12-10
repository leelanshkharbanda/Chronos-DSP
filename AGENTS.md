# Chronos-DSP Agent Guide

Read `README.md`, `CONTRIBUTING.md`, `GLOSSARY.md`, and `docs/ARCHITECTURE.md` before changing core architecture. For multi-worker `meta/muse-ember-1.1` builds + `codex exec review` (`gpt-6.2-sol`, `high`), follow the global `external-orchestration` skill.

## Orchestration & Worktrees
- **Worktrees:** Symlink shared `deps` before running checks (`ln -sfn /Users/leelanshkharbanda/Chronos-DSP/deps .worktrees/<name>/deps`), and never stage/commit the `deps` symlink, `.audit/`, `priv/scenes/`, or `tools/`.
- **Worker scope:** Keep delegated `meta/muse-ember-1.1` edits to 1–3 files; instruct workers to apply edits only and return immediately without running `mix`, `cargo`, or `git` commands (orchestrator runs verification and commits).
- **Concurrency & deadlines:** `external-executors` dispatches `tools/call` concurrently (`max_workers=16`) with `standalone: true` and `timeout_seconds: 165` defaults (staying under Antigravity's `180s` MCP cutoff); use `run_batch`, parallel `run_opencode`, or backgrounded shell runs for concurrent slices.

## Chronos-DSP Invariants (Verified Lessons)
- **Design tokens (`mix tokens.check`):** Zero raw hex/rgb literals outside `scripts/tokens.json` generated blocks, zero `< 11px` CSS font sizes. Regenerate with `mix run scripts/tokens_gen.exs` after changing tokens.
- **LiveView morph safety:** `<.telemetry_panel />` MUST stay zero-assigns (never pass `frame={@frame}`). Preserve client UI state (`.is-selected`, `aria-pressed`, `<details open>`) via `phx-update="ignore"` or `onBeforeElUpdated` in `priv/static/app.js`. Use `push_patch(..., replace: true)` on high-frequency sliders, and test client markers via stable `window.__chronos*` state rather than ephemeral `data-*` attributes.
- **3D / 2D parity:** Keep Three.js Z-up unflipped `DataTexture` (`row / (N - 1)`) and Canvas `SimCanvas` on identical `64×64` endpoint grids, `boundsKey`, and wall-loss / coverage math (`three_heatmap.js`, `three_scene.js`, `sim_canvas.js`). Guard visibility before publishing coverage/handoff globals.
- **DSP & Link Budget contracts:** Keep the 1-tap ZF equalizer scoped to `[:qam16, :qam64]` (`Modem.qpsk_demodulate/1` tests raw un-equalized QPSK). Gate thermal noise/bandwidth/NF UX cleanly when `link_budget != :absolute` (`Physical` / `Normalized` ignore `kTB + NF`). Reject/clamp unknown or out-of-range URL imports safely.
- **Verification gates:** Before merging any wave, pass `mix tokens.check`, `MIX_ENV=test mix compile --warnings-as-errors`, `mix test`, `cargo test --manifest-path native/chronos_dsp/Cargo.toml`, `node scripts/e2e_studio.mjs`, and `codex exec review --base master -c model="gpt-6.2-sol" -c model_reasoning_effort="high"`.
