// Native package qualification. No API mocks, developer server, or user data.
import assert from "node:assert/strict";
import { spawn, execFileSync } from "node:child_process";
import { appendFile, chmod, mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { createServer } from "node:net";
import { arch, cpus, loadavg, release, tmpdir, totalmem, version } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { launchChromium } from "./browser_playwright.mjs";

const [bundle, output, revision, profile = "short"] = process.argv.slice(2);
assert(bundle && output && /^[a-f0-9]{7,40}$/.test(revision ?? ""),
  "Usage: node scripts/qualify_workloads.mjs RELEASE_ROOT OUTPUT.json REV {startup|pilot|short|sustain|soak}");
assert(["startup", "pilot", "short", "sustain", "soak"].includes(profile));
const titles = [["tiny-open", 2, 0], ["dense-wall", 2, 20], ["multi-receiver", 6, 10]];
const tickButton = '[phx-click="step"]';
const playButton = '[phx-click="toggle"]';
const stage2D = '[phx-value-mode="top_down"]';
const progressText = "#sweep-completed";
const workDir = fileURLToPath(new URL("../examples/projects/workloads/", import.meta.url));
const options = { viewport: { width: 1365, height: 900 }, deviceScaleFactor: 1 };
const onMachine = {
  os: version(), kernel: release(), arch: arch(), cpus: cpus().length, cpu: cpus()[0]?.model,
  ramMiB: Math.round(totalmem() / (1024 * 1024)), initialLoad: loadavg(), node: process.version
};

function median(values) {
  if (!values.length) return null;
  const a = [...values].sort((x, y) => x - y);
  return (a[Math.floor((a.length - 1) / 2)] + a[Math.floor(a.length / 2)]) / 2;
}

function stats(values) {
  if (!values.length) return { n: 0 };
  const a = [...values].sort((x, y) => x - y);
  return { n: a.length, min: a[0], p50: median(a), p95: a[Math.ceil(a.length * .95) - 1], max: a.at(-1) };
}

function memory(app) {
  const rows = execFileSync("/bin/ps", ["-axo", "pid=,ppid=,rss=,comm="], { encoding: "utf8" })
    .trim().split("\n").map((row) => {
      const [, pid, parent, rss, name] = row.match(/^\s*(\d+)\s+(\d+)\s+(\d+)\s+(.+)$/) ?? [];
      return { pid: Number(pid), parent: Number(parent), rss: Number(rss) || 0, name: name ?? "" };
    });

  function rss(roots) {
    const pids = new Set(roots);
    let previous = 0;
    while (pids.size !== previous) {
      previous = pids.size;
      for (const row of rows) if (pids.has(row.parent)) pids.add(row.pid);
    }
    return rows.reduce((n, row) => n + (pids.has(row.pid) ? row.rss / 1024 : 0), 0);
  }
  const chrome = rows.filter(({ parent, name }) => parent === process.pid && /chrome|chromium/i.test(name));
  return { appMiB: rss([app.pid]), uiMiB: rss(chrome.map(({ pid }) => pid)) };
}

function summarizeMemory(samples) {
  assert(samples.some((point) => point.appMiB > 0 && point.uiMiB > 0), "RSS roots not found");
  return Object.fromEntries(["appMiB", "uiMiB"].map((key) => {
    const third = Math.floor(samples.length / 3);
    return [key, {
      n: samples.length, baseline: samples[0][key], end: samples.at(-1)[key], peak: Math.max(...samples.map((s) => s[key])),
      early: third ? median(samples.slice(0, third).map((s) => s[key])) : null,
      late: third ? median(samples.slice(-third).map((s) => s[key])) : null
    }];
  }));
}

async function port() {
  const server = createServer();
  const number = await new Promise((accept, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => accept(server.address().port));
  });
  await new Promise((accept, reject) => server.close((err) => err ? reject(err) : accept()));
  return number;
}

async function openerUrl(path, child) {
  const deadline = performance.now() + 8_000;
  while (performance.now() < deadline && child.exitCode === null) {
    const value = await readFile(path, "utf8").catch((e) => {
      if (e.code !== "ENOENT") throw e;
      return "";
    });
    if (value.endsWith("\n")) return value.trim();
    await sleep(15);
  }
  throw new Error("Native launcher did not hand off a browser grant");
}

