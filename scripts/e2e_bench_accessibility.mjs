// Checks bench accessibility and appearance in a real, authenticated native release.
// Uses only disposable data and never prints a desktop grant.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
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
  if (!await tab.isVisible()) await button(page, "Properties").click();
  await tab.click();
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

async function qualifyPinAnnouncements(page, origin) {
  await page.setViewportSize({ width: 1280, height: 850 });
  await page.goto(origin + "/studio");
  await tabTo(page, page.locator("#start-wall-lab"));
  await page.keyboard.press("Enter");
  await waitFrame(page, 7);

  const live = page.getByRole("status").and(page.locator("#toast"));
  assert.equal(await live.textContent(), "");
  assert.equal(await live.getAttribute("aria-atomic"), "true");
  assert.equal(await live.getAttribute("aria-live"), "polite");
  const initialRegion = await live.elementHandle();
  const status = async (text) => {
    await live.filter({ hasText: text }).waitFor();
    assert.equal(await live.textContent(), text);
    assert(await live.evaluate((el, initial) => el === initial, initialRegion));
  };
  const toolbar = button(page, "Pin baseline");
  const guide = button(page, "Pin baseline for this lab");
  assert.equal(await toolbar.count(), 1);
  assert.equal(await guide.count(), 1);

  await tabTo(page, toolbar);
  await page.keyboard.press("Enter");
  await status("Pinned Open field at tick 7.");
  const clear = button(page, "Clear baseline");
  assert(await clear.evaluate((el) => el === document.activeElement));
  await page.keyboard.press("Enter");
  await status("Baseline cleared.");
  assert(await toolbar.evaluate((el) => el === document.activeElement));

  await tabTo(page, guide);
  await page.keyboard.press("Enter");
  await status("Pinned Open field at tick 7. Next: Add concrete wall.");
  await page.waitForFunction(() => document.activeElement?.id === "wall-lab-add");
  assert.equal(await page.evaluate(() => window.lastFrame.tick), 7);
  await initialRegion.dispose();
  checks.push("persistent-announcement-region-distinct-toolbar-and-guided-pins-and-focus");
}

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

async function openInspector(page, tab) {
  const tabList = page.getByRole("tablist", { name: "Inspector", exact: true });
  if (!await tabList.isVisible()) await button(page, "Properties").press("Enter");
  await tabList.getByRole("tab", { selected: true }).press("Home");
  const selected = tabList.getByRole("tab", { name: tab, exact: true });
  if (tab === "Scene & Walls") await page.keyboard.press("ArrowRight");
  assert.equal(await selected.getAttribute("aria-selected"), "true");
}

async function studioExport(page) {
  const detail = await page.context().newPage();
  try {
    assert(page.url().endsWith("/bench"));
    await detail.goto(page.url().slice(0, -"/bench".length));
    const saved = detail.waitForEvent("download");
    await link(detail, "Export saved JSON").press("Enter");
    return JSON.parse(await readFile(await (await saved).path(), "utf8"));
  } finally {
    await detail.close();
  }
}

const activeCase = (p) => [p.baseline, ...p.variants].find((item) => item.id === p.active_variant);
const saveCase = async (page) => {
  await button(page, "Save").press("Enter");
  await status(page).filter({ hasText: /^Saved · revision / }).waitFor();
};

