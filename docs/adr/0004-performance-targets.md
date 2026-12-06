# Performance: frame-scoped path cache, FFT spectrum, directory-keyed scene list

Status: accepted

Chronos locks its performance targets from the #25 research baseline while
keeping the zero-dependency, teaching-first posture (design lock #22,
[docs/design/performance.md](../design/performance.md)). The decisions:

- **Targets are regression alarms, not UX limits.** The dashboard's 10 fps
  frame budget is 100 ms; a 1 ms orbit `from_world/2` median is ~1% of it.
  Capacity follows by arithmetic (≥ 100 sessions per scheduler at 10 fps),
  not by a load test, which is deferred. Local numbers are indicative; the
  pinned CI toolchain is the authority.
- **Channel paths are memoized for one frame**, keyed by `{receiver, options}`,
  in an explicit map threaded through `SimFrame`; `Sim.render/4` accepts the
  precomputed paths. This removes the duplicate `path_count` computation
  (2R + 1 → 2R calls). The display cap (64) and DSP cap (32) stay separate
  entries because `MultiBounce` prunes by `max_paths`.
- **The DSP spectrum uses a deterministic radix-2 FFT** for power-of-two
  counts, with the exact naive DFT kept for other lengths. Displayed
  magnitudes are unchanged within 1e-9; the snapshot drops from ~239 µs to
  ~75 µs. No new dependency.
- **`SceneStore.list/0` is cached in `:persistent_term`**, keyed by the
  directory fingerprint (mtime + entry names) and invalidated explicitly by
  every write. The read path validates structurally only; decoded JSON is
  encodable by construction. The write path keeps strict validation.
- **The benchmark suite stays a zero-dependency script**, and the new
  `scripts/perf_gate.exs` is the threshold gate. A Benchee suite and a
  nightly CI job are deferred until the thresholds are re-measured on the
  pinned CI toolchain.

## Considered options

- Benchee as the canonical suite now: better statistics, but a dev
  dependency, an alias, and a CI job; the stdlib script already reproduces
  the baseline. Deferred.
- GPU offload of the DSP snapshot: a 64-point FFT is tens of microseconds;
  data transfer and a GPU runtime would cost more than they save. Rejected.
- SIMD or direct-term passing in the NIF: the NIF render is 109 µs of the
  frame and the remaining Elixir DSP work dominated before the FFT. Deferred
  until a profile shows the NIF inner loop binds.
- Per-file mtime cache for the scene list: one `File.stat` per scene is
  ~21 µs locally (~2.1 ms at N=100), nearly the entire win of the
  directory-level key. Rejected.
- ETS or a TTL for the scene list: ETS copies the list on every read; a TTL
  is stale by construction. `:persistent_term` with explicit invalidation won.
- Process-dictionary path cache: implicit state that leaks across calls.
  Threading the cache explicitly keeps concurrent frames independent.

## Consequences

- Orbit `from_world/2` goes from 449 µs to 234–263 µs locally; `SceneStore.list/0`
  at N=100 from 5.57 ms to 119 µs warm (~4.2 ms cold). No new runtime
  dependency and no change to rendered output.
- The scene-list cache is only as fresh as the directory fingerprint: an
  in-place edit of an existing scene file is not observed until the directory
  changes again. This is documented in the moduledoc and accepted because the
  store owns its directory.
- The gate is not wired into CI yet, so it is a local/tooling alarm until the
  follow-up job exists. Thresholds live in `scripts/perf_gate.exs` and the
  design doc and must stay in sync.
- `docs/research/perf-baseline.md` (branch `research/perf-baseline`) remains
  the measurement baseline; the design doc records the post-change numbers.
