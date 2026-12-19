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

## Run it

Use a staged native Unix release and the browser from [Browser QA](../qa/browser/README.md).
The dependencies and test browser are QA prerequisites, not end-user dependencies.

```sh
node scripts/qualify_workloads.mjs _build/prod/rel/chronos /tmp/chronos-workload.json REV pilot
```

Use the actual source revision for `REV`. The harness uses a fresh temporary
Studio data directory, a loopback port, and a new browser context per trial.
An opener stub captures the real launch grant, then Chromium redeems it.
`startup` runs five Orbit trials; `pilot` runs the three scenarios once;
`short` runs them five times; `sustain` plays for 21 seconds per scene.
An extra fresh startup runs first as warmup and is excluded. Browser startup,
OS reboot and cold filesystem caches are not timed. The first handoff, landing,
LiveView frame reception and confirmed top-down draw are different endpoints
and are reported separately.

| Versioned scene | Interactive case | Batch variant |
| --- | --- | --- |
| Tiny open | 1 TX, 1 moving RX, no walls | Same scene, one-bounce limit |
| Dense wall | 1 TX, 1 moving RX, 20 partitions/outer walls | 12 walls, one-bounce limit |
| Multi-receiver | 2 TX, 4 RX, 10 walls | Same geometry, one-bounce limit, all four receiver IDs |

Every interactive case starts paused at tick 7, seed 271, 10 MHz sample
rate, two reflections maximum. The 256-case background studies use two
carriers, four ticks and 32 seeds (eight for the four-receiver study). They
use the saved `bounded-sweep` variant because the 20-wall figure exceeds
the sweep scene cap, and the four-receiver two-bounce plan exceeds the
relative geometry budget. Both limits apply before a job is admitted. Do
not interpret a working interactive scene as a permitted batch size. A
same-VM batch worker runs one low-priority case at a time and yields between
cases; a separate headless process does not share that scheduling policy.

Step starts at the browser's click event and completes only when the exact
next tick appears in the readout and the top-down canvas has executed its
draw commands. Frame latency is from the browser's LiveView frame event to
the next animation callback after the canvas begins its synchronous draw.
It is not display-presentation latency. The count of valid contiguous ticks
is independent of the number of individual canvas paints. Playing behind
a running study does not use a stateless API or a mock sweep. The harness
checks paused tick stability, one-tick recovery, ordered displayed case
IDs and displayed results through Stop/resume. It does not replace the
[raw JSON/CSV and exact checkpoint checks](SWEEPS.md).

The Clock stores one timer. Its next due time includes render work within
the 100 ms target. When work takes longer, or the tick handler starts at
least 25 ms late, Studio says **Live · running slower**. It waits at least
10 ms between render completion and the next playback attempt, never catches
up in a burst, and clears the warning after three on-time attempts. Pause
stops advancement immediately after its acknowledgement, retaining the
selected tick. The benchmark can suspend only its own launcher process
group for approximately 325 ms to demonstrate the slow-state and recovery.
Exclude that deliberate miss from ordinary latency statistics. It is a
scheduler preemption test, not a claim that those scenes naturally overload
a particular machine.

Do not use browser results to qualify an installer, new dependency lock,
release signature, accessibility with assistive technology, Windows,
hardware graphics or an overnight session. Run a real display and user
workflow trial separately. Mac and Linux measurements below use different
runtime builds; they are not an OS speed comparison.

## Measured trials, 18 December 2026

These measurements qualify the two named *trial packages* and the checked
inputs only. Neither test qualifies a clean device or a minimum laptop spec.

- **Mac:** Apple silicon MacBook Air M2 (8 cores, 16 GiB), macOS 27.2.1
  build 26B131, app 3.2.0, Elixir 1.20.1, OTP 29 / ERTS 17.0.2, Node 26.7.0,
  headless Chromium 159.0.8154.6. Baseline Studio `977ed3d`, identical
  source with the clock change `da6db20`. One all-scene pilot each,
  34.62 s and 27.77 s respectively. The one-minute load average was
  10.91 before the baseline and 11.61 before the final run; other local
  work was active. No temperature, power or GPU counters were taken.