async function qualifyAuthoredPair(page, origin) {
  await page.setViewportSize({ width: 1600, height: 950 });
  await page.goto(origin + "/studio");
  await link(page, "Open projects").press("Enter");
  await link(page, "New blank project").press("Enter");
  await waitFrame(page, 0);
  await choosePlot(page, "H(f)", "hf");
  assert.deepEqual((await drawnPlot(page, "hf")).rows, []);
  assert.match(await page.locator("[data-plot-readout]").innerText(), /No plot rows/);
  assert(await page.getByRole("button", { name: "Export plot CSV" }).isDisabled());
  await choosePlot(page, "Waveform", "waveform");
  checks.push("blank-no-path-channel-response-is-missing-not-a-false-flat-trace");
  await openInspector(page, "Scene & Walls");
  const editor = page.locator("#world-authoring");
  await editor.locator(":scope > summary").press("Enter");
  await page.locator("#world-add-radio-details > summary").press("Enter");
  const newRadio = page.locator("#world-add-radio");
  await newRadio.getByRole("button", { name: "Add radio" }).press("Enter");
  await page.waitForFunction(() => window.lastFrame.nodes.length === 1);
  await page.locator("#world-radio-type").selectOption("rx");
  await page.locator("#world-new-x").fill("2");
  await newRadio.getByRole("button", { name: "Add radio" }).press("Enter");
  await page.waitForFunction(() => window.lastFrame.paths.some((path) => path.kind === "los"));
  await page.getByRole("textbox", { name: "Project name", exact: true }).fill("Authored Tx and 2m Rx");
  await saveCase(page);
  await page.waitForURL((url) => url.pathname.endsWith("/bench"));
  await waitFrame(page, 0);
  const baselineProject = await studioExport(page);
  const baselineCase = activeCase(baselineProject);
  assert.equal(baselineCase.checkpoint.world.walls.length, 0);

  await openInspector(page, "Controls");
  const budget = page.locator("#link-budget");
  const disclosure = page.locator("details:has(#link-budget) > summary");
  if (!await budget.isVisible()) await disclosure.press("Enter");
  assert.equal(await budget.inputValue(), "absolute");
  const stage = page.getByRole("application", { name: "Interactive 3D propagation stage" });
  await stage.press("3");
  await stage.press("]");
  const pinnedCamera = await cameraOf(stage);
  await page.locator("#bench-transport").getByRole("button", { name: "Pin baseline" }).press("Enter");
  await page.locator(".bench-case-mark.is-pinned").waitFor();
  assert.equal(await page.locator("#toast").innerText(), "Pinned Authored world at tick 0.");
  await openInspector(page, "Scene & Walls");
  if (!await editor.evaluate((details) => details.open)) await editor.locator(":scope > summary").press("Enter");
  await page.locator("#world-add-wall-details > summary").press("Enter");
  const addWall = page.locator("#world-add-wall");
  await addWall.getByRole("button", { name: "Add exact wall" }).press("Enter");
  await page.waitForFunction(() => window.lastFrame.paths.some((path) => path.kind === "transmission"));
  await saveCase(page);
  const variantProject = await studioExport(page);
  const variantCase = activeCase(variantProject);
  assert.equal(variantCase.checkpoint.world.walls.length, 1);
  assert.deepEqual(baselineCase.settings, variantCase.settings);
  assert.equal(baselineCase.settings.values.tick, 0);
  assert.equal(baselineCase.settings.values.seed, 1);
  assert.equal(variantCase.expected.effective_seed, baselineCase.expected.effective_seed);
  assert.equal(baselineCase.receiver_id, variantCase.receiver_id);

  await stage.press("1");
  await stage.press("]");
  const variantCamera = await cameraOf(stage);
  const compare = page.locator("#bench-open-compare");
  await compare.press("Enter");
  await page.waitForFunction(() => document.activeElement.id === "bench-comparison-title");
  const power = page.locator("#bench-power-comparison tr[data-quantity=observed_block_power]");
  const meanPower = (samplePairs) => samplePairs.reduce((sum, [i, q]) => sum + i * i + q * q, 0) / samplePairs.length;
  const b = meanPower(baselineCase.expected.samples);
  const v = meanPower(variantCase.expected.samples);
  assert.equal(await power.locator("[data-side=baseline]").innerText(), (10 + 10 * Math.log10(b)).toFixed(2) + " dBm");
  assert.equal(await power.locator("[data-side=variant]").innerText(), (10 + 10 * Math.log10(v)).toFixed(2) + " dBm");
  const delta = 10 * Math.log10(v / b); // Both exports use the same 10 dBm amplitude reference.
  assert.equal(await power.locator("[data-side=delta]").innerText(), (delta > 0 ? "+" : "") + delta.toFixed(2) + " dB");
  assert.equal(await page.locator("#bench-input-comparison [data-input=seed] [data-changed]").innerText(), "Same");
  if (evidenceArg) {
    await page.screenshot({ path: join(evidenceArg, "authored-compare-1600.png") });
    await writeFile(join(evidenceArg, "authored-open-baseline.chronos.json"), JSON.stringify(baselineProject) + "\n");
    await writeFile(join(evidenceArg, "authored-concrete-variant.chronos.json"), JSON.stringify(variantProject) + "\n");
  }

  await button(page, "Back to bench").press("Enter");
  await page.waitForFunction(() => document.activeElement.id === "bench-open-compare");
  await stage.waitFor();
  const returnedCamera = await cameraOf(stage);
  assert.equal(returnedCamera.selectedNode, variantCamera.selectedNode);
  for (const key of ["position", "target"]) {
    assert(returnedCamera[key].every((value, i) => Math.abs(value - variantCamera[key][i]) < 1e-8));
  }
  assert(pinnedCamera.selectedNode !== variantCamera.selectedNode);
  checks.push("authored-native-studio-json-iq-to-signed-HTML-delta-" + delta.toFixed(2) + "-dB");
}


