// Qualifies editable RF evidence in a real, authenticated native release.
// Uses only disposable data and never prints a desktop grant.
import assert from "node:assert/strict";
import { execFile, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { once } from "node:events";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { promisify } from "node:util";
import { launchChromium } from "./browser_playwright.mjs";

const [, , releaseArg, evidenceArg] = process.argv;
assert(releaseArg, "Usage: node scripts/e2e_rf_experiment.mjs <release> [evidence-folder]");
const release = resolve(releaseArg);
const scratch = await mkdtemp(join(tmpdir(), "chronos-rf-bench-"));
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
const hash = (input) => createHash("sha256").update(input).digest("hex");
const exec = promisify(execFile);
const button = (page, name) => page.getByRole("button", { name, exact: true });
const link = (page, name) => page.getByRole("link", { name, exact: true });
const status = (page) => page.locator("#local-project .project-save-status");
const measurement = (page, receiver) => page.locator("#rf-reading-id").filter({ hasText: "receiver " + receiver });
const waitFrame = (page, tick) => page.waitForFunction((n) => window.lastFrame?.tick === n, tick);

async function openRF(page) {
  const tab = page.getByRole("tab", { name: "RF Experiment", exact: true });
  if (!(await tab.isVisible())) {
    await button(page, "Properties").click();
  }
  await tab.click();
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
  const native = await launchChromium();
  browser = native;
  const context = await native.newContext({ viewport: { width: 1365, height: 880 }, colorScheme: "dark" });
  const page = await context.newPage();
  page.on("pageerror", (error) => problems.push(error.message));
  page.on("console", (message) => {
    if (message.type() === "error") problems.push(message.text());
  });
  await page.goto(url.href);
  await page.waitForURL("**/studio");
  await link(page, "Open projects").click();
  await page.getByRole("textbox", { name: "Project name", exact: true }).fill("Cochannel control");
  await page.locator('input[type="file"]').setInputFiles(control);
  await button(page, "Import copy").click();
  await page.getByRole("heading", { name: "Cochannel control", exact: true }).waitFor();
  const originalDetail = page.url();
  const original = await context.request.get(originalDetail + "/export?revision=1");
  assert.equal(original.status(), 200);
  const originalBytes = await original.body();
  assert.equal(JSON.parse(originalBytes).version, 1);
  await link(page, "Open saved project").click();
  await status(page).filter({ hasText: "Saved · revision 1" }).waitFor();
  await waitFrame(page, 7);
  await openRF(page);
  await button(page, "Set up RF experiment").click();
  const receiver = page.getByLabel("Physical receiver", { exact: true });
  const serving = page.getByLabel("Serving transmitter", { exact: true });
  const waveform = page.getByLabel("Waveform policy");
  const processing = page.getByLabel("Receiver processing");
  const transmitter = (name) => page.getByRole("group", { name, exact: true });
  const west = transmitter("tx-west");
  const east = transmitter("tx-east");
  await receiver.selectOption("desk");
  await serving.selectOption({ label: "tx-west" });
  await west.getByLabel("Modulation").selectOption("bpsk");
  await east.getByLabel("Modulation").selectOption("bpsk");
  await west.getByLabel("Waveform seed").fill("11");
  await east.getByLabel("Waveform seed").fill("11");
  await west.getByLabel("Transmit power (dBm)").fill("-1");
  await button(page, "Measure tick 7").click();
  await page.getByRole("alert").filter({ hasText: "Use an integer from 0 to 30 dBm." }).waitFor();
  await page.waitForFunction(() => document.activeElement?.getAttribute("aria-invalid") === "true");
  assert(await button(page, "Save").isDisabled(), "invalid or unsampled RF draft must not be saved");
  await west.getByLabel("Transmit power (dBm)").fill("10");
  await west.getByLabel("Antenna gain (dBi)").fill("1.25");
  await west.getByLabel("Phase offset (rad)").fill("0.125");
  await waveform.selectOption("synchronized_shared");
  await page.getByLabel("Common waveform seed").fill("64");
  await receiver.selectOption("center");
  await west.getByLabel("Phase offset (rad)").fill("0");
  await processing.selectOption("trained");
  await button(page, "Measure tick 7").click();

  const iqFromTable = (id) => page.locator(id + " tbody tr").evaluateAll(rows =>
    rows.map(row => [...row.querySelectorAll("td")].map(cell => Number(cell.textContent)))
  );
  for (const [suffix, phase, lock, evaluated] of [
    ["", "0", "acquired", 128],
    ["-null", String(Math.PI), "failed", 0],
  ]) {
    if (phase !== "0") {
      await east.getByLabel("Phase offset (rad)").fill(phase);
      await button(page, "Measure tick 7").click();
    }
    await measurement(page, "center").filter({ hasText: /Tick 7 .*serving tx-west.*native/s }).waitFor();
    await page.locator("#rf-source-model").filter({ hasText: "cochannel_v2_shared_training" }).waitFor();
    await page.locator("#rf-receiver-model").filter({ hasText: "timing-aligned-1" }).waitFor();
    await page.locator("#rf-sync").filter({ hasText: lock }).waitFor();
    await page.locator("#rf-evaluated").filter({ hasText: new RegExp("^" + evaluated + "$") }).waitFor();
    if (evaluated === 0) {
      await page.locator("#rf-ber").filter({ hasText: "Unavailable: no evaluated bits" }).waitFor();
    }

    const aligned = page.locator("#rf-aligned > summary");
    await aligned.filter({ hasText: new RegExp("· " + evaluated + " samples$") }).waitFor();
    const sidecar = resolve("examples/projects/cochannel/synchronized-timing" + suffix + ".experiment.json");
    const run = await exec(join(release, "bin", "chronos-run"), [control, "--experiment", sidecar, "--receiver", "center"], {
      env: { ...process.env, ERL_FLAGS: "+S 2:2 +A 2 +SDcpu 1 +SDio 1" },
    });
    const result = JSON.parse(run.stdout);
    assert.equal(result.experiment.source_policy.version, 2);
    const [trial] = result.observations;
    assert.equal(trial.receiver_report.sync_status, lock);
    assert.equal(trial.receiver_report.ber, evaluated === 0 ? null : 0);
    assert.deepEqual(await iqFromTable("#rf-raw"), trial.samples);
    assert.deepEqual(await iqFromTable("#rf-aligned"), trial.aligned_samples);
    await waitFrame(page, 7);
    if (evidenceArg) {
      await mkdir(evidenceArg, { recursive: true });
      await page.locator("#rf-reading-title").evaluate(el => el.scrollIntoView({ block: "center" }));
      await page.screenshot({ path: join(evidenceArg, "rf-shared-timing-" + lock + ".png") });
    }
    checks.push("shared-timing-" + lock + "-native-browser-exact-cli-iq");
  }

  await east.getByLabel("Phase offset (rad)").fill("0");
  await west.getByLabel("Phase offset (rad)").fill("0.125");
  await waveform.selectOption("independent");
  await west.getByLabel("Waveform seed").fill("11");
  await east.getByLabel("Waveform seed").fill("11");
  await processing.selectOption("raw");
  await receiver.selectOption("desk");
  await button(page, "Measure tick 7").click();
  await measurement(page, "desk").waitFor();
  assert.match(await measurement(page, "desk").textContent(), /Tick 7 .*serving tx-west.*native/s);
  const raw = page.locator("#rf-raw > summary");
  await raw.filter({ hasText: "128 samples" }).waitFor();
  await raw.click();
  assert.equal(await page.locator("#rf-raw tbody tr").count(), 128);
  assert.match(await page.locator("#rf-stage-preview").textContent(), /raw geometry preview/);
  assert.match(await page.locator("#rf-snr").textContent(), /Unavailable: no noise/);
  assert.match(await page.locator("#rf-sinr").textContent(), /dB/);
  checks.push("native-raw-128-source-controls-stable-serving-validation-focus");
  await processing.selectOption("trained");
  await button(page, "Measure tick 7").click();
  await raw.filter({ hasText: "336 samples" }).waitFor();
  await page.locator("#rf-sync").filter({ hasText: "acquired" }).waitFor();
  await page.locator("#rf-evaluated").filter({ hasText: "128" }).waitFor();
  await page.locator("#rf-aligned > summary").filter({ hasText: "128 samples" }).waitFor();
  const deskIdentity = await measurement(page, "desk").textContent();
  await waitFrame(page, 7);
  checks.push("trained-336-and-128-corrected-at-same-tick");
  await button(page, "Pin baseline").first().click();
  await page.locator(".bench-case-mark.is-pinned").waitFor();
  await button(page, "Step").first().click();
  await waitFrame(page, 8);
  await page.locator("#rf-stale").waitFor();
  assert(await button(page, "Save").isDisabled());
  assert.match(await page.locator("#rf-reading-id").textContent(), /Tick 7/);
  await button(page, "Measure tick 8").click();
  await page.locator("#rf-reading-id").filter({ hasText: "Tick 8" }).waitFor();
  await receiver.selectOption("center");
  await button(page, "Measure tick 8").click();
  await measurement(page, "center").waitFor();
  assert.notEqual(await measurement(page, "center").textContent(), deskIdentity);
  await west.getByLabel("Transmit power (dBm)").fill("0");
  await west.getByLabel("Antenna gain (dBi)").fill("-10");
  await east.getByLabel("Transmit power (dBm)").fill("30");
  await east.getByLabel("Antenna gain (dBi)").fill("30");
  await button(page, "Measure tick 8").click();
  await page.locator("#rf-sync").filter({ hasText: "failed" }).waitFor();
  await page.locator("#rf-evaluated").filter({ hasText: /^0$/ }).waitFor();
  await page.locator("#rf-ber").filter({ hasText: "Unavailable: no evaluated bits" }).waitFor();
  await page.locator("#rf-aligned > summary").filter({ hasText: "0 samples" }).waitFor();
  checks.push("failed-lock-retains-raw-and-does-not-invent-ber");
  await west.getByLabel("Transmit power (dBm)").fill("10");
  await west.getByLabel("Antenna gain (dBi)").fill("1.25");
  await east.getByLabel("Transmit power (dBm)").fill("10");
  await east.getByLabel("Antenna gain (dBi)").fill("0");
  await receiver.selectOption("desk");
  await button(page, "Measure tick 8").click();
  await measurement(page, "desk").waitFor();
  checks.push("pin-then-step-demonstrates-stale-result-and-different-receiver");
  await page.locator("#local-project-tools > summary").click();
  await page.getByLabel("Copy name").fill("Configured RF copy");
  await button(page, "Save As").click();
  await page.waitForFunction((before) => location.href !== before && /\/bench$/.test(location.href), originalDetail + "/bench");
  await status(page).filter({ hasText: "Saved · revision 1" }).waitFor();
  await openRF(page);
  await measurement(page, "desk").filter({ hasText: "Tick 8" }).waitFor();
  assert.equal(await page.getByLabel("Receiver processing").inputValue(), "trained");
  assert.equal(await page.getByRole("group", { name: "tx-west" }).getByLabel("Phase offset (rad)").inputValue(), "0.125");
  const exported = await context.request.get(page.url().replace(/\/bench$/, "/export?revision=1"));
  assert.equal(exported.status(), 200);
  const packageBytes = await exported.body();
  const project = JSON.parse(packageBytes);
  assert.equal(project.version, 2);
  const item = project.variants.find((value) => value.id === project.active_variant);
  assert.equal(item.receiver_id, "desk");
  assert.equal(item.experiment_evidence.tick, 8);
  assert.equal(item.experiment_evidence.engine.engine, "native");
  assert.equal(item.experiment_evidence.raw_samples.length, 336);
  assert.equal(item.experiment_evidence.aligned_samples.length, 128);
  const pinned = project.variants.find((value) => value.id.startsWith("rf-pin-"));
  assert.equal(pinned.receiver_id, "desk");
  assert.equal(pinned.experiment_evidence.tick, 7);
  assert.deepEqual(pinned.experiment, item.experiment);
  assert.notDeepEqual(pinned.experiment_evidence.raw_samples, item.experiment_evidence.raw_samples);
  assert.deepEqual(await (await context.request.get(originalDetail + "/export?revision=1")).body(), originalBytes);
  const input = join(scratch, "configured.chronos.json");
  await writeFile(input, packageBytes);
  const run = await exec(join(release, "bin", "chronos-run"), [input], {
    env: { ...process.env, ERL_FLAGS: "+S 2:2 +A 2 +SDcpu 1 +SDio 1" },
  });
  const result = JSON.parse(run.stdout);
  assert.equal(result.project.sha256, hash(packageBytes));
  assert.equal(result.experiment.sha256, item.experiment_evidence.sha256);
  assert.deepEqual(result.observations[0].samples, item.experiment_evidence.raw_samples);
  assert.deepEqual(result.observations[0].aligned_samples, item.experiment_evidence.aligned_samples);
  checks.push("save-as-reopened-v2-unchanged-original-v1-native-cli-exact-raw-and-corrected");
  if (evidenceArg) {
    await mkdir(evidenceArg, { recursive: true });
    for (const width of [1280, 900]) {
      await page.setViewportSize({ width, height: 900 });
      if (!(await page.locator("#rf-reading-title").isVisible())) await openRF(page);
      for (const colorScheme of ["dark", "light"]) {
        await page.emulateMedia({ colorScheme });
        await page.locator("#rf-bench-title").evaluate(el => el.scrollIntoView({ block: "nearest" }));
        assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 2));
        await page.screenshot({ path: join(evidenceArg, "rf-native-" + width + "-" + colorScheme + ".png") });
      }
    }
  }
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