- **Linux:** Debian 13.7 x86-64 VM, kernel 6.18.64, AMD EPYC 9V74 (9 logical
  processors visible, 9,967 MiB RAM visible), app 3.2.0, Elixir 1.19.5,
  OTP 28.3.1 / ERTS 16.2, Rust 1.89.0, Node 24.24.0,
  headless Chromium 159.0.8154.6. Same source `da6db20` with the separately
  verified dependency trial (LiveView 1.0.22; lock SHA-256
  `148663994077e49ed66bee90f351a81fe5bf1bdb12428a546863beff1981ba26`).
  Ran as UID 1000 in a loopback-only namespace with non-loopback TCP
  returning ENETUNREACH. One 92.05 s run, including three 21 s playback
  windows and three interrupted/recovered sweeps. Initial system load
  average was 0.32/0.46/1.10; physical thermal conditions are unknown.

| Target | Native opener grant | Authenticated landing | First received native frame | First confirmed top-down draw |
| --- | ---: | ---: | ---: | ---: |
| Mac, pre-change Studio pilot | 769 ms | 880 ms | 1,244 ms | 4,518 ms |
| Mac, clock pilot | 428 ms | 500 ms | 711 ms | 2,435 ms |
| Linux, clock sustained trial | 419 ms | 512 ms | 1,124 ms | 2,294 ms |

Each row is one fresh launch after a discarded fresh startup. The data do
not support a startup speedup claim. A separate five-launch legacy Orbit
startup check on Mac `40a0179`, after one warmup, had p50/p95 733/1,136 ms
for native opener grant, 1,265/1,631 ms for first browser frame and
5,107/5,713 ms for top-down draw. That older package opened directly in the
legacy workbench and ran under 15.8–18.3 initial one-minute load. Its
top-down endpoint includes selecting Canvas from the software 3D view; it
is neither app boot time nor evidence of production 3D latency.

Milliseconds are p50/p95 (n), nearest-rank p95, from the *clock* trials.
Paint is receipt-to-draw in normal playback. Step while sweeping is a
single timed click per scene, so report the observation, not a tail.

| Target / scene | Idle Step | Step during sweep | Idle frame interval | Frame interval during sweep | Idle canvas receipt-to-draw |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac tiny | 48.1/48.9 (5) | 47.0 (1) | 99.9/100.3 (10) | 99.9/102.0 (8) | 20.3/20.6 (11) |
| Mac dense | 48.6/49.2 (5) | 48.0 (1) | 100.0/101.0 (10) | 99.8/103.7 (8) | 23.3/23.9 (11) |
| Mac multi | 48.1/48.9 (5) | 47.9 (1) | 100.0/110.2 (10) | 100.0/100.8 (7) | 19.0/25.4 (11) |
| Linux tiny | 44.9/50.2 (19) | 45.1 (1) | 100.0/107.3 (210) | 100.6/111.6 (8) | 24.9/27.3 (211) |
| Linux dense | 45.8/46.6 (19) | 55.1 (1) | 100.0/113.8 (210) | 98.5/106.3 (8) | 17.7/25.5 (211) |
| Linux multi | 45.8/95.8 (19) | 45.6 (1) | 100.1/106.1 (209) | 99.7/105.0 (9) | 20.6/23.4 (210) |

- **Timing change:** old Mac dense playback p50/p95 105.3/108.8 ms idle
  (n=9), 108.6/114.4 ms with a study (n=7). The two new pilot attempts
  with usable dense observations gave idle medians 100.0–100.9 ms, idle
  p95 101.0–120.8 ms and batch medians 99.8–101.7 ms, batch p95
  103.7–110.5 ms. One idle p95 rose. Non-interleaved samples on a busy
  machine do not establish a percentage speedup. The deterministic clock
  test shows why the old drift occurs: 32 ms of rendering added after
  100 ms means 132 ms wall time; the new rule uses 100 ms, independent of
  the fixed 0.1 s simulation step. The pilot shows the rule working
  without tick loss in the packaged route. Two earlier QA attempts raced
  per-field form patches; verified results use a stable preview input.
