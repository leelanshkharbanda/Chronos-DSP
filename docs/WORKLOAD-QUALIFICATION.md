# Laptop workload qualification (#117)

## Trial protocol (set before measuring)

The 100 ms target is elapsed real time between Studio frames. The simulation
always advances by 0.1 simulated seconds per tick. A missed wall deadline is
not permission to jump simulation time. We expect the smallest saved project
to approach the 100 ms target. We expect the dense and multi-receiver cases
to cost more; if they miss deadlines, the application should report that
rather than race to catch up. Batch throughput is secondary.

Release-candidate checks on each named machine (proposed, not a hardware or
capacity guarantee):

| Check | Proposed bar |
| --- | --- |
| Start native launcher and display first confirmed Studio frame | p95 ≤ 3 s with a prestarted browser and fresh profile/data |
| Paused Step click to confirmed top-down canvas paint and readout | p95 ≤ 250 ms normally; ≤ 500 ms during a sweep |
| Live advancing-frame delivery interval, normal project | median 90–115 ms, p95 ≤ 150 ms |
| Live frame delivery continuity and time | zero missing/duplicate advancing ticks; 0.1 s of simulated time per tick |
| Stop playback and recover | p95 ≤ 500 ms; no advance for 350 ms after confirming Pause; next Step exactly one tick |
| Sweep stop and resume | Stop ≤ 1 s to partial; resume exact earlier rows; no missing, duplicate or failed cases |
| Resource guard for the short trial | App peak 768 MiB, dedicated browser tree peak 1.5 GiB; sample ≥ 60 s plateau trend on Linux |
| Throughput | Report cases/s and actual completed counts by project. Do not trade a failed interaction bar for higher throughput. |

Report individual run duration, n, nearest-rank p95 (not a reliable tail
estimate with small n), recorded failures, peak RSS and median of early/late
steady windows. Sum RSS inside each process group independently; shared
pages are counted once *per process*, so this is not total system physical
memory. Use a separate headless Chromium QA browser profile, not the default
desktop browser; do not claim default opener, hardware graphics or real screen
present latency from this setup. Keep packaging, revision, versions, load
average and unmeasured thermal effects explicit. Never treat a few minutes
as overnight session evidence or the test scenes as global support caps.