async function completeKeyboardLab(page, origin, checkStage = async () => {}) {
  await page.goto(origin + "/studio");
  await tabTo(page, page.locator("#start-wall-lab"));
  await page.keyboard.press("Enter");
  await waitFrame(page, 7);
  await checkStage();
  await tabTo(page, page.locator("#wall-lab-pin"));
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.activeElement.id === "wall-lab-add");
  await checkStage();
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.activeElement.id === "wall-lab-compare");
  assert.equal(await page.evaluate(() => window.lastFrame.walls.length), 1);
  await checkStage();
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.activeElement.id === "bench-comparison-title");
  await tabTo(page, button(page, "Open active frame"));
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.activeElement.id === "wall-lab-compare");
  await checkStage();
  await page.keyboard.press("Shift+Tab");
  assert.equal(await page.evaluate(() => document.activeElement.id), "wall-lab-undo");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame.walls.length === 0);
  await checkStage();
}

async function qualifyCompactWallLab(page, origin) {
  for (const [width, height] of [[1280, 850], [1600, 960]]) {
    await page.setViewportSize({ width, height });
    await completeKeyboardLab(page, origin);
    const properties = page.locator("#bench-inspector-toggle");
    if (await properties.getAttribute("aria-expanded") === "true") await properties.press("Enter");
    await properties.press("Enter");
    await page.waitForFunction(() => document.activeElement.id === "bench-inspector-close");
    await page.keyboard.press("Escape");
    await page.waitForFunction(() => document.activeElement.id === "bench-inspector-toggle");
    checks.push("keyboard-first-lab-and-drawer-focus-" + width);
  }
}

async function qualifyLabWithoutWebGL(originalGrant, startStudio) {
  const invocation = startStudio();
  const [exit] = await once(invocation, "exit");
  assert.equal(exit, 0, "Second native launcher must hand off to the existing instance");
  const next = (await readFile(grantFile, "utf8")).trim();
  assert(next && next !== originalGrant.href, "Second launcher must issue a fresh browser grant");
  const grant = new URL(next);
  assert(grant.origin === originalGrant.origin && grant.pathname === "/desktop" && grant.hash);
  const disabled = await launchChromium({ args: ["--disable-webgl"] });
  try {
    const page = await disabled.newPage({ viewport: { width: 1280, height: 850 }, reducedMotion: "reduce" });
    page.setDefaultTimeout(8000);
    page.on("pageerror", (error) => problems.push(error.message));
    await page.goto(grant.href);
    await page.waitForURL("**/studio");
    assert(await page.evaluate(() => {
      const canvas = document.createElement("canvas");
      return !canvas.getContext("webgl2") && !canvas.getContext("webgl");
    }));
    await completeKeyboardLab(page, grant.origin, async () => {
      await page.getByLabel("Top-down view of the simulated scene", { exact: true }).waitFor();
      assert.equal(await button(page, "Top-down").getAttribute("aria-pressed"), "true");
      assert.equal(await page.locator("#sim-3d canvas").count(), 0);
      assert.equal(await page.evaluate(() => window.lastFrame.metrics.radio.engine), "native");
    });
    assert.match(await page.locator("#stage-renderer-status").innerText(), /WebGL2 is unavailable.*height-aware top-down/);
    if (evidenceArg) await page.screenshot({ path: join(evidenceArg, "keyboard-lab-webgl-disabled-1280.png") });
    checks.push("renderer-disabled-from-launch-native-keyboard-pin-edit-compare-open-undo-at-tick-7");
  } finally {
    await disabled.close();
  }
}

