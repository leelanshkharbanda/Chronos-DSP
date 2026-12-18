// Two isolated native launches on one host. This is not a participant trial.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { launchChromium } from "./browser_playwright.mjs";

const [first, second, runner, directory] = process.argv.slice(2);
assert(first && second && runner && directory, "Pass two captured grant files, packaged runner, and an output directory.");
const grants = await Promise.all([first, second].map((path) => readFile(path, "utf8").then((bytes) => new URL(bytes.trim()))));
assert.notEqual(grants[0].origin, grants[1].origin);
for (const grant of grants) assert(grant.hostname === "127.0.0.1" && grant.pathname === "/desktop" && grant.hash);
const browser = await launchChromium();
const context = await browser.newContext({ viewport: { width: 1365, height: 900 } });
const a = await context.newPage();
const b = await context.newPage();
const errors = [];
for (const page of [a, b]) page.on("pageerror", () => errors.push("pageerror"));
const button = (page, name) => page.getByRole("button", { name, exact: true });
const link = (page, name) => page.getByRole("link", { name, exact: true });
const tab = (page, name) => page.getByRole("tab", { name, exact: true });
const tools = (page) => page.locator("#local-project-tools > summary");
const fixture = join(directory, "participant-authored.chronos.json");
const imported = join(directory, "second-installation.chronos.json");

async function projects(page, grant) {
  try {
    await page.goto(grant.href);
    await page.waitForURL("**/studio");
    await link(page, "Open projects").click();
  } catch (err) {
    throw new Error("Private project start failed", { cause: err.name });
  }
}

async function seeTick(page, tick) {
  await page.waitForFunction((expected) => window.lastFrame?.tick === expected, tick);
}

async function stepTo(page, target) {
  for (let tick = await page.evaluate(() => window.lastFrame.tick); tick < target; tick++) {
    await button(page, "Step").first().click();
    await seeTick(page, tick + 1);
  }
}

async function inspect(page, name) {
  if (!(await tab(page, name).isVisible())) await button(page, "Properties").click();
  await tab(page, name).click();
}

async function exportSaved(page, destination) {
  const download = page.waitForEvent("download");
  await link(page, "Export saved JSON").click();
  await (await download).saveAs(destination);
}

try {
  await projects(a, grants[0]);
  await link(a, "New project").click();
  await a.locator(".engine-badge.is-native").waitFor();
  await inspect(a, "Controls");
  await button(a, "Open field").click();
  await a.locator('button[phx-value-id="open_field"][aria-pressed="true"]').waitFor();
  await seeTick(a, 0);
  assert.match((await button(a, "Play").first().textContent()).trim(), /^Play$/);
  await stepTo(a, 7);
  await a.getByRole("textbox", { name: "Project name", exact: true }).fill("Synthetic one-wall trial");
  await tools(a).click();
  await button(a, "Capture frame as new case").click();
  await button(a, "variant-1 · tick 7").waitFor();
  await button(a, "Capture frame as new case").click();
  await button(a, "variant-2 · tick 7").waitFor();
  await inspect(a, "Scene & Walls");
  await button(a, "Add wall").click();
  await a.waitForFunction(() => window.lastFrame?.walls.length === 1);
  await seeTick(a, 7);
  await button(a, "Save").click();
  await a.waitForURL(/\/studio\/projects\/[0-9a-f]+\/bench$/);
  if (!(await link(a, "Saved versions and export").isVisible())) await tools(a).click();
  await link(a, "Saved versions and export").click();
  await exportSaved(a, fixture);

  const original = JSON.parse(await readFile(fixture, "utf8"));
  const base = original.variants.find((row) => row.id === "variant-1");
  const wall = original.variants.find((row) => row.id === "variant-2");
  assert.deepEqual(base.settings, wall.settings);
  assert.deepEqual(base.checkpoint.world.nodes, wall.checkpoint.world.nodes);
  assert.equal(base.checkpoint.world.walls.length, 0);
  assert.equal(wall.checkpoint.world.walls.length, 1);
  assert.equal(wall.checkpoint.world.walls[0].material, "concrete");

  await projects(b, grants[1]);
  await b.getByRole("textbox", { name: "Project name", exact: true }).fill("Imported synthetic wall trial");
  await b.locator('input[type="file"]').setInputFiles(fixture);
  await button(b, "Import copy").click();
  await exportSaved(b, imported);
  await link(b, "Open saved project").click();
  await b.locator(".engine-badge.is-native").waitFor();
  await seeTick(b, 7);

  const replay = (file, id) => JSON.parse(execFileSync(resolve(runner),
    [file, "--variant", id, "--receiver", "rx1", "--range", "7:17"],
    { encoding: "utf8", env: { PATH: "/usr/bin:/bin", ERL_FLAGS: "+S 2:2" }, timeout: 10_000 }));
  for (const id of ["variant-1", "variant-2"]) {
    if (!(await button(b, id + " · tick 7").isVisible())) await tools(b).click();
    await button(b, id + " · tick 7").click();
    await seeTick(b, 7);
    await stepTo(b, 17);

    const authored = replay(fixture, id).observations;
    const reopened = replay(imported, id).observations;
    assert.equal(authored.length, 11);
    assert.deepEqual(authored, reopened);
    assert(authored.every((row, index) => row.tick === index + 7 &&
      row.engine.engine === "native" && row.samples.length === 128));
    const render = await b.evaluate(() => ({ tick: window.lastFrame.tick, time: window.lastFrame.time_s,
      dsp: window.lastFrame.dsp }));
    assert.equal(render.tick, 17);
    assert(Math.abs(render.time - 1.7) < 1e-9);
    assert.deepEqual(render.dsp, authored.at(-1).frame.dsp);
  }
  assert.deepEqual(errors, []);
  console.log("Authored two cases, saved, imported independently, and matched 22 native frames (2,816 raw I/Q pairs).");
} finally {
  await browser.close();
}
