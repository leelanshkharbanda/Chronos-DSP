import {strict as assert} from "node:assert";
import {mkdir} from "node:fs/promises";
import {join} from "node:path";
import {launchChromium} from "./browser_playwright.mjs";

const base = process.argv[2] || "http://localhost:14406";
const shots = process.argv[3];
if (shots) await mkdir(shots, {recursive: true});
const browser = await launchChromium();
const errors = [];
const frame = (page) => page.evaluate(() => window.lastFrame);
const captureCamera = (page) => page.locator("#sim-3d").evaluate((stage) => {
  const view = {};
  stage.dispatchEvent(new CustomEvent("chronos:bench-view-capture", {detail: view}));
  return view.three;
});
const active = (page) => page.evaluate(() => document.activeElement?.id);
const shoot = (page, name) => shots && page.screenshot({path: join(shots, name + ".png")});
const nav = async (page) => {
  page.on("pageerror", (err) => errors.push(err.message));
  await page.goto(base + "/studio");
  assert.equal(await page.locator("#sim-canvas").count(), 0, "landing must not contain a stage");
  await page.keyboard.press("Tab");
  await page.keyboard.press("Tab");
  assert.equal(await active(page), "start-wall-lab");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.lastFrame?.tick === 7);
  assert.equal((await frame(page)).metrics.radio.engine, "native");
};
const close = (p, q) => p.every((n, i) => Math.abs(n - q[i]) < 1e-6);
try {
  const context = await browser.newContext({viewport: {width: 1600, height: 1000}, reducedMotion: "reduce"});
  const page = await context.newPage();
  page.setDefaultTimeout(8000);
  await nav(page);
  await page.locator("#sim-3d canvas[data-engine]").waitFor({state: "visible"});
  await shoot(page, "live-bench-1600");

  const revision = (await frame(page)).frame_revision;
  await page.locator("#bench-transport [phx-click=step]").click();
  await page.waitForFunction(() => window.lastFrame?.tick === 8);
  await page.locator("#wall-lab-pin").evaluate((button, stale) => button.setAttribute("phx-value-frame_revision", stale), String(revision));
  await page.locator("#wall-lab-pin").press("Enter");
  await page.waitForFunction(() => document.querySelector("#toast")?.textContent.includes("frame changed"));
  assert.equal(await page.locator("#wall-lab-add").count(), 0);
  assert.equal(await page.evaluate(() => window.__chronosBaselineCov ?? null), null);

  await page.reload();
  await page.waitForFunction(() => window.lastFrame?.tick === 7);
  await page.locator("#sim-3d canvas[data-engine]").waitFor({state: "visible"});
  await page.locator("#sim-3d").press("3");
  await page.locator("#sim-3d").press("]");
  const pinned = await captureCamera(page);
  assert(pinned?.position.length === 3 && pinned.selectedNode, "pin must capture the actual camera and chosen node");
  await page.locator("#wall-lab-pin").press("Enter");
  await page.locator("#wall-lab-add").waitFor({state: "visible"});
  await page.waitForFunction(() => document.activeElement?.id === "wall-lab-add");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.lastFrame?.walls.length === 1);
  await page.waitForFunction(() => document.activeElement?.id === "wall-lab-compare");
  await page.locator("#sim-3d").press("1");
  await page.locator("#sim-3d").press("]");
  const variant = await captureCamera(page);
  assert(!close(variant.position, pinned.position), "the variant must use a different camera");
  assert.notEqual(variant.selectedNode, pinned.selectedNode);
  await shoot(page, "live-wall-1600");

  await page.locator("#wall-lab-compare").press("Enter");
  await page.waitForFunction(() => document.activeElement?.id === "bench-comparison-title");
  assert.match(await page.locator("#bench-power-comparison").innerText(), /-13\.29 dB/);
  assert.match(await page.locator("#bench-power-comparison").innerText(), /-10\.04 dB/);
  await shoot(page, "live-comparison-1600");
  await page.getByRole("button", {name: "Open pinned frame"}).press("Enter");
  await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame?.walls.length === 0);
  await page.waitForFunction(() => document.activeElement?.id === "bench-open-compare");
  const returnedPin = await captureCamera(page);
  assert(close(returnedPin.position, pinned.position));
  assert(close(returnedPin.target, pinned.target));
  assert.equal(returnedPin.selectedNode, pinned.selectedNode);
  await page.locator("#bench-open-compare").press("Enter");
  await page.getByRole("button", {name: "Open active frame"}).press("Enter");
  await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame?.walls.length === 1);
  await page.waitForFunction(() => document.activeElement?.id === "wall-lab-compare");
  const returnedVariant = await captureCamera(page);
  assert(close(returnedVariant.position, variant.position));
  assert(close(returnedVariant.target, variant.target));
  assert.equal(returnedVariant.selectedNode, variant.selectedNode);
  await context.close();

  const fallback = await browser.newContext({viewport: {width: 1280, height: 800}, reducedMotion: "reduce"});
  await fallback.addInitScript(() => {
    const getContext = HTMLCanvasElement.prototype.getContext;
    HTMLCanvasElement.prototype.getContext = function (name, ...args) {
      if (/webgl/i.test(name)) return null;
      return getContext.call(this, name, ...args);
    };
  });
  const plan = await fallback.newPage();
  await nav(plan);
  await plan.locator("#sim-canvas").waitFor({state: "visible"});
  await plan.getByRole("button", {name: "Top-down", exact: true}).click();
  await plan.locator("#wall-lab-pin").press("Enter");
  await plan.locator("#wall-lab-add").press("Enter");
  await plan.waitForFunction(() => window.lastFrame?.walls.length === 1);
  assert(!await plan.locator("#inspector-rail").isVisible());
  await shoot(plan, "live-wall-compact-1280");
  await plan.locator("#bench-inspector-toggle").press("Enter");
  await plan.waitForFunction(() => document.activeElement?.id === "bench-inspector-close");
  await plan.keyboard.press("Escape");
  await plan.waitForFunction(() => document.activeElement?.id === "bench-inspector-toggle");
  assert(!await plan.locator("#inspector-rail").isVisible());
  await plan.locator("#bench-inspector-toggle").press("Enter");
  await plan.waitForFunction(() => document.activeElement?.id === "bench-inspector-close");
  const controls = plan.getByRole("tab", {name: "Controls"});
  await controls.press("Home");
  await controls.press("ArrowRight");
  await plan.waitForFunction(() => document.activeElement?.id === "rail-tab-scene");
  assert.equal(await plan.getByRole("tab", {name: "Scene & Walls"}).getAttribute("aria-selected"), "true");
  await plan.locator('[data-select-wall="wall_1"]').click();
  await plan.waitForFunction(() => document.documentElement.dataset.chronos2dSelectedWall === "wall_1");
  await shoot(plan, "live-wall-fallback-1280");

  await plan.locator("#wall-lab-compare").press("Enter");
  await plan.getByRole("button", {name: "Open pinned frame"}).click();
  await plan.waitForFunction(() => window.lastFrame?.walls.length === 0 && !document.documentElement.dataset.chronos2dSelectedWall);
  await plan.locator("#bench-open-compare").press("Enter");
  await plan.getByRole("button", {name: "Open active frame"}).click();
  await plan.waitForFunction(() => window.lastFrame?.tick === 7 && document.documentElement.dataset.chronos2dSelectedWall === "wall_1");
  assert(await plan.locator("#sim-canvas").isVisible());
  await plan.locator("#wall-lab-undo").press("Enter");
  await plan.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame?.walls.length === 0);
  await fallback.close();
  assert.deepEqual(errors, []);
  console.log("PASS: pinned Chromium, actual native 3D and forced renderer fallback, stale Pin, case values, camera/selection and keyboard focus, Undo at tick 7");
} finally {
  await browser.close();
}
