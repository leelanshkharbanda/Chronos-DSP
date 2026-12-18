import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { launchChromium } from "./browser_playwright.mjs";

const grant = process.argv[2] === "--desktop-grant-file"
  ? new URL((await readFile(process.argv[3], "utf8")).trim())
  : null;
if (grant) {
  assert.equal(grant.hostname, "127.0.0.1");
  assert.equal(grant.pathname, "/desktop");
  assert(grant.hash, "Expected a private launcher grant");
}
const base = grant ?? new URL(process.argv[2] ?? "http://127.0.0.1:14411");
const browser = await launchChromium();
const page = await browser.newPage({ viewport: { width: 1152, height: 760 }, acceptDownloads: true });
const errors = [];
const outside = [];
page.setDefaultTimeout(12000);
page.on("pageerror", (error) => errors.push(error.message));
await page.route("**/*", (route) => {
  if (new URL(route.request().url()).origin === base.origin) return route.continue();
  outside.push(route.request().url());
  return route.abort();
});

const go = (path) => page.goto(new URL(path, base).href);
const selector = (s) => page.locator(s).first();
const click = (s) => selector(s).click();
const download = async (s) => {
  const [file] = await Promise.all([page.waitForEvent("download"), click(s)]);
  return readFile(await file.path());
};
const ready = () => page.waitForFunction(() => window.lastFrame?.frame_revision != null);
const compare = (a, b, allowed) => assert.ok(Math.abs(a - b) <= allowed, `${a} vs ${b}`);
const savedFloor = () => page.evaluate(async () => {
  const { coverageModel, floorPoint } = await import("/assets/js/spatial_coverage.js");
  const point = floorPoint(coverageModel(window.lastFrame), [2, 0, 0]);
  return { rssi: point.rssi, walls: point.reference.wallCount };
});
const fullPoint = async (z) => {
  // The stage still shows the actual checkpoint when the guide is collapsed.
  await click("#teaching-guide-toggle");
  await selector("#teaching-lab-guide").waitFor({ state: "hidden" });
  const properties = selector("#bench-inspector-toggle");
  if (await properties.getAttribute("aria-expanded") === "false") await properties.click();
  const scene = selector('#rail-tab-scene');
  await scene.waitFor({ state: "visible" });
  if (await scene.getAttribute("aria-selected") !== "true") await scene.click();
  await selector("#spatial-controls > summary").waitFor({ state: "visible" });
  if (await selector("#spatial-controls").getAttribute("open") === null) await click("#spatial-controls > summary");
  await selector("#spatial-x").fill("2");
  await selector("#spatial-y").fill("0");
  await selector("#spatial-z").fill(String(z));
  await click('#spatial-probe-form button[type="submit"]');
  await page.waitForFunction(() => document.querySelector("#spatial-probe-result")?.textContent.includes("Residual: full expected minus direct"));
  return selector("#spatial-probe-result").innerText();
};

try {
  if (grant) {
    await page.goto(grant.href);
    await page.waitForURL(new URL("/studio", base).href);
  } else {
    await go("/studio");
  }
  await click("#open-saved-labs");
  await selector("#lab-shelf").waitFor();
  assert.equal(await page.locator("#lab-shelf section").count(), 9);
  await page.getByRole("link", { name: "Open lab: One carrier, two transmitters" }).click();
  await ready();
  assert.match(await selector("#teaching-lab-selection").innerText(), /tick 7 · receiver center · native/);
  assert.match(await selector("#teaching-lab-policy").innerText(), /independent.*raw geometry preview/s);
  await click("#teaching-lab-readings > summary");
  assert.match(await selector("#teaching-lab-readings").innerText(), /SINR\s+0 dB/);
  await page.getByRole("link", { name: "Independent · desk" }).click();
  await ready();
  assert.match(await selector("#teaching-lab-selection").innerText(), /receiver desk · native/);
  await click("#teaching-lab-offline > summary");
  const evidence = JSON.parse(await download("#teaching-lab-offline a[href$='/json']"));
  const project = await download("#teaching-lab-offline a[href$='/files/cochannel']");
  const policy = await download("#teaching-lab-offline a[href$='/files/independent']");
  assert.equal(createHash("sha256").update(project).digest("hex"), evidence.project.sha256);
  assert.equal(createHash("sha256").update(policy).digest("hex"), evidence.experiment.sha256);
  compare(evidence.observations[0].metrics.sinr_db, 13.97951598, 3e-7);

  await go("/studio/labs/timing?view=late");
  await ready();
  await click("#teaching-lab-readings > summary");
  assert.match(await selector("#teaching-lab-receiver-status").innerText(), /No BER: no training energy/);
  assert.match(await selector("#teaching-lab-readings").innerText(), /336/);
  await click("#teaching-lab-offline > summary");
  const samples = await download("#teaching-lab-offline a[href$='/samples-csv']");
  assert.equal(samples.toString().trim().split(/\r?\n/).length, 337);

  await go("/studio/labs/coverage");
  await ready();
  const lowFloor = await savedFloor();
  assert.equal(lowFloor.walls, 1);
  compare(lowFloor.rssi, 10 ** (-18 / 10) / 16, 1e-12);
  const low = await fullPoint(0);
  assert.match(low, /Floor estimate/);
  assert.match(low, /used 2 \/ 32 DSP/);

  await go("/studio/labs/coverage?view=high");
  await ready();
  assert.deepEqual(await savedFloor(), lowFloor);
  const high = await fullPoint(1.5);
  assert.match(high, /Direct estimate at selected Z \(the floor map stays at Z = 0\)/);
  assert.match(high, /used 1 \/ 32 DSP/);
  assert.equal(await page.evaluate(() => window.lastFrame.tick), 7);

  await page.setViewportSize({ width: 960, height: 650 });
  await go("/studio/labs/motion?view=toward");
  await ready();
  await click("#teaching-lab-readings > summary");
  assert.match(await selector("#teaching-lab-readings").innerText(), /Doppler 8\.005538 Hz/);
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true);
  assert.deepEqual(errors, []);
  assert.deepEqual(outside, []);
  console.log("PASS: nine local lab choices; native receiver and policy switching; immutable input downloads; raw failure CSV; same-floor two-height probes; laptop layout and no network requests off-origin");
} finally {
  await browser.close();
}
