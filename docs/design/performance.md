# Performance Targets and Caching — Design Lock

Status: locked · issue #22 · 2026-12-06

This is the settled performance design for Chronos, transcribed from the #25
research baseline (`docs/research/perf-baseline.md`, branch
`research/perf-baseline`) and the measurements taken in this change. It locks
what "fast enough" means, how performance is measured, which caches exist, and
what is deliberately not optimized. The decision record is
[ADR 0004](../adr/0004-performance-targets.md).

**Honesty note.** Every number below was measured locally on an
Elixir 1.20.1 / OTP 29, 8-scheduler macOS/arm64 laptop. CI pins
Elixir 1.19.5-otp-28 / Erlang 28.3.1 (`.tool-versions`), so local numbers are
**indicative** and the pinned CI toolchain is the authority for any gate. The
research doc's caveats (p95 tails on filesystem-bound measurements, n=1 for the
100k-tick and history cases) apply throughout.

## Scope

Locked in this design:

1. Targets for frame render latency, concurrent-session capacity, API request
   cost, and the scene list.
2. The shape of the benchmark suite and the regression thresholds.
3. The caching architecture decisions (what is cached, where, and how it is
   invalidated).
4. The rejected and deferred optimizations, with reasons.

## 1. Targets

### 1.1 Frame render latency

Baseline (orbit, t = 1.0 s, 1 tx / 1 rx / 2 walls): `SimFrame.from_world/2`
was **458 µs** median in the research run and **449 µs** re-measured in this
worktree. The DSP snapshot alone was ~52% of it.

**Target: orbit `from_world/2` median ≤ 1.0 ms** (the gate in §6). The
dashboard runs at 10 fps, i.e. a 100 ms frame budget, so 1 ms is ~1% of the
budget: this is a regression alarm, not a UX limit. After this change the
median is **263 µs** on the final local run (234–263 µs across runs), ~41%
below the 449 µs baseline.

### 1.2 Concurrent-session capacity

The baseline contains **no concurrent-load measurement**; inventing a session
count would be dishonest. The lock is instead expressed through the per-frame
CPU budget that capacity follows from:

- one frame at 10 fps costs at most 10 ms of CPU per second per session, so a
  **1 ms frame budget sustains ≥ 100 sessions per scheduler** by arithmetic
  (1 s ÷ 1 ms ÷ 10 fps);
- on the 8-scheduler reference machine that is a **planning ceiling of ≥ 800
  sessions**, before LiveView, JSON encoding, or I/O.

That ceiling is arithmetic on the measured per-frame cost, not a load test. A
concurrent-session benchmark is deferred (§5); the capacity claim rises and
falls with the frame-latency gate in §6.

### 1.3 API request cost

From the research proposal, re-checked locally:

| Path | Target |
|---|---|
| `SimFrame.metrics_and_dsp/2` (JSON API) orbit median | ≤ 0.9 ms |
| `SimFrame.metrics/2` (CSV row) orbit median | ≤ 0.45 ms |
| History worst case, 1000 rows | ≤ 500 ms |
| `stepped_world`, 100k ticks | ≤ 50 ms |

History is dominated by 1000 × `metrics/2` (182 ms researched, 156–179 ms
local); stepping itself is 0.13 µs/tick (13 ms for 100k).

### 1.4 Scene list

`SceneStore.list/0` was 0.56 / 2.90 / 5.69 ms at N = 10 / 50 / 100 in the
research run (461 / 2844 / 5567 µs re-measured), i.e. ~57 µs per scene and
linear in N. The research doc says to tighten the N=100 budget toward
**≤ 2 ms** once a cache lands.

**Target: `list/0` at N=100 ≤ 2 ms warm.** After this change: **119 µs** warm
(60 / 78 / 119 µs at N = 10 / 50 / 100); the first call after a directory
change is ~4.2 ms cold (three runs: 4281 / 4182 / 4165 µs).

## 2. Benchmark suite shape

The research proposal is adopted as the canonical shape, not yet fully built:

- **Canonical suite (deferred):** Benchee-based `mix benchmark` with a
  `benchmarks/` directory, JSON export for trend tracking, and
  `{:benchee, "~> 1.3", only: :dev, runtime: false}`. Not added here: it is a
  dev dependency plus an alias, and the zero-dependency scripts already cover
  the gate.