- **Pause and recovery:** all tested live updates had successive tick IDs
  and matching 0.1 s simulation time. The click-to-Pause-acknowledgement
  range was 56.6–70.5 ms on final Mac and 65.2–110.8 ms on Linux. Each
  Pause held fixed for 350 ms, then Step advanced once. The Mac controlled
  scheduler stall lasted 326 ms and showed the slow warning, returned to
  Live, verified four consecutive 0.1 s ticks, then paused and stepped
  once more (48.2 ms).
- **Sweep stop:** each target resumed all 256 visible ordered result rows
  on all three cases. No rows shown as failed or duplicated. Mac stopped
  within about 60–61 ms in the final short pilot and resumed at
  67.2/58.8/56.2 cases/s (tiny/dense/multi); the older matched trial
  stopped within 218–269 ms. Linux stopped in 160–397 ms and resumed
  at 51.9/55.1/57.1 cases/s. These end-to-end rates include Studio
  job and ledger updates; they are not raw native compute throughput.
- **RSS:** final Mac had 51 group samples, peaks 90.7 MiB app and
  909.9 MiB browser; early→late thirds' medians 69.4→79.9 and
  799.6→851.4 MiB. Linux had 90 group samples, peaks 129.2 MiB app and
  933.2 MiB browser; medians 103.3→104.2 and 857.3→910.0 MiB. The runs
  switch project and open a second tab, so these are ranges with changing
  workloads, not steady-state plateaus or proof of no leaks.

## Cumulative maintained-runtime recheck

The package built from `b2f808b` passed 1,083 native Elixir checks, then the
same three-scene authenticated pilot with the live-form synchronization fix.
It completed all 768 unique sweep rows with no missing frames, incorrect
simulation times, browser errors or off-origin requests. On this Apple M2
under concurrent local load, the trial took 31.1 seconds. Native launcher
readiness was 457 ms; authenticated landing 514 ms; the first received native
frame 742 ms; and the first confirmed top-down paint 2,724 ms. Dense delivery
was 99.3/102.8 ms p50/p95 while idle (11 intervals) and 99.5/137.6 ms with the
sweep active (8 intervals). The deliberate 326 ms preemption showed the
slower-cadence status; four successive ticks and a following Step were then
checked. Product-process RSS peaked at 108 MiB (browser measured separately)
and returned to zero after the launcher stopped. These reproduce the behavior
on the integrated source, not a stable latency or memory limit.

## Repeated startup on the Apple silicon trial

All five measured launches met the proposed 3 s bar for the first confirmed
top-down canvas draw. The predeclared warm-up took 3,010 ms and was
excluded. This is a small trial with a prestarted browser, not a cold-start
guarantee.

Tested 18 December 2026 on a MacBook Air M2 (8 cores, 16 GiB), macOS 27.2.1
build 26B131. The unsigned local [3.2.0 trial][mac-startup-build] used
OTP 28.3.1 / ERTS 16.2, Elixir 1.19.5, Node 26.7.0 and headless
Chromium 159.0.8154.6. The `startup` profile used a fresh browser
context, app data and loopback listener per launch. It authenticated
using the real launcher grant, opened the default Orbit scene (base seed
1) and switched to top-down Canvas. System load during the measured runs
ranged from 3.02 to 3.71 over one minute. Thermal state was not measured.

| From launcher start to | Median (ms) | Min–max (ms), n=5 |
| --- | ---: | ---: |
| Native launcher grants browser access | 370 | 368–387 |
| Authenticated page loads | 425 | 422–439 |
| First confirmed native frame | 622 | 618–634 |
| First confirmed top-down canvas draw | 2,088 | 1,973–2,120 |

Nearest-rank p95 is the observed maximum for five launches. The draw
endpoint checks the canvas commands and the next animation callback,
not physical screen presentation. The trial did not time browser startup
or control filesystem cache warmth.

