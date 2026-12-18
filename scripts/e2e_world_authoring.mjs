// Run against an authorized desktop launcher with a new temporary project root.
// Usage: node scripts/e2e_world_authoring.mjs <captured-grant-file>
import assert from "node:assert/strict";
import { mkdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { launchChromium } from "./browser_playwright.mjs";

assert(process.argv[2], "Pass the desktop launcher's captured first-open URL file.");
const grant = new URL((await readFile(process.argv[2], "utf8")).trim());
assert.equal(grant.hostname, "127.0.0.1");
assert.equal(grant.pathname, "/desktop");
assert(grant.hash);
const evidence = process.argv[3];
if (evidence) await mkdir(evidence, { recursive: true });

const browser = await launchChromium();
const context = await browser.newContext({
  viewport: { width: 1600, height: 1000 }, reducedMotion: "reduce"
});
const page = await context.newPage();
page.setDefaultTimeout(8000);
const errors = [];
page.on("pageerror", (error) => errors.push(error.message));

const select = page.locator("#world-entity");
const stage = page.locator("#sim-3d");
const position = (id = "rx1") => page.evaluate((id) => window.lastFrame.nodes.find((node) => node.id === id).pos, id);
const waitPosition = (x, slack = 1e-8) => page.waitForFunction(([x, slack]) => {
  const rx = window.lastFrame?.nodes.find((node) => node.id === "rx1");
  return rx && Math.abs(rx.pos[0] - x) <= slack;
}, [x, slack]);
const camera = () => stage.evaluate((node) => {
  const view = {};
  node.dispatchEvent(new CustomEvent("chronos:bench-view-capture", { detail: view }));
  return view.three;
});
const mode = (name) => page.getByRole("button", { name, exact: true });
const worldButton = (id, name) => page.locator(id).getByRole("button", { name, exact: true });

async function point([x, y]) {
  return page.locator("#sim-canvas canvas").evaluate(async (canvas, target) => {
    const { SimCanvas } = await import("/assets/js/sim_canvas.js");
    const bounds = canvas.getBoundingClientRect();
    const view = SimCanvas.computeView.call({ isometric: false, benchMode: true }, window.lastFrame,
      bounds.width, bounds.height);
    const [x, y] = view.project(target);
    return { x: bounds.left + x, y: bounds.top + y, slack: 1.5 / view.scale };
  }, [x, y]);
}

try {
  await page.goto(grant.href);
  await page.waitForURL("**/studio");
  await page.getByRole("link", { name: "Open projects", exact: true }).click();
  await page.getByRole("link", { name: "New blank project", exact: true }).click();
  await page.waitForFunction(() => window.lastFrame?.tick === 0);
  assert.deepEqual(await page.evaluate(() => [window.lastFrame.nodes, window.lastFrame.walls]), [[], []]);
  assert.match(await page.locator(".footer").innerText(), /Authored project world/);
  assert.doesNotMatch(await page.locator(".footer").innerText(), /orbits/);
  await stage.locator("canvas[data-engine]").waitFor({ state: "visible" });
  const sceneTab = page.getByRole("tab", { name: "Scene & Walls" });
  if (!(await sceneTab.isVisible())) await page.locator("#bench-inspector-toggle").press("Enter");
  await sceneTab.press("Enter");
  await page.locator("#world-authoring > summary").press("Enter");
  await page.locator("#world-add-radio-details > summary").press("Enter");
  await worldButton("#world-add-radio", "Add radio").press("Enter");
  await page.waitForFunction(() => window.lastFrame.nodes.length === 1);
  await page.locator("#world-radio-type").selectOption("rx");
  await page.locator("#world-new-x").fill("2");
  await worldButton("#world-add-radio", "Add radio").press("Enter");
  await waitPosition(2);

  await page.locator("#world-add-wall-details > summary").press("Enter");
  await worldButton("#world-add-wall", "Add exact wall").press("Enter");
  await page.waitForFunction(() => window.lastFrame?.paths.some((path) => path.kind === "transmission"));
  assert.equal(await page.evaluate(() => window.lastFrame.tick), 0);
  const before = await page.evaluate(() => window.lastFrame.walls);
  await page.locator("#world-add-by").fill("-0.5");
  await worldButton("#world-add-wall", "Add exact wall").press("Enter");
  await page.locator("#world-edit-error").filter({ hasText: "0.25 m" }).waitFor();
  assert.deepEqual(await page.evaluate(() => window.lastFrame.walls), before);

  await stage.press("3");
  for (let attempt = 0; attempt < 3 && (await camera()).selectedNode !== "rx1"; attempt += 1) {
    await stage.press("]");
  }
  assert.equal((await camera()).selectedNode, "rx1");
  const view = await camera();

  await stage.press("ArrowRight");
  await waitPosition(2.25);
  const keyed = await position();
  await stage.press("Control+z");
  await waitPosition(2);
  await stage.press("Control+Shift+z");
  await waitPosition(2.25);
  assert.deepEqual(await position(), keyed);
  await stage.press("Control+z");
  await waitPosition(2);

  await select.selectOption("radio:rx1");
  await page.locator("#world-node-x").fill("2.25");
  await worldButton("#world-edit-node", "Set radio position").press("Enter");
  await waitPosition(2.25);
  assert.deepEqual(await position(), keyed);
  await worldButton("#world-authoring", "Undo").press("Enter");
  await waitPosition(2);
  if (await page.locator("#bench-inspector-close").isVisible()) await page.locator("#bench-inspector-close").press("Enter");

  await mode("Top-down").press("Enter");
  await page.locator("#sim-canvas canvas").waitFor({ state: "visible" });
  const from = await point([2, 0]);
  const to = await point([2.25, 0]);
  await page.mouse.move(from.x, from.y);
  await page.mouse.down();
  await page.mouse.move(to.x, to.y, { steps: 5 });
  await page.mouse.up();
  await page.waitForFunction(() => window.lastFrame?.nodes.find((node) => node.id === "rx1")?.pos[0] > 2.15);
  await waitPosition(2.25, to.slack);
  assert(Math.abs((await position())[1]) <= to.slack);
  await mode("3D").press("Enter");
  await stage.locator("canvas[data-engine]").waitFor({ state: "visible" });
  const returned = await camera();
  for (const key of ["position", "target"]) {
    assert(view[key].every((value, i) => Math.abs(value - returned[key][i]) < 1e-6), key);
  }
  assert.equal(view.selectedNode, returned.selectedNode);
  assert.equal(view.zoom, returned.zoom);

  if (!(await sceneTab.isVisible())) await page.locator("#bench-inspector-toggle").press("Enter");
  await sceneTab.click();
  const floor = page.locator("#world-floor-reference");
  if (!(await floor.evaluate((details) => details.open))) await floor.locator("summary").click();
  const image = await page.evaluate(() => {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 16;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#ff0000";
    ctx.fillRect(0, 0, 16, 16);
    return canvas.toDataURL("image/png").split(",")[1];
  });
  await page.locator("#world-floor-file").setInputFiles({ name: "floor-reference.png", mimeType: "image/png", buffer: Buffer.from(image, "base64") });
  await page.locator("#world-floor-preview").waitFor({ state: "visible" }).catch(async (error) => {
    const diagnostic = await page.locator("#world-floor-preview").evaluate((img) => ({
      parentOpen: img.closest("details").open,
      panelHidden: img.closest("[data-rail-page]").hidden,
      width: img.naturalWidth,
      height: img.clientHeight,
      reason: img.nextElementSibling.textContent
    }));
    throw new Error("Floor preview: " + JSON.stringify(diagnostic), { cause: error });
  });
  for (const [id, value] of Object.entries({ ax: 0, ay: 0, bx: 8, by: 0, length: 1, x: -1, y: 1 })) {
    await page.locator("#world-floor-" + id).fill(String(value));
  }
  await worldButton("#world-floor-calibration", "Apply scale and image").press("Enter");
  await page.locator("#world-floor-active").waitFor();
  const file = page.locator("#world-floor-file");
  await file.setInputFiles({ name: "not-a-floor.svg", mimeType: "image/svg+xml", buffer: Buffer.from("<svg/>") });
  await page.locator("#world-floor-note").filter({ hasText: "valid PNG or JPEG" }).waitFor();
  assert(await page.locator("#world-floor-active").isVisible());
  const jpeg = await page.evaluate(() => {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 16;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#008800";
    ctx.fillRect(0, 0, 16, 16);
    return canvas.toDataURL("image/jpeg").split(",")[1];
  });
  await file.setInputFiles({ name: "floor-reference.jpg", mimeType: "image/jpeg", buffer: Buffer.from(jpeg, "base64") });
  await page.locator("#world-floor-preview").waitFor({ state: "visible" });
  const calibration = page.locator("#world-floor-calibration");
  assert(await calibration.evaluate((form) => form.checkValidity()), "first calibration must survive a later upload");
  await worldButton("#world-floor-calibration", "Apply scale and image").click();
  assert(await page.locator("#world-floor-active").isVisible());
  if (evidence) await page.screenshot({ path: join(evidence, "calibration.png") });
  if (await page.locator("#bench-inspector-close").isVisible()) await page.locator("#bench-inspector-close").press("Enter");
  await mode("Top-down").press("Enter");
  const sample = await point([-0.75, 0.75]);
  await page.waitForFunction(({ x, y }) => {
    const canvas = document.querySelector("#sim-canvas canvas");
    const box = canvas.getBoundingClientRect();
    const rgba = canvas.getContext("2d").getImageData(
      (x - box.left) * canvas.width / box.width, (y - box.top) * canvas.height / box.height, 1, 1
    ).data;
    return rgba[1] - rgba[0] > 25;
  }, sample);

  if (evidence) await page.screenshot({ path: join(evidence, "floor-paint.png") });
  assert.deepEqual(errors, []);
  console.log("PASS: blank world, exact wall, rejected geometry, numeric + real pointer/keyboard, undo/redo, camera retention, PNG/JPEG paint and SVG rejection");
} finally {
  await browser.close();
}