async function qualifyDenseEdit(page) {
  await openInspector(page, "Scene & Walls");
  const editor = page.locator("#world-authoring");
  if (!await editor.evaluate((details) => details.open)) await editor.locator(":scope > summary").press("Enter");
  const builder = page.locator("#world-add-wall-details");
  if (!await builder.evaluate((details) => details.open)) await builder.locator("summary").press("Enter");
  for (let count = 2; count <= 20; count++) {
    const x = -4.5 + ((count - 2) % 10);
    const y = count <= 11 ? 2.5 : -3.5;
    for (const [field, value] of Object.entries({ ax: x, bx: x, ay: y, by: y + .5 })) {
      await page.locator("#world-add-" + field).fill(String(value));
    }
    await button(page, "Add exact wall").press("Enter");
    await page.waitForFunction((count) => window.lastFrame.walls.length === count, count);
  }
  await builder.locator("summary").press("Enter");
  const stage = page.getByRole("application", { name: "Interactive 3D propagation stage" });
  const selection = page.getByRole("combobox", { name: "Edit object", exact: true });
  const options = (await selection.getByRole("option").allTextContents()).map((text) => text.trim());
  assert(options.includes("TX · tx1"));
  assert.equal(options.filter((name) => name.startsWith("Wall · ")).length, 20);
  assert.match(await page.locator("#bench-los-blocked").innerText(), /No direct line of sight/);
  const focusTx = page.getByRole("button", { name: "Focus camera on TX tx1", exact: true });
  await focusTx.press("Enter");
  await page.waitForFunction(() => document.getElementById("sim-3d").dataset.chronosFocusedNode === "tx1");
  const camera = await cameraOf(stage);
  await button(page, "wall_1").press("Enter");
  await page.waitForFunction(() => document.getElementById("world-entity").value === "wall:wall_1");
  const assertSelected = () => page.waitForFunction(() => {
    const d = document.documentElement.dataset;
    return d.chronos3dSelectedWall === "wall_1" && d.chronos2dSelectedWall === "wall_1";
  });
  await assertSelected();
  await button(page, "Top-down").press("Enter");
  const fallback = page.getByLabel("Top-down view of the simulated scene", { exact: true });
  await fallback.waitFor({ state: "visible" });
  const wall = page.getByRole("form", { name: "Exact wall dimensions", exact: true });
  await wall.getByRole("spinbutton", { name: "Bottom Z (m)", exact: true }).fill("0.25");
  await wall.getByRole("button", { name: "Set wall dimensions" }).press("Enter");
  await page.waitForFunction(() => window.lastFrame?.tick === 0 && window.lastFrame.paths.some((p) => p.kind === "los") &&
    Math.min(...window.lastFrame.walls.find((w) => w.id === "wall_1").vertices.map((point) => point[2])) === .25);
  assert(!await page.locator("#bench-los-blocked").isVisible());
  await assertSelected();
  assert.equal(await selection.inputValue(), "wall:wall_1");
  await page.waitForFunction(() => window.__qaPlanLabels?.some((text) => text.startsWith("wall_1 · concrete")));
  const labels = await page.evaluate(() => window.__qaPlanLabels);
  assert(labels.includes("TX · tx1") && labels.includes("RX · rx1"));
  assert.equal(labels.filter((text) => /^(Wall|wall_)/.test(text)).length, 1);
  assert(!await page.locator("[data-plot-row-controls]").isVisible());
  if (evidenceArg) {
    await wall.scrollIntoViewIfNeeded();
    await page.screenshot({ path: join(evidenceArg, "authored-20-walls-height-aware-1600.png") });
  }
  await button(page, "3D").press("Enter");
  await stage.waitFor({ state: "visible" });
  const returned = await cameraOf(stage);
  assert.equal(returned.focusedNode, camera.focusedNode);
  for (const key of ["position", "target"]) assert(returned[key].every((value, i) => Math.abs(value - camera[key][i]) < 1e-7));
  await assertSelected();
  await stage.locator(".scene-3d-label.is-wall:visible").waitFor();
  assert.deepEqual(await stage.locator(".scene-3d-label.is-wall:visible").allTextContents(), ["wall_1 · concrete"]);
  if (evidenceArg) await page.screenshot({ path: join(evidenceArg, "authored-20-walls-3d.png") });
  checks.push("20-studio-authored-walls-tx-label-blocked-los-height-alternate-stable-selection-and-camera");
}