function collect() {
  let click = 0;
  let frame = null;
  window.workloadProbe = { frames: [], paints: [] };
  document.addEventListener("click", (e) => {
    if (e.target.closest('[phx-click="step"], [phx-click="toggle"]')) click = performance.now();
  }, { capture: true });
  window.addEventListener("chronos:frame", ({ detail }) => {
    frame = { tick: detail.tick, time: detail.time_s, received: performance.now(), rev: detail.frame_revision };
    window.workloadProbe.frames.push(frame);
  });
  const clear = CanvasRenderingContext2D.prototype.clearRect;
  CanvasRenderingContext2D.prototype.clearRect = function (...args) {
    if (this.canvas.closest("#sim-canvas") && frame) {
      const drawing = frame;
      const input = click;
      // The stock stage draw runs synchronously after clearRect. At the next
      // animation callback its drawing commands have completed; this is not
      // a measurement of physical display presentation.
      requestAnimationFrame(() => {
        if (drawing.rev !== window.workloadProbe.paints.at(-1)?.rev) {
          window.workloadProbe.paints.push({ ...drawing, paint: performance.now(), click: input });
        }
      });
    }
    return clear.apply(this, args);
  };
}

async function ready(page, tick) {
  await page.locator(".engine-badge.is-native").waitFor();
  await page.waitForFunction((expected) => {
    const j = window.lastFrame;
    return j?.frame_revision && (expected == null || j.tick === expected);
  }, tick ?? null);
}

async function choose2D(page) {
  await page.locator(stage2D).click();
  await page.locator("#sim-canvas").waitFor({ state: "visible" });
  await page.waitForFunction(() => window.workloadProbe.paints.at(-1)?.rev === window.lastFrame?.frame_revision);
}

async function setPlaying(page, play) {
  const button = page.locator(playButton);
  const target = play ? /^Pause$/ : /^Play$/;
  if (!target.test((await button.textContent()).trim())) await button.click();
  await page.waitForFunction(([button, expected]) => document.querySelector(button)?.textContent.trim() === expected,
    [playButton, play ? "Pause" : "Play"]);
}

async function step(page) {
  const last = await page.evaluate(() => window.lastFrame.tick);
  await page.locator(tickButton).click();
  await page.waitForFunction((expected) => {
    const paint = window.workloadProbe.paints.at(-1);
    const readout = document.querySelector("#bench-clock, .scene-panel .tick");
    return paint?.tick === expected && readout?.textContent.trim().startsWith(`tick ${expected} ·`);
  }, last + 1);
  return page.evaluate(() => {
    const row = window.workloadProbe.paints.at(-1);
    if (!(row.click && row.paint > row.click)) throw new Error("no timed input");
    return row.paint - row.click;
  });
}

async function interval(page, ms, checkActive) {
  await page.evaluate(() => {
    window.workloadProbe.frames.length = 0;
    window.workloadProbe.paints.length = 0;
  });
  const clock = performance.now();
  await setPlaying(page, true);
  const startTick = await page.evaluate(() => window.lastFrame.tick);
  await sleep(ms);
  if (checkActive) await checkActive();
  const startedPause = performance.now();
  await setPlaying(page, false);
  const pause = performance.now() - startedPause;
  const pausedTick = await page.evaluate(() => window.lastFrame.tick);
  await sleep(350);
  const elapsed = performance.now() - clock;
  const { freezeTick, frames, paints, cadenceStates } = await page.evaluate(() => ({
    freezeTick: window.lastFrame.tick,
    ...window.workloadProbe,
    cadenceStates: document.querySelector("#playback-status")?.textContent.trim() ?? null
  }));
  assert(pausedTick >= startTick + 2, "Play did not actually advance");
  assert.equal(freezeTick, pausedTick, "Paused tick advanced");
  const missing = frames.slice(1).filter((f, i) => f.tick !== frames[i].tick + 1).length;
  const wrongTime = frames.filter((frame) => Math.abs(frame.tick * 0.1 - frame.time) > 1e-8).length;
  assert.equal(missing, 0, "Studio delivered discontinuous ticks");
  assert.equal(wrongTime, 0, "Simulation time did not match the fixed tick");
  const recoveryStep = await step(page);
  return {
    elapsed, startTick, pausedTick, missing, wrongTime, pause, recoveryStep, cadenceStates,
    deliveryMs: stats(frames.slice(1).map((f, i) => f.received - frames[i].received)),
    paintMs: stats(paints.map((f) => f.paint - f.received)), delivered: frames.length,
    painted: new Set(paints.map((row) => row.rev)).size
  };
}

