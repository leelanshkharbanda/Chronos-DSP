import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { launchChromium } from "../../scripts/browser_playwright.mjs";

const browser = await launchChromium();
const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, acceptDownloads: true });
const errors = [];
const out = process.argv[2] ?? "http://127.0.0.1:14408/";
page.setDefaultTimeout(12000);
page.on("pageerror", (error) => errors.push(error.message));
page.on("console", (m) => { if (m.type() === "error") errors.push(m.text()); });
const click = (selector) => page.locator(selector).first().click();
const settle = () => page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
const frame = () => page.evaluate(() => window.lastFrame);
const waitFrame = (key, value) => page.waitForFunction(([key, value]) => window.lastFrame?.[key] === value, [key, value]);
const openScene = () => click('[data-rail-tab="scene"]');
const openControl = () => click('[data-rail-tab="controls"]');
const stage = async (name, metric = "rssi") => {
  const grid = await page.waitForFunction(([name, metric]) => {
    const record = window.__chronosCoverageGrid;
    if (record?.stage !== name || record.frameRevision !== window.lastFrame?.frame_revision) return null;
    const g = record.grid;
    if (g.metric !== metric) return null;
    return { values: Array.from(g.values, (v) => Number.isFinite(v) ? v : null),
      handoff: Array.from(g.handoff), strongest: Array.from(g.strongest), contour: Array.from(g.contour),
      stage: name, bounds: g.bounds, metric: g.metric, coverage: g.coverage, revision: record.frameRevision, unit: g.unit };
  }, [name, metric]);
  return grid.jsonValue();
};
try {
  await page.goto(out);
  await page.waitForFunction(() => window.lastFrame?.frame_revision != null);
  const toggle = page.locator('button[phx-click="toggle"]').first();
  if ((await toggle.innerText()).includes("Pause")) await toggle.click();
  await page.getByText("Paused", { exact: true }).first().waitFor();
  await click('button[phx-click="scenario"][phx-value-id="open_field"]');
  await waitFrame("spatial_scenario", "open_field");
  const three = await stage("three");
  await click('button[phx-click="view_mode"][phx-value-mode="top_down"]');
  const canvas = await stage("canvas");
  const stripStage = ({ stage, revision, ...rest }) => rest;
  assert.deepEqual(stripStage(three), stripStage(canvas));
  assert.equal(canvas.values.length, 4096);
  assert.ok(canvas.values.every(Number.isFinite));
  assert.notEqual(canvas.values[0], canvas.values[2048]);
  console.log("PASS 4096 values, handoff/contour masks and shared world bounds equal on active Three and Canvas");

  await openScene();
  const rev = (await frame()).frame_revision;
  await click('button[phx-click="add_wall"]');
  await page.waitForFunction((rev) => window.lastFrame?.frame_revision > rev && window.lastFrame.walls.length === 1, rev);
  const afterWall = await stage("canvas");
  assert.notDeepEqual(afterWall.values, canvas.values);
  const wallId = (await frame()).walls[0].id;
  await page.locator("#wall-material-" + wallId).selectOption("metal");
  await page.waitForFunction(() => window.lastFrame?.walls?.[0]?.material === "metal");
  const changedMaterial = await stage("canvas");
  assert.notDeepEqual(changedMaterial.values, afterWall.values);
  const z = page.locator("#wall-z-" + wallId);
  await z.fill("2");
  await z.blur();
  await page.waitForFunction(() => window.lastFrame?.walls?.[0]?.vertices?.every((v) => v[2] > 0));
  const elevated = await stage("canvas");
  const open = await frame();
  const tx = open.nodes.find((node) => node.type === "tx");
  const radio = open.metrics;
  elevated.values.forEach((value, i) => {
    const x = elevated.bounds.minX + (elevated.bounds.maxX - elevated.bounds.minX) * (i % 64) / 63;
    const y = elevated.bounds.minY + (elevated.bounds.maxY - elevated.bounds.minY) * Math.floor(i / 64) / 63;
    const distance = Math.max(0.05, Math.hypot(x - tx.pos[0], y - tx.pos[1], tx.pos[2]));
    const expected = radio.tx_power_dbm + radio.tx_gain_dbi + radio.rx_gain_dbi - radio.cable_loss_db -
      20 * Math.log10(4 * Math.PI * distance * radio.carrier_freq_hz / 299792458);
    assert.ok(Math.abs(value - expected) < 1e-10, "elevated wall blocked floor cell " + i);
  });
  await click('button[phx-click="view_mode"][phx-value-mode="three_d"]');
  const third = await stage("three");
  assert.deepEqual(stripStage(third), stripStage(elevated));
  assert.equal(third.revision, (await frame()).frame_revision);
  await click("#sim-3d .heat-btn");
  await page.waitForFunction(() => window.__chronosCoverageState === null && window.__chronosCoverageGrid === null);
  await click('button[phx-click="view_mode"][phx-value-mode="top_down"]');
  await stage("canvas");
  await page.evaluate(() => {
    const hidden = document.getElementById("sim-3d");
    if (hidden && hidden.offsetParent !== null) throw Error("Three stage not hidden");
  });
  console.log("PASS material-only and real elevation edits invalidate each stage; hidden/off stages cannot republish");

  await openScene();
  await click("#spatial-controls > summary");
  await click('button[phx-click="add_tx"]');
  await page.waitForFunction(() => window.lastFrame?.nodes?.filter((n) => n.type === "tx").length === 2);
  await page.locator("#spatial-source-mode").selectOption("independent");
  await page.locator("#spatial-serving").selectOption("tx2");
  await click('#spatial-source-form button[type="submit"]');
  await page.waitForFunction(() => window.lastFrame?.spatial_source_policy?.mode === "independent");
  await page.locator("#spatial-x").fill("1.5");
  await page.locator("#spatial-y").fill("0.25");
  const beforeProbe = await frame();
  await click('#spatial-probe-form button[type="submit"]');
  await page.waitForFunction(() => document.querySelector("#spatial-probe-result")?.textContent.includes("measured noisy block"));
  const probe = await page.locator("#spatial-probe-result").innerText();
  assert.match(probe, /serving tx2/);
  assert.match(probe, /SNR \/ SINR/);
  assert.match(probe, /Residual: full expected minus direct/);
  assert.match(probe, /32 DSP.*separate display cap 64/);
  assert.equal((await frame()).frame_revision, beforeProbe.frame_revision);
  assert.deepEqual((await frame()).nodes, beforeProbe.nodes);
  console.log("PASS actual isolated native receiver probe with explicit serving, two ratios, separate caps and nonmutating selected tick");

  await page.locator("#sim-canvas .heat-metric-select").selectOption("sinr");
  const sinrCanvas = await stage("canvas", "sinr");
  assert.ok(sinrCanvas.values.every(Number.isFinite));
  await click('button[phx-click="view_mode"][phx-value-mode="three_d"]');
  const heatButton = page.locator("#sim-3d .heat-btn");
  if (await heatButton.getAttribute("aria-pressed") === "false") await heatButton.click();
  const sinrThree = await stage("three", "sinr");
  assert.deepEqual(stripStage(sinrCanvas), stripStage(sinrThree));
  await page.locator("#spatial-serving").selectOption("tx1");
  await click('#spatial-source-form button[type="submit"]');
  await page.waitForFunction(() => {
    const policy = window.lastFrame?.spatial_source_policy;
    return policy?.sources?.find((source) => source.key === policy.serving_source_key)?.node_id === "tx1";
  });
  const changedServing = await stage("three", "sinr");
  assert.notDeepEqual(changedServing.values, sinrThree.values);
  assert.deepEqual(changedServing.strongest, sinrThree.strongest);
  assert.deepEqual(changedServing.handoff, sinrThree.handoff);
  console.log("PASS all 4096 independent SINR cells agree; changing serving changes SINR but never the strongest-source map");


  await openControl();
  await click('[data-walk-action="toggle"]');
  await click('button[phx-click="step"]');
  await page.waitForFunction(() => window.__chronosWalkState?.samples?.length === 1);
  const first = await page.evaluate(() => window.__chronosWalkState.samples[0]);
  assert.equal(first.source_mode, "independent");
  assert.equal(first.rssi_unit, "dBm");
  assert.equal(first.engine, "native");

  // Use the real link-budget Studio widget, not a synthetic frame.
  const linkBudget = page.locator("#link-budget");
  if (!await linkBudget.isVisible()) await click('details.rf-disclosure > summary');
  await linkBudget.selectOption("normalized");
  await page.waitForFunction(() => window.lastFrame?.metrics?.link_budget_mode === "normalized");
  await settle();
  assert.equal(await page.evaluate(() => window.__chronosWalkState.samples.length), 1);
  await click('button[phx-click="step"]');
  await page.waitForFunction(() => window.__chronosWalkState?.samples?.length === 2);
  const rows = await page.evaluate(() => window.__chronosWalkState.samples);
  assert.equal(rows[1].rssi_unit, "relative_linear");
  assert.notEqual(rows[0].segment_id, rows[1].segment_id);
  assert.equal(rows[1].carrier_freq_hz, rows[0].carrier_freq_hz);
  assert.match(rows[1].noise_model, /configured_awgn/);
  const [csv] = await Promise.all([page.waitForEvent("download"), click('[data-walk-action="export"]')]);
  const csvText = await readFile(await csv.path(), "utf8");
  const [json] = await Promise.all([page.waitForEvent("download"), click('[data-walk-action="export-json"]')]);
  const exported = JSON.parse(await readFile(await json.path(), "utf8"));
  assert.equal(exported.schema_version, 2);
  assert.deepEqual(exported.segments.map((s) => s.power_unit), ["dBm", "relative_linear"]);
  assert.match(csvText, /segment_id,tick,t_s.*rssi_unit.*source_policy.*noise_seed,engine,estimator/);
  assert.equal(errors.length, 0, errors.join("\n"));
  console.log("PASS real Walk-Test capture: two actual steps, same-tick mode edit rejected, two labelled segments and verified CSV/JSON");
} catch (error) {
  console.error("BROWSER PAGE ERRORS", errors);
  throw error;
} finally {
  await browser.close();
}