async function qualifyWalkUnits(page) {
  const walk = page.locator("#walk-test");
  await page.locator("[data-bench-walk-toggle]").press("Enter");
  await walk.getByRole("button", { name: "Walk-Test", exact: true }).press("Enter");
  const step = page.locator("#bench-transport").getByRole("button", { name: "Step", exact: true });
  await step.press("Enter");
  await page.waitForFunction(() => window.__chronosWalkState.samples.at(-1)?.tick === 1);
  await openInspector(page, "Controls");
  const budget = page.locator("#link-budget");
  if (!await budget.isVisible()) await page.locator("details:has(#link-budget) > summary").press("Enter");
  await budget.selectOption("normalized");
  await page.waitForFunction(() => window.lastFrame.metrics.link_budget_mode === "normalized");
  assert.equal(await page.evaluate(() => window.__chronosWalkState.samples.length), 1);
  await step.press("Enter");
  await page.waitForFunction(() => window.__chronosWalkState.samples.at(-1)?.tick === 2);
  const save = page.waitForEvent("download");
  await walk.getByRole("button", { name: "JSON", exact: true }).press("Enter");
  const output = JSON.parse(await readFile(await (await save).path(), "utf8"));
  assert.deepEqual(output.samples.map((row) => [row.tick, row.rssi_unit]), [[1, "dBm"], [2, "relative_linear"]]);
  assert.notEqual(output.samples[0].segment_id, output.samples[1].segment_id);
  for (const [index, segment] of output.segments.entries()) {
    const row = output.samples[index];
    assert(row.receiver_id && Number.isInteger(row.noise_seed) && row.engine === "native");
    assert.equal(segment.segment_id, row.segment_id);
    assert.equal(segment.count, 1);
    assert.equal(segment.power_unit, row.rssi_unit);
    assert.equal(segment.rssi.mean, row.rssi);
  }
  checks.push("actual-walk-json-distinct-dBm-and-relative-linear-segments-no-pooled-average");
  const announcement = page.getByRole("status").and(page.locator("#toast"));
  await announcement.filter({ hasText: "Walk-test JSON saved" }).waitFor();
  const textNode = await announcement.evaluateHandle((el) => el.firstChild);
  const second = page.waitForEvent("download");
  await walk.getByRole("button", { name: "JSON", exact: true }).press("Enter");
  await second;
  await page.waitForFunction((original) => document.getElementById("toast").firstChild !== original, textNode);
  assert.equal(await announcement.textContent(), "Walk-test JSON saved");
  await textNode.dispose();
  checks.push("repeated-user-download-refreshes-the-same-live-region");

}

