#!/usr/bin/env node
// B2 headless browser check: prove the sample-rate control reaches the running
// NIF-backed LiveView and that BOTH the waveform and PDP canvases visibly differ
// at 48 kHz / 10 MHz / 100 MHz while the simulation is paused at one tick.
//
// It starts from the running app (default http://localhost:4001, the MIX_ENV=test
// endpoint), switches to the `statistical_tdl` scenario, pauses, then drives the
// #sample-rate select through real change events. Every capture is a paused
// `current_frame` at the same server tick. Canvas PNGs are sha256-hashed.
//
// Use `localhost`, not `127.0.0.1`: the test endpoint's check_origin allows the
// localhost origin, while a 127.0.0.1 Origin is rejected with a 403 on the
// LiveView websocket (no socket -> no chart hook -> no canvas). The test server
// binds 127.0.0.1:4001 and ignores PORT (the PORT/runtime endpoint config is
// prod-only); override the host/port with BASE_URL for a dev server, e.g.
// BASE_URL=http://127.0.0.1:4000 against `mix phx.server`.
//
// The default `orbit` scene's multipath spread (~10 ns) is below even the 10 MHz
// (100 ns) sample period, so its low/mid-rate PDP is physically one unresolved
// bin at both 48k and 10M. The statistical TDL scenario (310 ns spread, six
// profile taps) is the rate/delay feature's own scenario and is what resolves
// across all three rates; it is the same scenario the SimServer rate tests use.
//
// Run (with `MIX_ENV=test mix phx.server` already up on 127.0.0.1:4001):
//   node scripts/verify_rate_canvases.mjs
//   BASE_URL=http://localhost:4001 OUT_DIR=/tmp/rate-hashes node scripts/verify_rate_canvases.mjs
//   PLAYWRIGHT_MODULE=/abs/path/to/playwright/index.mjs node scripts/verify_rate_canvases.mjs

import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const BASE_URL = process.env.BASE_URL || "http://localhost:4001";
const OUT_DIR = process.env.OUT_DIR || join(tmpdir(), "chronos-rate-canvases");
const RATES = [48_000, 10_000_000, 100_000_000];
const RATE_LABEL = { 48000: "48k", 10000000: "10M", 100000000: "100M" };

// Resolve playwright: explicit env, normal node resolution, then the copy
// installed in the sibling ui_oracle tooling (main repo or a worktree).
async function loadPlaywright() {
  if (process.env.PLAYWRIGHT_MODULE) {
    return import(pathToFileURL(process.env.PLAYWRIGHT_MODULE).href);
  }
  try {
    return await import("playwright");
  } catch {
    /* fall through to known locations */
  }
  const candidates = [
    "../../../tools/ui_oracle/node_modules/playwright/index.mjs", // <root>/scripts -> main repo
    "../../tools/ui_oracle/node_modules/playwright/index.mjs",
    "/Users/leelanshkharbanda/Chronos-DSP/tools/ui_oracle/node_modules/playwright/index.mjs"
  ];
  for (const candidate of candidates) {
    try {
      const spec = candidate.startsWith("/")
        ? pathToFileURL(candidate).href
        : new URL(candidate, import.meta.url).href;
      return await import(spec);
    } catch {
      /* try next */
    }
  }
  throw new Error(
    "playwright not found. Set PLAYWRIGHT_MODULE to the playwright entry, e.g. " +
      "PLAYWRIGHT_MODULE=/Users/leelanshkharbanda/Chronos-DSP/tools/ui_oracle/node_modules/playwright/index.mjs"
  );
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sha12 = (buf) => createHash("sha256").update(buf).digest("hex").slice(0, 12);

async function canvasHash(page, containerSel) {
  const canvas = page.locator(`${containerSel} canvas`).first();
  let buf;
  try {
    await canvas.waitFor({ state: "visible", timeout: 5000 });
    buf = await canvas.screenshot();
  } catch {
    buf = await page.locator(containerSel).first().screenshot();
  }
  return { hash: sha12(buf), buf };
}

// Poll the waveform canvas until its hash changes from `before`, proving the
// paused rate-change frame was pushed and drawn (renderFrame updates both
// charts in one rAF). Returns true if a change was observed.
async function waitForRedraw(page, before, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    await sleep(300);
    const { hash } = await canvasHash(page, "#chart-waveform");
    if (hash !== before) return true;
  }
  return false;
}

async function optionValueForRate(page, rate) {
  const options = await page.$$eval("#sample-rate option", (els) =>
    els.map((e) => ({ value: e.value, rate: Number(e.value) }))
  );
  const match = options.find((o) => Number.isFinite(o.rate) && Math.abs(o.rate - rate) < rate * 1e-6);
  if (!match) {
    throw new Error(`no #sample-rate option for rate ${rate}; options=${JSON.stringify(options)}`);
  }
  return match.value;
}

