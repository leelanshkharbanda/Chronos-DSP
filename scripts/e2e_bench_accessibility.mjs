// Checks bench accessibility and appearance in a real, authenticated native release.
// Uses only disposable data and never prints a desktop grant.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { launchChromium } from "./browser_playwright.mjs";

const [, , releaseArg, evidenceArg] = process.argv;
assert(releaseArg, "Usage: node scripts/e2e_bench_accessibility.mjs <release> [evidence-folder]");
const release = resolve(releaseArg);
const scratch = await mkdtemp(join(tmpdir(), "chronos-bench-accessibility-"));
const grantFile = join(scratch, "grant");
const opener = join(scratch, "opener");
const control = resolve("examples/projects/cochannel/cochannel.chronos.json");
const checks = [];
const problems = [];
let browser;
let app;

const freePort = async () => {
  const server = createServer().listen(0, "127.0.0.1");
  await once(server, "listening");
  const { port } = server.address();
  server.close();
  await once(server, "close");
  return port;
};
const button = (page, name) => page.getByRole("button", { name, exact: true });
const link = (page, name) => page.getByRole("link", { name, exact: true });
const status = (page) => page.locator("#local-project .project-save-status");
const waitFrame = (page, tick) => page.waitForFunction((n) => window.lastFrame?.tick === n, tick);

async function openRF(page) {
  const tab = page.getByRole("tab", { name: "RF Experiment", exact: true });
  if (!(await tab.isVisible())) {
    await button(page, "Properties").press("Enter");
  }
  await tab.waitFor({ state: "visible" });
  if (await tab.getAttribute("aria-selected") !== "true") {
    const controls = page.getByRole("tab", { name: "Controls", exact: true });
    await controls.press("Home");
    await page.keyboard.press("End");
  }
  await page.locator("#rf-bench-title").waitFor({ state: "visible" });
}