async function openProject(page, origin, id, nodes, walls) {
  const file = join(workDir, `${id}.chronos.json`);
  const sha256 = createHash("sha256").update(await readFile(file)).digest("hex");
  await page.goto(`${origin}/studio/projects`);
  await page.getByRole("textbox", { name: "Project name" }).fill(id);
  await page.locator('input[type="file"]').setInputFiles(file);
  await page.getByRole("button", { name: "Import copy" }).click();
  await page.getByRole("link", { name: "Open saved project" }).click();
  await ready(page, 7);
  const geometry = await page.evaluate(() => [window.lastFrame.nodes.length, window.lastFrame.walls.length]);
  assert.deepEqual(geometry, [nodes, walls]);
  assert.equal(await page.locator(playButton).textContent().then((t) => t.trim()), "Play");
  await choose2D(page);
  return { sha256, projectUrl: page.url() };
}

async function sweep(page, studio, projectUrl, id, profile, position, count = 256) {
  // Use a second authenticated tab in the same release VM (not a separate CLI job).
  await page.goto(projectUrl.replace(/\/bench$/, "/sweeps?case=bounded-sweep"));
  await page.locator("[data-phx-main].phx-connected").waitFor({ state: "attached" });
  const receiverCount = id === "multi-receiver" ? 4 : 1;
  // Set this unmeasured form as one snapshot. Per-field phx-change patches
  // can race sequential fills and restore stale values before Preview.
  await page.locator("#sweep-form").evaluate((form, { receivers, cases }) => {
    form.querySelector("#sweep-carriers").value = "2400000000,5800000000";
    form.querySelector("#sweep-ticks").value = "7,8,9,10";
    form.querySelector("#sweep-seeds").value =
      Array.from({ length: cases / (8 * receivers) }, (_, i) => i + 1).join(",");
    if (receivers > 1) {
      for (const box of form.querySelectorAll('input[name="sweep[receiver_ids][]"]')) {
        box.checked = /^rx[1-4]$/.test(box.value);
      }
    }
  }, { receivers: receiverCount, cases: count });
  await page.getByRole("button", { name: "Preview study" }).click();
  const previewLocator = page.locator("#sweep-case-count").filter({ hasText: `${count} / ` });
  await previewLocator.waitFor();
  const preview = (await previewLocator.textContent()).trim();
  assert(preview.startsWith(`${count} / `), `Unexpected sweep preview: ${preview}`);
  assert.equal(await page.locator("#sweep-case option:checked").getAttribute("value"), "bounded-sweep");
  const started = performance.now();
  await page.getByRole("button", { name: "Start study" }).click();
  await page.waitForFunction(() => Number(document.querySelector("#sweep-completed")?.textContent) > 0);
  await studio.bringToFront();
  const steps = [await step(studio)];
  const active = () => page.waitForFunction(() => document.querySelector("#sweep-state")?.dataset.state === "running", null, { timeout: 500 });
  await active();
  const live = await interval(studio, 800, active);
  await page.bringToFront();
  const stopped = performance.now();
  await page.getByRole("button", { name: "Stop after current case", exact: true }).click();
  await page.waitForFunction(() => document.querySelector("#sweep-state")?.dataset.state === "cancelled");
  const stopMs = performance.now() - stopped;
  const n = Number(await page.locator(progressText).textContent());
  assert(n > 0 && n < count, "Expected a partial sweep");
  const snapshot = await ledger(page);
  assert.equal(snapshot.length, n);
  const resumed = performance.now();
  await page.getByRole("button", { name: "Resume remaining cases" }).click();
  await page.waitForFunction(() => document.querySelector("#sweep-state")?.dataset.state === "completed");
  const resumeMs = performance.now() - resumed;
  assert.equal(Number(await page.locator(progressText).textContent()), count);
  const completed = await ledger(page);
  assert.equal(completed.length, count);
  assert.equal(new Set(completed).size, count);
  assert.deepEqual(snapshot, completed.slice(0, n), "Resume replaced existing ledger rows");
  return { live, steps, n, position, stopMs, resumeMs, firstRunCasesPerS: n * 1000 / (stopped - started + stopMs),
    resumeCasesPerS: (count - n) * 1000 / resumeMs, resumedRows: count, profile };
}