async function qualifyWalkCsvText(page, origin) {
  const fixture = resolve("examples/projects/open-field-wall.chronos.json");
  const content = await readFile(fixture, "utf8");
  const label = "-west receiver";
  const portable = content
    .replace(/\{\s*"builtin"\s*:\s*"rx1"\s*\}/g, JSON.stringify(label))
    .replaceAll('"rx1"', JSON.stringify(label))
    .replace(/"active_variant":\s*"concrete-wall"/, '"active_variant": "baseline"')
    .replace(/"edited_world":\s*false/g, '"edited_world": true')
    .replace(/"motion":\s*"scenario"/g, '"motion": "linear"');
  // Keep numeric tokens byte-for-byte; re-encoding in JS erases typed floats like 0.0.
  assert.equal(JSON.parse(portable).baseline.receiver_id, label);
  const project = "Imported Walk CSV test";
  const copy = join(scratch, "renamed-receiver.chronos.json");
  await writeFile(copy, portable);
  const cli = JSON.parse(execFileSync(join(release, "bin", "chronos-run"),
    [copy, "--variant", "baseline", "--range", "8:8", "--format", "json"], { encoding: "utf8" }));
  const [rendered] = cli.observations;
  assert.equal(rendered.receiver_id, label);
  assert.equal(rendered.tick, 8);

  await page.goto(origin + "/studio");
  await link(page, "Open projects").press("Enter");
  await page.getByRole("textbox", { name: "Project name", exact: true }).fill(project);
  await page.locator('input[type="file"]').setInputFiles(copy);
  await button(page, "Import copy").press("Enter");
  await page.getByRole("heading", { name: project, exact: true }).waitFor();
  await link(page, "Open saved project").press("Enter");
  await waitFrame(page, 7);
  assert.equal(await page.evaluate(() => window.lastFrame.metrics.rx_id), label);

  const walk = page.locator("#walk-test");
  await page.locator("[data-bench-walk-toggle]").press("Enter");
  await walk.getByRole("button", { name: "Walk-Test", exact: true }).press("Enter");
  await page.locator("#bench-transport").getByRole("button", { name: "Step", exact: true }).press("Enter");
  await page.waitForFunction(() => window.__chronosWalkState.samples.at(-1)?.tick === 8);
  const download = async (name) => {
    const saved = page.waitForEvent("download");
    await walk.getByRole("button", { name, exact: true }).press("Enter");
    return readFile(await (await saved).path(), "utf8");
  };

  const json = JSON.parse(await download("JSON"));
  const [sample] = json.samples;
  assert.equal(json.samples.length, 1);
  assert.equal(sample.receiver_id, label);
  assert.equal(sample.receiver_key, label);
  assert.equal(sample.engine, "native");
  assert.equal(sample.rssi_unit, "dBm");
  assert(sample.rssi < 0);
  assert.equal(sample.rssi, rendered.frame.metrics.radio.observed_block_power);

  const [header, row] = (await download("CSV")).split("\r\n");
  const columns = header.split(",");
  const cells = row.split(",");
  const cell = (key) => cells[columns.indexOf(key)];
  assert.equal(cell("receiver_id"), "'" + label);
  assert.equal(cell("receiver_key"), "'" + label);
  assert.equal(cell("rssi"), String(sample.rssi));
  assert.equal(cell("rssi_unit"), sample.rssi_unit);
  checks.push("native-imported-receiver-walk-csv-safe-text-and-exact-signed-dbm-json");
}

async function qualifySeedMismatch(page, origin) {
  await page.goto(origin + "/studio");
  await page.locator("#start-wall-lab").press("Enter");
  await waitFrame(page, 7);
  await page.locator("#wall-lab-pin").press("Enter");
  await page.locator("#wall-lab-add").press("Enter");
  await page.waitForFunction(() => window.lastFrame.walls.length === 1);
  const tab = page.getByRole("tab", { name: "Config", exact: true });
  if (!await tab.isVisible()) await button(page, "Properties").press("Enter");
  await tab.press("End");
  await page.locator(".config-disclosure > summary").press("Enter");
  const config = await page.getByRole("textbox", { name: "Exported config", exact: true }).inputValue();
  assert.match(config, /^seed=1$/m);
  await page.getByRole("textbox", { name: "Import config", exact: true }).fill(config.replace(/^seed=1$/m, "seed=33"));
  await button(page, "Import config").press("Enter");
  await page.waitForFunction(() => window.lastFrame.tick === 7 && window.lastFrame.effective_seed === 40);
  await page.locator("#bench-open-compare").press("Enter");
  assert.match(await page.locator("#bench-comparison-warning").innerText(), /Project seed/);
  assert.equal(await page.locator("#bench-input-comparison [data-input=seed] [data-changed]").innerText(), "Changed");
  for (const delta of await page.locator("#bench-power-comparison [data-side=delta]").allTextContents()) assert.equal(delta, "—");
  checks.push("actual-config-seed-mismatch-withholds-deltas");
}