All six launches showed **Native NIF**. Across the five measured
launches, the short playback checks delivered 51 frames and confirmed
51 distinct draws. No tick was skipped or mistimed. Pause held the
frame and Step advanced exactly once. There were no page exceptions,
off-origin page requests or forced stops. Peak process-group RSS sampled
after the first draw was 98.4 MiB for the app and 598.3 MiB for Chromium,
below the respective trial guards of 768 MiB and 1,536 MiB. The app
group measured zero after each shutdown. These numbers do not qualify a
long Mac session, Windows, or supported workload sizes.

[mac-startup-build]: https://github.com/leelanshkharbanda/Chronos-DSP/commit/5ac5f5b4261900adae5906c6a3b337990a0ae1a7

## Three-scene Apple silicon trial

The same unsigned [Apple silicon trial][mac-startup-build] ran the
`sustain` profile on the host and browser above. On 18 December 2026 it
took 91.6 s after a separate 5.9 s warm-up. The one-minute system load
was 2.56 at the start and 2.50 at the end. Each saved scene started at
tick 7 with base seed 271. The interactive windows played for 21 s
without a batch, and a brief test ran while each real same-VM sweep
was active. The sweep used the bounded variants and seed counts in
the protocol above.

| Scene | Idle Step p50/p95 (ms), n=19 | One Step during sweep (ms) | Idle interval p50/p95 (ms), n | During-sweep interval p50/p95 (ms), n |
| --- | ---: | ---: | ---: | ---: |
| Tiny open | 50.1/50.5 | 48.8 | 101.0/103.7, 209 | 100.4/102.1, 8 |
| Dense wall | 49.9/50.1 | 49.0 | 100.4/104.2, 210 | 100.9/103.5, 7 |
| Multi-receiver | 48.2/49.1 | 48.3 | 100.4/103.6, 210 | 99.6/102.8, 8 |

Intervals measure LiveView frame delivery. Step includes the Canvas
draw acknowledgement, not physical display presentation. Across the
idle and active windows, Studio delivered 658 advancing frames and
confirmed 658 distinct draws, with no missing ticks or incorrect
simulation time. Pause took 54.1–79.8 ms, held the tick for 350 ms
and recovered with one Step. A separate, deliberate 326 ms scheduler
stall displayed **Live · running slower** and recovered with four
consecutive ticks before another exact Step. The deliberate stall is
not part of the latency table.

| Scene | Stop to partial (ms) | Rows retained at Stop | Final rows | Remaining cases/s on Resume |
| --- | ---: | ---: | ---: | ---: |
| Tiny open | 233 | 131 | 256 | 62.4 |
| Dense wall | 300 | 113 | 256 | 51.9 |
| Multi-receiver | 267 | 108 | 256 | 58.8 |

All 768 displayed results had unique ordered rows within their studies.
Each resume kept the existing rows and completed the missing cases.
These rates include the UI and job ledger; they do not measure kernel
throughput. There were no page exceptions, attempted off-origin page
requests, resource-guard trips or forced shutdowns. Peak sampled app
and browser process-group RSS was 110.1 and 952.2 MiB over 90 samples
taken after the first draw. The app group measured zero after shutdown;
the shared test browser was still open for teardown at that sample.

This single unsigned run on one host meets the short-test targets for
these scenes. Seven or eight intervals and one Step under each sweep
do not establish a tail latency guarantee. It does not
qualify long Mac sessions, Windows, physical display latency or
supported workload sizes.

## Separate Linux soak

`soak` is a separately scheduled 30-minute profile for the dense interactive
case. Run it only in a reserved environment under an external 32-minute
timeout. It samples process-tree RSS every 2 seconds and journals proven
one-minute windows, with Pause and one explicit Step after each window.
At minute ten, it runs and recovers one 128-case background study. The final
report verifies whole-session tick continuity and records final time and
a digest of the final DSP frame, before/peak/end RSS and post-launcher-stop
RSS. A live journal without the final JSON is an unfinished or interrupted
trial, not acceptance evidence.

### Completed Linux soak

One loopback-only, non-root Debian 13.7 x86-64 run of the pinned native
`da6db20` trial package and maintained LiveView 1.0.22 lock described above,
18 December 2026. Chromium was the same dedicated headless build. The dense
fixture hash was
`35b1898bf1f58079007d51bc396d92c714a2202efe4f4dac2f49cf494990abc5`.
The harness was held under a 32-minute timeout and exited successfully
before it. The measured dense workload was **1,800.268 s**. The full measured
trial including startup was 1,805.513 s, excluding its separate startup warmup.