- **Current suite (this change):**
  - `scripts/perf_baseline.exs` — the full measurement (frames, paths,
    export stepping, history, scene list, NIF vs reference).
  - `scripts/perf_gate.exs` — the same key measurements with pass/fail
    thresholds (§6).
- **Scenarios** (research proposal, for the eventual Benchee suite): `orbit`
  and `open_field` at t = 0/1/10 s; an 8-wall scene for MultiBounce; R = 1 and
  R = 4 receivers (the path multiplier); the frame trio
  (`from_world` / `metrics_and_dsp` / `metrics`); `paths_for_rx` alone; export
  stepping at 1k/10k/100k ticks plus the 1000-row history; `SceneStore.list/0`
  at N = 10/50/100; and NIF vs reference throughput.
- **CI integration (deferred):** a scheduled nightly job on the pinned
  toolchain that also builds the NIF, runs the suite as JSON, and compares
  against committed thresholds. PR CI stays fast. This is a follow-up
  decision; the thresholds need re-measurement on CI hardware first.

## 3. Measured results after #22

Local, median, same harness and scenarios as the baseline. "Before" is this
worktree before the change; research-run values are within run variance.

| Measurement | Before #22 | After #22 |
|---|---|---|
| orbit `from_world/2` | 449 µs | **263 µs** (234–263 across runs) |
| orbit `metrics_and_dsp/2` | 421 µs | **234 µs** |
| orbit `metrics/2` | 168 µs | **153 µs** |
| DSP snapshot (`metrics_and_dsp − metrics`) | ~239–253 µs | **~75–81 µs** |
| orbit `Sim.render` | 108 µs | 109 µs (unchanged) |
| channel paths per frame (R receivers) | **2R + 1** computations | **2R** computations |
| open_field `from_world/2` | 388 µs | **218 µs** |
| `SceneStore.list/0` N=10/50/100 | 461 / 2844 / 5567 µs | **60 / 78 / 119 µs** warm |

The path count is the structural part of the win: the duplicate computation
for `path_count` is gone, and `Sim.render/4` consumes the same paths the
metrics pass already computed. The harness's "path recomputation" line is a
static `2R+1` formula, so it keeps printing 45 µs; the real call count is 2R,
and the orbit `from_world` delta (~15–17 µs) is the measured effect of the one
removed call.

## 4. Caching architecture decisions

### 4.1 Channel paths: frame-scoped memoization

- **What:** an explicit cache map keyed by `{rx_id, opts}` threaded through
  `from_world/2`; `Sim.render/4` accepts precomputed paths per receiver.
- **Scope:** one frame. A `World` is immutable, so entries cannot go stale and
  there is no invalidation problem, no TTL, and no cross-request state.
- **Why not the process dictionary:** implicit state that leaks across calls
  and tests; threading the map keeps the data flow visible and concurrent
  frames independent.
- **Why the display cap (64) and DSP cap (32) stay distinct entries:**
  `Channel.MultiBounce` prunes candidate sequences by `max_paths`, so a
  32-capped result is not necessarily a prefix of the 64-capped one. Sharing
  them would change rendered output.

### 4.2 Spectrum: no cache, an FFT

`SimFrame.spectrum/2` uses an iterative radix-2 Cooley–Tukey FFT for
power-of-two counts and keeps the exact naive DFT otherwise. The frame uses 64
points (`min(128 waveform samples, 64 display points)`), so the FFT path is the
one that runs. Nothing is cached: the transform is now cheap enough that a
cache would cost more in invalidation than it saves.

### 4.3 Scene list: directory-keyed cache in `:persistent_term`

- **What:** `SceneStore.list/0` stores `{fingerprint, scenes}` in
  `:persistent_term` under `{Chronos.SceneStore, :list_cache, dir}`.
- **Key:** the directory fingerprint `{mtime (posix), sorted entry names}`.
  Adds, deletes, and renames change the entry names even within the same mtime
  second.
- **Invalidation:** `create/1`, `save/1`, and `delete/1` erase the entry after
  every operation, so store writes are never missed even inside one mtime
  second.
- **Limitation (documented in the moduledoc):** an out-of-band *in-place edit*
  of an existing scene file is only observed once the directory changes again.
  The store owns its directory; writes go through this module.