async function qualifyCompactReflow(page, origin) {
  await page.goto(origin + "/studio");
  const cdp = await page.context().newCDPSession(page);
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: 640, height: 450, deviceScaleFactor: 2, mobile: false });
  try {
    await tabTo(page, page.locator("#start-wall-lab"));
    await page.keyboard.press("Enter");
    await waitFrame(page, 7);
    await tabTo(page, page.locator("#wall-lab-pin"));
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => document.activeElement.id === "wall-lab-add");
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => document.activeElement.id === "wall-lab-compare");
    assert(await page.evaluate(() => innerWidth === 640 && devicePixelRatio === 2 && document.documentElement.scrollWidth <= innerWidth + 2));
    const properties = page.getByRole("button", { name: "Properties", exact: true });
    await properties.press("Enter");
    await page.waitForFunction(() => document.activeElement.id === "bench-inspector-close");
    const semanticTree = await page.getByRole("complementary", { name: "Properties", exact: true }).ariaSnapshot();
    assert.match(semanticTree, /tab "Scene & Walls"/);
    assert.match(semanticTree, /tab "RF Experiment"/);
    await page.keyboard.press("Escape");
    await page.waitForFunction(() => document.activeElement.id === "bench-inspector-toggle");
    if (evidenceArg) await page.screenshot({ path: join(evidenceArg, "wall-lab-640css-dpr2.png") });
    checks.push("640-css-viewport-at-2x-corresponding-to-1280-wide-at-200pct-keyboard-reflow");
  } finally {
    await cdp.send("Emulation.clearDeviceMetricsOverride");
    await cdp.detach();
  }
}

async function main() {
  const port = await freePort();
  await writeFile(opener, '#!/bin/sh\numask 077\nprintf "%s\\n" "$1" > "$CAPTURE_GRANT"\n', { mode: 0o700 });
  const startStudio = () => spawn(join(release, "bin", "chronos-studio"), ["--port", String(port)], {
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
  app = startStudio();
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
  await context.addInitScript(() => {
    const { clearRect, fillText } = CanvasRenderingContext2D.prototype;
    CanvasRenderingContext2D.prototype.clearRect = function (...args) {
      if (this.canvas.parentElement?.id === "sim-canvas") window.__qaPlanLabels = [];
      return clearRect.apply(this, args);
    };
    CanvasRenderingContext2D.prototype.fillText = function (label, ...args) {
      if (this.canvas.parentElement?.id === "sim-canvas") window.__qaPlanLabels?.push(String(label));
      return fillText.call(this, label, ...args);
    };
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
  const matrix = async (name, qualify) => {
    for (const width of [1280, 900]) {
      await page.setViewportSize({ width, height: 900 });
      for (const colorScheme of ["dark", "light"]) {
        await page.emulateMedia({ colorScheme });
        try {
          checks.push(name + "-" + width + "-" + colorScheme + "-" + await qualify(page) + ":1");
        } catch (error) {
          failures.push(name + "-" + width + "-" + colorScheme + ": " + error.message);
        }
        if (evidenceArg && name === "invalid-rf") {
          await page.evaluate(() => window.scrollTo(0, 0));
          await page.screenshot({ path: join(evidenceArg, "rf-access-" + width + "-" + colorScheme + ".png") });
        }
        assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 2));
      }
    }
  };
  await matrix("project-header", qualifyProjectContrast);
  await page.getByRole("group", { name: "tx-west" }).getByLabel("Transmit power (dBm)").fill("-1");
  await button(page, "Measure tick 7").press("Enter");
  await page.getByRole("alert").filter({ hasText: "Use an integer from 0 to 30 dBm." }).waitFor();
  await page.waitForFunction(() => document.activeElement?.getAttribute("aria-invalid") === "true");
  await matrix("invalid-rf", qualifyInvalidRFContrast);
  assert.deepEqual(failures, []);
  await qualifyPinAnnouncements(page, url.origin);
  await qualifyContextLoss(page, url.origin);
  await qualifyPlots(page);
  await qualifyAuthoredPair(page, url.origin);
  await qualifyDenseEdit(page);
  await qualifyWalkUnits(page);
  await qualifyWalkCsvText(page, url.origin);
  await qualifyCompactWallLab(page, url.origin);
  await qualifySeedMismatch(page, url.origin);
  await qualifyCompactReflow(page, url.origin);
  await qualifyLabWithoutWebGL(url, startStudio);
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