async function ledger(page) {
  return page.locator("#sweep-ledger tbody tr").evaluateAll((nodes) =>
    nodes.map((node) => node.dataset.outcome === "ok" ? [node.dataset.runId, node.textContent.trim().replace(/\s+/g, " ")].join(" ") : null).filter(Boolean));
}

async function overload(page, child) {
  const status = page.locator("#playback-status");
  await setPlaying(page, true);
  await page.waitForFunction(() => document.querySelector("#playback-status").textContent.trim() === "Live");
  await page.waitForFunction(() => {
    window.workloadProbe.frames.length = 0;
    return window.lastFrame.tick;
  });
  const at = performance.now();
  process.kill(-child.pid, "SIGSTOP");
  try {
    await sleep(325);
  } finally {
    process.kill(-child.pid, "SIGCONT");
  }
  const stallMs = performance.now() - at;
  await page.waitForFunction(() => document.querySelector("#playback-status").textContent.includes("running slower"));
  const slowReadout = (await status.textContent()).trim();
  await page.waitForFunction(() => document.querySelector("#playback-status").textContent.trim() === "Live");
  await setPlaying(page, false);
  const pausedTick = await page.evaluate(() => window.lastFrame.tick);
  await sleep(350);
  const continuity = await page.evaluate(() => ({
    finalTick: window.lastFrame.tick, frames: window.workloadProbe.frames.map(({ tick, time }) => [tick, time])
  }));
  assert.equal(pausedTick, continuity.finalTick, "Pause failed after deliberate wall-clock stall");
  assert(continuity.frames.length >= 4, "Not enough frames to check recovery");
  for (const [[before], [after, time]] of continuity.frames.slice(1).map((f, i) => [continuity.frames[i], f])) {
    assert.equal(after, before + 1);
    assert(Math.abs(time - after * 0.1) < 1e-8);
  }
  return { stallMs, slowReadout, ticksVerified: continuity.frames.length, nextStepMs: await step(page) };
}

async function soak(page, context, origin, sampleMemory) {
  const [id, nodes, walls] = titles[1];
  const project = await openProject(page, origin, id, nodes, walls);
  const journal = `${output}.progress.jsonl`;
  const write = (data) => appendFile(journal, JSON.stringify(data) + "\n", { mode: 0o600 });
  await writeFile(journal, "", { mode: 0o600 });
  const before = await page.evaluate(() => window.lastFrame.tick);
  const windows = [];
  const started = performance.now();
  const deadline = started + 30 * 60_000;
  let batch;
  for (let minute = 1; performance.now() + 2_000 < deadline; minute++) {
    const target = Math.min(deadline, started + minute * 60_000);
    const playMs = Math.max(1_000, target - performance.now() - 450);
    const entry = await interval(page, playMs);
    windows.push(entry);
    await write({ minute, elapsedSeconds: (performance.now() - started) / 1000, entry, ...sampleMemory() });
    if (minute === 10) {
      const study = await context.newPage();
      try {
        batch = await sweep(study, page, project.projectUrl, id, "soak", 0, 128);
        await write({ batch });
      } finally {
        await study.close();
        await page.bringToFront();
      }
    }
  }
  const last = await page.evaluate(() => {
    const { tick, time_s, dsp } = window.lastFrame;
    return { tick, time_s, dsp };
  });
  const counted = windows.reduce((n, w) => n + w.delivered + 1, 0) + (batch ? batch.live.delivered + 2 : 0);
  assert.equal(last.tick - before, counted, "Global tick continuity disagrees with per-window frames and explicit Steps");
  assert(Math.abs(last.time_s - last.tick * 0.1) < 1e-8);
  assert(last.dsp && Object.keys(last.dsp).length > 0, "Last native frame did not have DSP samples");
  return {
    fixtureSha256: project.sha256, durationSeconds: (performance.now() - started) / 1000,
    before, finalTick: last.tick, finalSimulationSeconds: last.time_s,
    finalDspSha256: createHash("sha256").update(JSON.stringify(last.dsp)).digest("hex"),
    observedTicks: counted, windows, batch
  };
}