async function main() {
  const { chromium } = await loadPlaywright();
  mkdirSync(OUT_DIR, { recursive: true });

  const browser = await chromium.launch();
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1 });
  const page = await context.newPage();
  const errors = [];
  page.on("console", (msg) => {
    if (msg.type() === "error") errors.push({ kind: "console.error", text: msg.text() });
  });
  page.on("pageerror", (err) => errors.push({ kind: "pageerror", text: String(err) }));

  const report = { baseUrl: BASE_URL, outDir: OUT_DIR, startedAt: new Date().toISOString(), hashes: {}, steps: [] };

  try {
    await page.goto(BASE_URL, { waitUntil: "load", timeout: 45000 });
    await page.waitForSelector("#sample-rate", { timeout: 45000 });
    await page.waitForSelector("#chart-waveform canvas", { timeout: 45000 });
    await page.waitForSelector("#chart-pdp canvas", { timeout: 45000 });
    await sleep(1000); // let the first sim_frame + charts settle

    // Use the scenario that actually resolves taps across all three rates.
    const tdlButton = page.getByRole("button", { name: /Statistical TDL/ });
    await tdlButton.waitFor({ state: "visible", timeout: 10000 });
    await tdlButton.click();
    await sleep(1500); // scenario reset + frame + chart redraw

    // Pause: the Play/Pause button shows "Pause" while running. Wait for "Play".
    await page.getByRole("button", { name: "Pause", exact: true }).click();
    await page.getByRole("button", { name: "Play", exact: true }).waitFor({ state: "visible", timeout: 10000 });
    await sleep(700); // let any in-flight tick settle; sim is now frozen

    // Drive every rate through a REAL select change while paused. The default
    // rate is 48k, so visit 10M first, then 48k, then 100M: each select differs
    // from the previous value, so each fires phx-change -> set_sample_rate ->
    // current_frame (no tick advance). All three captures are the same paused
    // server tick/world. Capture order differs from rate order; hashes are
    // keyed by rate.
    const sequence = [
      { select: 10_000_000, capture: 10_000_000 },
      { select: 48_000, capture: 48_000 },
      { select: 100_000_000, capture: 100_000_000 }
    ];

    for (const step of sequence) {
      const value = await optionValueForRate(page, step.select);
      const before = (await canvasHash(page, "#chart-waveform")).hash;

      await page.selectOption("#sample-rate", value);
      const changed = await waitForRedraw(page, before);
      await sleep(500); // ECharts setOption + canvas paint settle for both charts

      const wf = await canvasHash(page, "#chart-waveform");
      const pdp = await canvasHash(page, "#chart-pdp");
      const selected = await page.$eval("#sample-rate", (el) => el.value);

      const rate = step.capture;
      report.hashes[rate] = {
        label: RATE_LABEL[rate],
        waveform: wf.hash,
        pdp: pdp.hash,
        selectedValue: selected,
        redrawObserved: changed
      };
      report.steps.push({ rate, selectedValue: selected, redrawObserved: changed });

      writeFileSync(join(OUT_DIR, `${RATE_LABEL[rate]}-waveform.png`), wf.buf);
      writeFileSync(join(OUT_DIR, `${RATE_LABEL[rate]}-pdp.png`), pdp.buf);

      console.log(
        `  ${RATE_LABEL[rate].padEnd(4)} selected=${selected.padEnd(10)} ` +
          `waveform=${wf.hash} pdp=${pdp.hash} redraw=${changed}`
      );
    }

    const wfHashes = RATES.map((r) => report.hashes[r]?.waveform);
    const pdpHashes = RATES.map((r) => report.hashes[r]?.pdp);
    const wfDistinct = new Set(wfHashes).size === 3 && wfHashes.every(Boolean);
    const pdpDistinct = new Set(pdpHashes).size === 3 && pdpHashes.every(Boolean);

    report.waveformDistinct = wfDistinct;
    report.pdpDistinct = pdpDistinct;
    report.consoleErrors = errors;
    report.finishedAt = new Date().toISOString();

    console.log("\nSix canvas hashes (waveform | pdp) at one paused tick:");
    for (const r of RATES) {
      const h = report.hashes[r];
      console.log(`  ${RATE_LABEL[r].padEnd(4)} ${h.waveform}  ${h.pdp}`);
    }
    console.log(`\nwaveform hashes distinct across 48k/10M/100M: ${wfDistinct}`);
    console.log(`PDP hashes distinct across 48k/10M/100M:      ${pdpDistinct}`);
    console.log(`console/page errors: ${errors.length}`);
    console.log(`artifacts: ${OUT_DIR}`);

    writeFileSync(join(OUT_DIR, "report.json"), JSON.stringify(report, null, 2));

    if (errors.length) {
      console.error("Console/page errors were captured:", JSON.stringify(errors, null, 2));
    }
    if (!wfDistinct || !pdpDistinct) {
      console.error("FAIL: expected three distinct hashes for BOTH waveform and PDP.");
      process.exitCode = 1;
    } else {
      console.log("PASS: waveform and PDP canvases each differ at 48k/10M/100M, paused.");
    }
  } catch (err) {
    report.error = String(err && err.stack ? err.stack : err);
    report.finishedAt = new Date().toISOString();
    writeFileSync(join(OUT_DIR, "report.json"), JSON.stringify(report, null, 2));
    console.error("Verification script error:", err);
    process.exitCode = 2;
  } finally {
    await browser.close();
  }
}

main();