async function contrast(control, property, limit, against = "self") {
  const result = await control.evaluate((el, [property, against]) => {
    const ctx = document.createElement("canvas").getContext("2d", { willReadFrequently: true });
    const style = getComputedStyle(el);
    let surface = against === "self" ? el : el.parentElement;
    while (surface && getComputedStyle(surface).backgroundColor === "rgba(0, 0, 0, 0)") {
      surface = surface.parentElement;
    }
    const foreground = style[property];
    const background = getComputedStyle(surface).backgroundColor;
    const luminance = (color) => {
      ctx.clearRect(0, 0, 1, 1);
      ctx.fillStyle = color;
      ctx.fillRect(0, 0, 1, 1);
      const rgba = ctx.getImageData(0, 0, 1, 1).data;
      if (rgba[3] !== 255) throw new Error("Expected an opaque foreground or surface: " + color);
      return [0.2126, 0.7152, 0.0722].reduce((sum, weight, index) => {
        const value = rgba[index] / 255;
        return sum + weight * (value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
      }, 0);
    };
    const a = luminance(foreground);
    const b = luminance(background);
    return { foreground, background, ratio: (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05) };
  }, [property, against]);
  assert(result.ratio >= limit, property + ` should reach ${limit}:1: ` + JSON.stringify(result));
  return result.ratio;
}

async function qualifyProjectContrast(page) {
  const project = page.locator("#local-project");
  const projects = project.getByRole("link", { name: "Projects", exact: true });
  const title = project.getByRole("textbox", { name: "Project name", exact: true });
  assert.equal(await title.inputValue(), "Cochannel contrast fixture");
  const ratios = [
    await contrast(projects, "color", 4.5),
    await contrast(title, "color", 4.5),
    await contrast(title, "borderTopColor", 3, "outside"),
    await contrast(project.locator(".project-current-case"), "color", 4.5),
    await contrast(project.locator(".project-save-status"), "color", 4.5)
  ];
  await projects.press("Tab");
  assert(await title.evaluate((el) => el === document.activeElement && el.matches(":focus-visible")));
  assert.equal(await title.evaluate((el) => getComputedStyle(el).outlineWidth), "2px");
  ratios.push(await contrast(title, "outlineColor", 3, "outside"));
  await title.press("Shift+Tab");
  assert(await projects.evaluate((el) => el === document.activeElement && el.matches(":focus-visible")));
  ratios.push(await contrast(projects, "outlineColor", 3));
  return Math.min(...ratios).toFixed(2);
}

async function qualifyInvalidRFContrast(page) {
  const error = page.locator("#rf-problem");
  const input = page.getByRole("group", { name: "tx-west" }).getByRole("spinbutton", { name: "Transmit power (dBm)" });
  assert(await input.evaluate((el) => el === document.activeElement && el.matches(":focus-visible")));
  const ratios = [
    await contrast(error, "color", 4.5),
    await contrast(input, "color", 4.5),
    await contrast(input, "borderTopColor", 3, "outside"),
    await contrast(input, "outlineColor", 3, "outside"),
  ];
  return Math.min(...ratios).toFixed(2);
}

async function tabTo(page, target, limit = 64) {
  for (let index = 0; index < limit; index++) {
    if (await target.evaluate((el) => el === document.activeElement)) return;
    await page.keyboard.press("Tab");
  }
  assert.fail("Keyboard Tab did not reach " + target);
}

const cameraOf = (stage) => stage.evaluate((element) => {
  const data = {};
  element.dispatchEvent(new CustomEvent("chronos:bench-view-capture", { detail: data }));
  return data.three;
});

async function qualifyContextLoss(page, origin) {
  await page.setViewportSize({ width: 1600, height: 1000 });
  await page.emulateMedia({ colorScheme: "dark", reducedMotion: "reduce" });
  await page.goto(origin + "/studio");
  await tabTo(page, page.locator("#start-wall-lab"));
  await page.keyboard.press("Enter");
  await waitFrame(page, 7);

  const stage = page.getByRole("application", { name: "Interactive 3D propagation stage" });
  const webgl = stage.locator("canvas[data-engine]");
  const fallback = page.getByLabel("Top-down view of the simulated scene", { exact: true });
  await webgl.waitFor({ state: "visible" });
  await tabTo(page, stage);
  await page.keyboard.press("3");
  await page.keyboard.press("]");
  const camera = await cameraOf(stage);
  assert(camera.selectedNode);
  const before = await page.evaluate(() => ({
    revision: window.lastFrame.frame_revision, tick: window.lastFrame.tick,
    paths: window.lastFrame.paths, engine: window.lastFrame.metrics.radio.engine
  }));
  await webgl.evaluate((canvas) => {
    const ctx = canvas.getContext("webgl2");
    const extension = ctx?.getExtension("WEBGL_lose_context");
    if (!extension) throw new Error("Browser must supply the real context loss extension");
    window.__qaLostWebGL = { ctx, extension };
    extension.loseContext();
  });
  await fallback.waitFor({ state: "visible" });
  await page.getByRole("status").filter({ hasText: /3D graphics connection was lost/ }).waitFor();
  assert(await fallback.evaluate((el) => el === document.activeElement));
  assert(!await stage.isVisible());
  assert.equal(await button(page, "Top-down").getAttribute("aria-pressed"), "true");
  assert.deepEqual(await page.evaluate(() => ({
    revision: window.lastFrame.frame_revision, tick: window.lastFrame.tick,
    paths: window.lastFrame.paths, engine: window.lastFrame.metrics.radio.engine
  })), before, "a renderer failure must not remeasure or advance the experiment");
  if (evidenceArg) await page.screenshot({ path: join(evidenceArg, "webgl-loss-paused-1600.png") });

  await page.evaluate(() => window.__qaLostWebGL.extension.restoreContext());
  await page.waitForFunction(() => !window.__qaLostWebGL.ctx.isContextLost());
  assert(await fallback.isVisible(), "hardware recovery must not steal 2D focus");
  await button(page, "3D").press("Enter");
  await webgl.waitFor({ state: "visible" });
  const restored = await cameraOf(stage);
  for (const key of ["position", "target"]) {
    assert(camera[key].every((value, index) => Math.abs(value - restored[key][index]) < 1e-9), key);
  }
  for (const key of ["zoom", "selectedNode", "focusedNode"]) assert.equal(restored[key], camera[key], key);
  await waitFrame(page, 7);
  checks.push("actual-webgl-loss-pause-focus-and-explicit-recovery");
}

async function choosePlot(page, label, mode) {
  const options = page.locator(".bench-plot-options > summary");
  const tab = page.getByRole("tab", { name: label, exact: true });
  if (!await tab.isVisible()) await options.press("Enter");
  const now = page.locator("[data-telemetry-tab][aria-selected=true]");
  for (let i = 0; i < 8 && await now.getAttribute("data-telemetry-tab") !== mode; i++) {
    await now.press("ArrowRight");
  }
  assert.equal(await tab.getAttribute("aria-selected"), "true");
  await options.press("Enter");
  await page.locator("#chart-" + mode + " canvas").waitFor({ state: "visible" });
}

const drawnPlot = (page, key) => page.locator("#chart-" + key).evaluate((el) => {
  const option = window.echarts.getInstanceByDom(el).getOption();
  const data = option.series[0].data;
  return {
    zoom: (option.dataZoom || []).map(({ start, end }) => [start, end]),
    rows: data.map((item) => Array.isArray(item) ? item : item.value)
  };
});

async function qualifyPlots(page) {
  const plots = [
    ["Constellation", "constellation", /renderer amplitude/],
    ["Spectrum", "spectrum", /Frequency \(Hz\)/],
    ["BER", "ber", /Block BER \(fraction\)/],
    ["CIR", "pdp", /Excess delay \((ns|µs)\)/],
    ["H(f)", "hf", /Relative magnitude \(dB\)/],
  ];
  let tick = 7;
  const step = page.locator("#bench-transport").getByRole("button", { name: "Step", exact: true });
  for (const [label, key, unit] of plots) {
    await choosePlot(page, label, key);
    await page.getByRole("button", { name: "Zoom in", exact: true }).press("Enter");
    let before = await drawnPlot(page, key);
    assert(before.rows.length > 0, key);
    assert(before.zoom.length > 0 && before.zoom.every(([start, end]) => start > 0 && end < 100), key + " zoom");
    await page.getByRole("button", { name: "Reset zoom", exact: true }).press("Enter");
    before = await drawnPlot(page, key);
    assert(before.zoom.every(([start, end]) => start === 0 && end === 100), key + " reset");
    await page.getByRole("button", { name: "Freeze plot", exact: true }).press("Enter");
    await step.press("Enter");
    await waitFrame(page, tick + 1);
    assert.deepEqual((await drawnPlot(page, key)).rows, before.rows, key + " frozen primary series");
    assert.match(await page.locator("[data-plot-readout]").innerText(), new RegExp("Frozen .*tick " + tick + "\\b"));
    await page.getByRole("button", { name: "Plot table", exact: true }).press("Enter");
    const table = page.getByRole("region", { name: "Plot data table" }).getByRole("table");
    assert.match(await table.getByRole("columnheader").allTextContents().then((list) => list.join(" ")), unit);
    const row = page.getByRole("slider", { name: "Plot row", exact: true });
    await row.press("Home");
    const index = before.rows.length > 1 ? 1 : 0;
    if (index) await row.press("ArrowRight");
    const plotted = before.rows[index];
    assert.deepEqual(await table.locator("[data-current-sample] td").allTextContents(), [index, ...plotted].map(String));
    const saved = page.waitForEvent("download");
    await page.getByRole("button", { name: "Export plot CSV", exact: true }).press("Enter");
    const file = await saved;
    assert.equal(file.suggestedFilename(), `chronos-${key}-tick-${tick}.csv`);
    const [header, ...records] = (await readFile(await file.path(), "utf8")).trim().split(/\r?\n/);
    assert.match(header, unit);
    assert.equal(records.length, before.rows.length);
    const [exportTick, revision, seed, receiver, exportIndex, x, y] = records[index].split(",");
    assert.equal(Number(exportTick), tick);
    assert(revision.length > 0 && seed.length > 0 && receiver.includes("rx1"), key + " provenance");
    assert.equal(Number(exportIndex), index);
    assert([Number(x), Number(y)].every((value, i) => value === plotted[i]));
    await page.getByRole("button", { name: "Plot table", exact: true }).press("Enter");
    await page.getByRole("button", { name: "Resume plot", exact: true }).press("Enter");
    tick += 1;
    assert.match(await page.locator("[data-plot-readout]").innerText(), new RegExp("tick " + tick + "\\b"));
    checks.push(key + "-axes-freeze-tick-cursor-table-exact-csv");
  }
  await choosePlot(page, "Waveform", "waveform");
  await page.getByRole("button", { name: "Zoom in", exact: true }).press("Enter");
  assert((await drawnPlot(page, "waveform")).zoom.some(([start, end]) => start > 0 && end < 100));
  await page.getByRole("button", { name: "Reset zoom", exact: true }).press("Enter");
  assert((await drawnPlot(page, "waveform")).zoom.every(([start, end]) => start === 0 && end === 100));
  checks.push("waveform-keyboard-zoom-and-reset");
}

async function main() {
  const port = await freePort();
  await writeFile(opener, '#!/bin/sh\numask 077\nprintf "%s\\n" "$1" > "$CAPTURE_GRANT"\n', { mode: 0o700 });
  app = spawn(join(release, "bin", "chronos-studio"), ["--port", String(port)], {
    env: {
      PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
      HOME: scratch,
      TMPDIR: scratch,
      CHRONOS_DESKTOP_DATA_DIR: join(scratch, "private"),
      CHRONOS_DESKTOP_BROWSER: opener,
      CAPTURE_GRANT: grantFile,
      ERL_FLAGS: "+S 2:2 +A 2 +SDcpu 1 +SDio 1",
    },
    stdio: "ignore",
  });
  let url;
  for (let attempt = 0; attempt < 180; attempt++) {
    assert.equal(app.exitCode, null, "Native Studio exited during startup");
    const grant = await readFile(grantFile, "utf8").catch(() => "");
    if (grant.trim()) {
      url = new URL(grant.trim());
      break;
    }
    await sleep(50);
  }
  assert(url);

  assert(url);
  browser = await launchChromium();
  const context = await browser.newContext({
    viewport: { width: 1280, height: 900 }, colorScheme: "dark", reducedMotion: "reduce",
  });
  const page = await context.newPage();
  page.on("pageerror", (error) => problems.push(error.message));
  page.setDefaultTimeout(8000);
  await page.goto(url.href);
  await page.waitForURL("**/studio");
  await link(page, "Open projects").press("Enter");
  await page.getByRole("textbox", { name: "Project name", exact: true }).fill("Cochannel contrast fixture");
  await page.locator('input[type="file"]').setInputFiles(control);
  await button(page, "Import copy").press("Enter");
  await page.getByRole("heading", { name: "Cochannel contrast fixture", exact: true }).waitFor();
  await link(page, "Open saved project").press("Enter");
  await status(page).filter({ hasText: "Saved · revision 1" }).waitFor();
  await waitFrame(page, 7);
  assert.equal(await page.evaluate(() => window.lastFrame.metrics.radio.engine), "native");
  await openRF(page);
  await button(page, "Set up RF experiment").press("Enter");
  await page.getByLabel("Physical receiver", { exact: true }).selectOption("desk");
  await page.getByLabel("Serving transmitter", { exact: true }).selectOption({ label: "tx-west" });

  if (evidenceArg) await mkdir(evidenceArg, { recursive: true });
  const failures = [];
  for (const width of [1280, 900]) {
    await page.setViewportSize({ width, height: 900 });
    for (const colorScheme of ["dark", "light"]) {
      await page.emulateMedia({ colorScheme });
      if (!(await page.locator("#rf-bench-title").isVisible())) await openRF(page);
      const test = async (name, qualify) => {
        try {
          checks.push(name + "-" + width + "-" + colorScheme + "-" + await qualify(page) + ":1");
        } catch (error) {
          failures.push(name + "-" + width + "-" + colorScheme + ": " + error.message);
        }
      };
      await test("project-header", qualifyProjectContrast);
      const west = page.getByRole("group", { name: "tx-west" });
      await west.getByLabel("Transmit power (dBm)").fill("-1");
      await button(page, "Measure tick 7").press("Enter");
      await page.getByRole("alert").filter({ hasText: "Use an integer from 0 to 30 dBm." }).waitFor();
      await page.waitForFunction(() => document.activeElement?.getAttribute("aria-invalid") === "true");
      await test("invalid-rf", qualifyInvalidRFContrast);
      if (evidenceArg) {
        await page.evaluate(() => window.scrollTo(0, 0));
        await page.screenshot({ path: join(evidenceArg, "rf-access-" + width + "-" + colorScheme + ".png") });
      }
      await west.getByLabel("Transmit power (dBm)").fill("10");
      await button(page, "Measure tick 7").press("Enter");
      await page.locator("#rf-reading-id").filter({ hasText: "receiver desk" }).waitFor();
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 2));
    }
  }
  assert.deepEqual(failures, []);
  await qualifyContextLoss(page, url.origin);
  await qualifyPlots(page);
  assert.deepEqual(problems, []);
}

try {
  await main();
  console.log(JSON.stringify({ checks, browserErrors: problems }));
} finally {
  if (browser) await browser.close();
  if (app && app.exitCode === null) {
    const exited = once(app, "exit");
    app.kill("SIGTERM");
    await exited;
  }
  await rm(scratch, { recursive: true, force: true });
}