- From the saved tick 7 to tick 17,825, all **17,818** advances matched
  the 0.1 s step, with no missing, duplicate or wrongly timed samples
  in the tick sequence. The final frame reported 1,782.5 simulated seconds
  (within the harness's 1e-8 s check) and DSP SHA-256
  `92da6df9d0edc1a8211106b7ce983cf563e1d2152e7a382f8d13ad0024aa5451`.
  Across the 30 periodic live-play windows the browser received 17,777
  frames and confirmed distinct canvas draws for 17,776 of them. One
  missing paint confirmation is not a missing simulation tick.
- Per-window frame interval medians were 99.9–100.2 ms and p95s were
  105.4–115.2 ms. One observed interval was 263.1 ms; the 100 ms target
  is not a deadline guarantee. All 30 pauses held the selected tick
  and recovered by exactly one Step. Acknowledged Pause took
  57.5–136.2 ms and recovery Step 35.2–62.1 ms.
- The bounded same-VM study stopped in 197.4 ms with 117 rows, retained
  those rows, and resumed to all 128. While the study ran, its one
  eight-interval window gave 100.1 ms median and 104.4 ms p95. No claims
  about general batch throughput follow from this brief window.
- Zero browser page exceptions or attempted non-local HTTP requests were
  recorded; the namespace also proved non-loopback TCP unreachable.
  The separate deliberate 327 ms scheduler stall showed the slow cue
  and recovered, with four consecutive ticks. It is excluded from the
  reported ordinary frame intervals.

| Process group | Baseline / peak / end (MiB), 902 samples | Early / middle / last minute-snapshot median (MiB) | After releasing the app and closing its browser context (MiB) |
| --- | ---: | ---: | ---: |
| Launcher + BEAM tree | 87.7 / 106.5 / 79.5 | 94.1 / 89.1 / 79.2 | 0 |
| Dedicated QA Chromium tree | 608.2 / 774.4 / 483.6 | 719.4 / 544.4 / 487.6 | 204.4 (browser process still open for harness teardown) |

The baseline was sampled before opening the dense project. The window
medians are two once-per-minute snapshots per window, at minutes 1–2,
15–16 and 29–30; the peak is from the finer two-second process sampling.
Both groups' RSS fell through the snapshot windows on this run. That
does not establish a universal steady plateau, absence of leaks, or
overnight behavior, and is not a Mac, Windows or physical-device soak.

## Installed Linux successor, 19 December 2026

The unsigned 3.2.0 trial at exact source `c8f688747e1817116beceb90bc8a7ebcf972e3e4` was installed into a fresh private prefix.
The Debian 13.7 x86-64 VM (kernel 6.18.64, AMD EPYC 9V74) exposed nine affinity-eligible CPUs and 9,967 MiB RAM; cgroup quotas were not exposed.
The build used OTP 28.3.1 / ERTS 16.2, Elixir 1.19.5 and Rust 1.89.0; QA used Node 24.24.0 and locked Playwright 1.65.2.
Headless Chromium 159.0.8154.6 (revision 1255) ran from Google's official Chrome for Testing archive because the default Playwright CDN returned HTTP 403. Byte identity to the CDN archive was not independently verified.

Five launches with a prestarted browser and fresh browser contexts and app data confirmed their first top-down draw in 2,048–2,258 ms (median 2,085 ms). The 2,536 ms draw from the separate warm-up was excluded. All five showed **Native NIF**.
The 27.57 s pilot, after its own 5.46 s warm-up, measured LiveView delivery intervals below (median/nearest-rank p95 in ms; sample counts in parentheses).

| Scene | Idle interval (n) | During-sweep interval (n) | Stop to partial (ms) | Rows kept / final |
| --- | ---: | ---: | ---: | ---: |
| Tiny open | 100.1/114.7 (11) | 100.0/100.8 (8) | 304.6 | 131/256 |
| Dense wall | 100.0/101.9 (10) | 99.3/101.1 (8) | 232.4 | 122/256 |
| Multi-receiver | 99.5/109.0 (10) | 100.6/103.1 (9) | 236.7 | 102/256 |

All 62 received advancing frames had distinct confirmed draws, with no skipped, duplicate or mistimed ticks. Each Pause held for 350 ms and recovered by one Step.
The three actual same-process sweeps resumed to 768 successful rows and retained their ordered partial results. A separate 326 ms stall showed the slow cue and recovered four consecutive ticks and one Step; it is excluded from the ordinary intervals.
No trial failed or recorded a page exception, attempted off-origin page request or forced shutdown. Peak sampled process-group RSS was 144.1 MiB app and 998.7 MiB Chromium (50 samples after first draw); the app group was at zero after exit. This short trial does not measure a ≥60 s memory plateau.
These figures apply only to this installed package and headless VM. Canvas acknowledgement is not physical display latency, and the harness does not qualify the default browser opener, a signed installer, a Windows build, or supported workload limits.

## Installed Apple silicon successor, interrupted soak

On 19 December 2026, the side-by-side unsigned 3.2.0 trial at exact source
`c8f688747e1817116beceb90bc8a7ebcf972e3e4` ran on the MacBook Air M2
(8 cores, 16 GiB, macOS 27.2.1 build 26B131). The `soak` profile used the
native arm64 release launcher, a private loopback context, and pinned
headless Chromium 159.0.8154.6.

The dense case completed four one-minute windows (240.17 s). The browser
received 2,377 advancing LiveView events with no skipped, duplicate, or
mistimed ticks. Each Pause held for 350 ms, then one Step advanced the
tick exactly once. Per-window delivery medians were 100.2–100.6 ms and
p95s were 102.9–106.0 ms. The longest delivery interval was 184.5 ms.
Pause took 53.4–76.5 ms, and recovery Step took 47.4–48.7 ms. Delivery
intervals measure browser events, not physical display latency.

The external safety guard stopped the trial after 263.02 s, including
warm-up and teardown. Three successive checks of the host's one-minute
load read 9.09, 7.67, and 6.48, above the preset threshold of 6. The
guard found no remaining test processes after shutdown. The journal
covers only the completed windows. There was no minute-ten sweep, final
report, run-wide RSS peak, or completed 30-minute Mac trial. The separate
completed Linux soak used an earlier build in a VM. It does not fill the
Mac evidence gap or qualify Windows, signed installers, or supported
workload sizes.

### Exact integrated Linux soak

The unsigned native trial from `c8f688747e1817116beceb90bc8a7ebcf972e3e4`
ran as UID/GID 1000 on a loopback-only Debian 13.7 x86-64 VM (Linux
6.18.64, nine logical CPUs). Playwright 1.65.2 used Chrome for Testing
headless shell 159.0.8154.6. The installed Studio showed **Native NIF**.

The 20-wall scene ran for **1,800.265 s**. All 17,837 advances from tick 7
to 17,844 matched the 0.1 s simulation clock. Across the 30 play windows,
17,796 frames arrived and 17,796 distinct canvas draws were confirmed.
Minute 1 had one extra canvas confirmation and minute 18 one fewer;
equal totals do not prove every delivered frame was painted. Frame
interval p95s were 103.3–108.5 ms by window; the maximum was 239.6 ms.
All 30 pauses held the tick (59.2–108.4 ms to acknowledge), and each
recovery Step advanced it exactly once (43.7–64.7 ms).

At minute ten, the same-VM study stopped in 241.8 ms with 98 rows and
resumed to all 128 without replacing those rows. App/browser RSS peaked
at 118.8/974.0 MiB in 902 samples, below the 768/1,536 MiB guards. Early,
middle, and late minute-snapshot medians were 95.3/99.5/97.5 MiB (app) and
742.6/723.1/707.8 MiB (browser). The harness recorded no main Studio page
exceptions, off-origin requests, guard trips, or forced stops. This headless
VM result does not qualify physical displays, signed releases, Mac, Windows,
or overnight use.