async function trial(browser, index, profile) {
  const root = await mkdtemp(join(tmpdir(), "chronos-workload-"));
  const handoff = join(root, "handoff");
  const opener = join(root, "open");
  const logFile = join(root, "launch-output");
  await writeFile(opener, '#!/bin/sh\nprintf "%s\\n" "$1" > "$CHRONOS_WORKLOAD_HANDOFF"\n', { mode: 0o700 });
  await chmod(root, 0o700);
  await mkdir(join(root, "home"), { mode: 0o700 });
  const context = await browser.newContext(options);
  const portNumber = await port();
  const origin = `http://127.0.0.1:${portNumber}`;
  const observation = { index, blockedExternalRequests: 0, errorCount: 0, initialLoad: loadavg() };
  const failures = [];
  await context.route("**/*", (route) => {
    if (new URL(route.request().url()).origin === origin) return route.continue();
    observation.blockedExternalRequests++;
    return route.abort();
  });
  await context.addInitScript(collect);
  const page = await context.newPage();
  page.on("pageerror", (error) => failures.push(error.name));
  page.setDefaultTimeout(8_000);
  const started = performance.now();
  let ended;
  const child = spawn(resolve(bundle, "bin/chronos-studio"), ["--port", String(portNumber)], {
    cwd: root, stdio: ["ignore", "pipe", "pipe"], detached: true,
    env: {
      HOME: join(root, "home"), PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
      CHRONOS_DESKTOP_DATA_DIR: join(root, "data"), CHRONOS_DESKTOP_BROWSER: opener,
      CHRONOS_WORKLOAD_HANDOFF: handoff, TMPDIR: root
    }
  });
  const closed = new Promise((accept) => child.once("exit", accept));
  let logs = "";
  for (const stream of [child.stdout, child.stderr]) stream.on("data", (chunk) => { logs = (logs + chunk).slice(-24000); });
  const samples = [];
  let sampler;
  try {
    const url = await openerUrl(handoff, child);
    observation.nativeReadyMs = performance.now() - started;
    assert.equal(new URL(url).origin, origin);
    await page.goto(url, { waitUntil: "domcontentloaded" });
    await page.waitForURL((where) => ["/", "/studio"].includes(where.pathname), { waitUntil: "domcontentloaded" });
    observation.landingMs = performance.now() - started;
    observation.landing = new URL(page.url()).pathname;
    if (observation.landing !== "/") await page.goto(origin, { waitUntil: "domcontentloaded" });
    await ready(page);
    observation.firstBrowserFrameMs = performance.now() - started;
    await setPlaying(page, false);
    await choose2D(page);
    observation.firstTopDownPaintMs = performance.now() - started;
    observation.startupWork = {
      badge: (await page.locator(".engine-badge").textContent()).trim(),
      tick: await page.evaluate(() => window.lastFrame.tick)
    };
    samples.push(memory(child));
    const period = profile === "soak" ? 2000 : profile === "sustain" ? 1000 : 500;
    sampler = setInterval(() => {
      const sample = memory(child);
      samples.push(sample);
      if (sample.appMiB > 768 || sample.uiMiB > 1536) {
        observation.resourceGuard = "Stopped at the trial RSS limit";
        child.kill("SIGTERM");
      }
    }, period);
    observation.scenes = {};
    if (profile === "soak") {
      observation.soak = await soak(page, context, origin, () => memory(child));
    } else if (profile === "startup") {
      const steps = [await step(page), await step(page), await step(page)];
      observation.orbit = { steps, live: await interval(page, 950) };
    } else {
      for (const [i] of titles.entries()) {
        // Alternate scene order across trials; both paths use identical saved inputs.
        const title = titles[(i + index) % titles.length];
        const [scene, sceneNodes, sceneWalls] = title;
        const project = await openProject(page, origin, scene, sceneNodes, sceneWalls);
        const steps = [];
        await step(page); // Per-project action warmup (excluded).
        const repetitions = profile === "sustain" ? 19 : 5;
        for (let n = 0; n < repetitions; n++) steps.push(await step(page));
        const study = await context.newPage();
        study.setDefaultTimeout(10_000);
        study.on("pageerror", (error) => failures.push(error.name));
        try {
          let idle, batch;
          const runIdle = async () => interval(page, profile === "sustain" ? 21_000 : 1050);
          const runBatch = async () => sweep(study, page, project.projectUrl, scene, profile, index % 2);
          if (index % 2 === 0) {
            idle = await runIdle();
            batch = await runBatch();
          } else {
            batch = await runBatch();
            await page.bringToFront();
            idle = await runIdle();
          }
          observation.scenes[scene] = { fixtureSha256: project.sha256, steps: stats(steps), stepSamplesMs: steps, idle, batch };
        } finally {
          await study.close();
          await page.bringToFront();
        }
      }
    }
    if (await page.locator("#playback-status").count()) {
      observation.forcedCadenceMiss = await overload(page, child);
    }
    observation.memory = summarizeMemory(samples);
  } catch (error) {
    observation.failure = error.message.split("\n", 1)[0].replace(/https?:\/\/[^ ]+/g, "[local URL]");
    await writeFile(logFile, logs, { mode: 0o600 });
    console.error(`Trial ${index} failed: ${observation.failure}. Local protected launcher log: ${logFile}`);
  } finally {
    ended = performance.now();
    if (sampler) clearInterval(sampler);
    await context.close();
    if (child.exitCode === null) child.kill("SIGTERM");
    const exit = await Promise.race([closed, sleep(3_000, "timeout", { ref: false })]);
    if (exit === "timeout") {
      try { process.kill(-child.pid, "SIGKILL"); } catch (error) { if (error.code !== "ESRCH") throw error; }
      await closed;
      observation.forcedStop = true;
    }
    observation.postRelease = memory(child);
    if (!observation.failure) await rm(root, { recursive: true, force: true });
    observation.errorCount = failures.length;
    observation.trialSeconds = (ended - started) / 1000;
    observation.finalLoad = loadavg();
  }
  return observation;
}