- **Why `:persistent_term`:** reads are copy-free and the entry changes only
  on a cache miss, so the global-GC cost of a put is paid rarely. ETS would
  copy the whole scene list out on every read.

### 4.4 Deliberately not cached

Frames (world + tick + options change constantly; a 0.26 ms recompute is
cheaper than invalidation), export stepping (12.7 ms for 100k ticks, inside the
50 ms gate), and individual `SceneStore.get/1` reads (one file, ~40 µs, no
repeated-read hotspot).

## 5. Rejected and deferred

| Option | Status | Reason |
|---|---|---|
| GPU offload of the spectrum/DSP | rejected | A 64-point FFT is tens of µs; transfer and a GPU runtime would dwarf it, and there is no GPU in the deployment target. |
| SIMD in the Rust NIF | deferred | The NIF render is 109 µs of the frame; the Elixir-side DSP snapshot and packing dominate. Needs a profile showing the NIF inner loop binds before adding complexity. |
| Direct term passing / avoiding the packed binary boundary | deferred | Paths already cross as one packed binary; per-path decoding is small next to the FFT win. Revisit after a profile. |
| Benchee benchmark suite | deferred | Dev dependency + alias; the zero-dependency scripts cover the gate today. The research proposal keeps the shape. |
| CI wiring of the gate | deferred | Thresholds must be re-measured on the pinned CI toolchain; shared PR runners are noisy. Follow-up decision. |
| Concurrent-session load test | deferred | Needs a load harness; capacity is currently arithmetic from the frame budget (§1.2). |
| Export stepped-world caching | deferred | 100k ticks = 12.7 ms and worst-case history = 156–182 ms, both inside the gates; cross-request caching needs invalidation on scenario/world edits. |
| `SimFrame` reuse | deferred | Frames depend on a mutable world, tick, and options; invalidation is harder than recomputing a sub-millisecond frame. |
| ETS scene cache | rejected | Copies the scene list on every read; `:persistent_term` reads are copy-free. |
| TTL-based scene cache | rejected | Time-based staleness with no relation to the actual writes; explicit invalidation is deterministic. |
| Per-file mtime cache for the scene list | rejected | A `File.stat` per scene costs ~21 µs locally, i.e. ~2.1 ms at N=100, almost the whole win of the directory-level key. |

## 6. Regression gate

`scripts/perf_gate.exs` is a zero-dependency smoke gate:

```sh
mix run scripts/perf_gate.exs
```

It exits non-zero when a threshold is exceeded. Thresholds (also in the
script, `PerfGate.Thresholds`):

| Measurement | Gate |
|---|---|
| orbit `from_world/2` median | ≤ 1000 µs |
| orbit `metrics_and_dsp/2` median | ≤ 900 µs |
| orbit `metrics/2` median | ≤ 450 µs |
| DSP snapshot (`metrics_and_dsp − metrics`) | ≤ 150 µs |
| orbit `paths_for_rx` (max_paths 64) median | ≤ 100 µs |
| `SceneStore.list/0` N=100 warm median | ≤ 2000 µs |
| `stepped_world` 100k ticks | ≤ 50 000 µs |
| NIF throughput (skipped if the NIF is not built) | ≥ 4 000 000 samples/s |
| NIF per-render p95 (skipped if not built) | ≤ 300 µs |

The thresholds are regression alarms with ~2× headroom or more over the
measured values, not UX limits: the DSP-snapshot gate is the one that guards
the FFT (the naive DFT would be ~239 µs), and the 2 ms scene-list gate is the
research doc's post-cache tightening (a lost cache returns to ~5.6 ms). It is
**not wired into CI** in this change; the pinned-toolchain job is a follow-up
decision (§2). The NIF checks skip rather than fail when the native library is
absent, so the gate runs on the Elixir reference fallback.

## 7. Honesty notes

- Local toolchain is OTP 29; CI pins OTP 28. Absolute numbers will differ.
- 100k-tick stepping is measured once (n=1); treat it as a point estimate.
- `list/0` after the cache is reported warm; the cold first call after a
  directory change is ~4.2 ms. Both are in §1.4.
- NIF throughput varies run to run (8.76–9.35 M samples/s across runs); the
  research doc records a 6.2–6.8× range over the reference.