const browser = await launchChromium();
const report = {
  revision, profile, machine: onMachine, browser: `headless Chromium ${browser.version()}`,
  packageVersion: (await readFile(resolve(bundle, "releases/start_erl.data"), "utf8")).trim(),
  trials: []
};
try {
  const repetitions = ["sustain", "pilot", "soak"].includes(profile) ? 1 : 5;
  for (let i = 0; i <= repetitions; i++) {
    const row = await trial(browser, i, i === 0 ? "startup" : profile);
    if (i === 0) report.warmup = row;
    else report.trials.push(row);
    if (row.failure || row.errorCount || row.blockedExternalRequests || row.forcedStop) break;
  }
} finally {
  await browser.close();
}
const valid = report.trials.filter((row) => !row.failure && !row.errorCount && !row.blockedExternalRequests && !row.forcedStop);
report.startup = Object.fromEntries(["nativeReadyMs", "landingMs", "firstBrowserFrameMs", "firstTopDownPaintMs"]
  .map((key) => [key, stats(valid.map((row) => row[key]))]));
await writeFile(`${output}.partial`, JSON.stringify(report, null, 2) + "\n", { mode: 0o600 });
await rename(`${output}.partial`, output);
console.log(JSON.stringify(report.startup));
if (valid.length !== (["sustain", "pilot", "soak"].includes(profile) ? 1 : 5)) process.exitCode = 1;
