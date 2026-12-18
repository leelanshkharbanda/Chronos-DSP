// Replays the user workflow against the packaged local launcher and native DSP.
// The two fault injections touch only this script's private scratch ledger.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { spawn, execFile } from "node:child_process";
import { once } from "node:events";
import { chmod, mkdir, mkdtemp, readFile, rm, rmdir, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { promisify } from "node:util";
import { launchChromium } from "./browser_playwright.mjs";

const [, , releaseArg, ...options] = process.argv;
const power = options.includes("--power");
const configured = options.includes("--configured") || power;
const requestedEvidence = options.find((option) => !["--configured", "--power"].includes(option));
assert(releaseArg, "Usage: node scripts/e2e_local_sweeps.mjs <release> [evidence-directory] [--configured|--power]");
const release = resolve(releaseArg);
const evidence = requestedEvidence && resolve(requestedEvidence);
if (evidence) await mkdir(evidence, { recursive: true });
const dir = await mkdtemp(join(tmpdir(), "chronos-studio-sweeps-"));
const data = join(dir, "private");
const grantFile = join(dir, "grant");
const opener = join(dir, "opener");
const exec = promisify(execFile);
const checks = [];
const hash = (bytes) => createHash("sha256").update(bytes).digest("hex");
const children = new Set();
const errors = [];
const log = [];
const fixture = resolve(configured ? "examples/sweeps/configured-rf.chronos.json" : "examples/projects/open-field-wall.chronos.json");
let browser;

async function freePort() {
  const socket = createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const { port } = socket.address();
  socket.close();
  await once(socket, "close");
  return port;
}

async function start() {
  await rm(grantFile, { force: true });
  const port = await freePort();
  const child = spawn(join(release, "bin/chronos-studio"), ["--port", String(port)], {
    env: {
      PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
      HOME: dir,
      TMPDIR: dir,
      CHRONOS_DESKTOP_DATA_DIR: data,
      CHRONOS_DESKTOP_BROWSER: opener,
      CAPTURE_GRANT: grantFile,
      ERL_FLAGS: "+S 2:2",
    },
  });
  children.add(child);
  child.stdout.on("data", (chunk) => log.push(String(chunk)));
  child.stderr.on("data", (chunk) => log.push(String(chunk)));
  for (let i = 0; i < 200; i++) {
    assert.equal(child.exitCode, null, log.join(""));
    const grant = await readFile(grantFile, "utf8").catch(() => "");
    if (grant.trim()) {
      await chmod(grantFile, 0o600);
      return { child, grant: new URL(grant.trim()) };
    }
    await sleep(50);
  }
  throw new Error("Native Studio did not provide a grant. " + log.join(""));
}

async function stop(server) {
  if (server.child.exitCode === null) {
    const finished = once(server.child, "exit");
    server.child.kill("SIGTERM");
    await finished;
  }
  children.delete(server.child);
}

async function connect(server) {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, colorScheme: "dark" });
  const page = await context.newPage();
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto(server.grant.href);
  await page.waitForURL("**/studio");
  return { context, page };
}

async function capture(page, name) {
  if (!evidence) return;
  for (const width of [640, 1280]) {
    await page.setViewportSize({ width, height: 800 });
    for (const colorScheme of ["dark", "light"]) {
      await page.emulateMedia({ colorScheme });
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
      await page.evaluate(() => { window.scrollTo(0, 0); document.querySelector("#local-sweeps").scrollTop = 0; });
      await page.screenshot({ path: join(evidence, [name, colorScheme, width].join("-") + ".png") });
    }
  }
  await page.setViewportSize({ width: 1280, height: 800 });
  await page.emulateMedia({ colorScheme: "dark" });
}

async function assertTableContrast(page) {
  for (const colorScheme of ["dark", "light"]) {
    await page.emulateMedia({ colorScheme });
    for (const name of ["ledger", "summary"]) {
      const result = await page.locator(`#sweep-${name} tbody td`).first().evaluate((cell) => {
        const rgb = (style) => style.match(/^rgb\((\d+), (\d+), (\d+)\)$/)?.slice(1).map(Number);
        const surface = cell.closest(".sweep-sheet");
        const luminance = (channels) => channels
          .map((channel) => channel / 255)
          .map((value) => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4)
          .reduce((sum, value, index) => sum + value * [0.2126, 0.7152, 0.0722][index], 0);
        const foreground = getComputedStyle(cell).color;
        // Normalize color-mix()/srgb style values before measuring.
        const canvas = document.createElement("canvas");
        canvas.width = canvas.height = 1;
        const ctx = canvas.getContext("2d");
        ctx.fillStyle = getComputedStyle(surface).backgroundColor;
        ctx.fillRect(0, 0, 1, 1);
        const light = [luminance(rgb(foreground)), luminance([...ctx.getImageData(0, 0, 1, 1).data].slice(0, 3))].sort((a, b) => b - a);
        return (light[0] + 0.05) / (light[1] + 0.05);
      });
      assert(result >= 4.5, `${colorScheme} ${name} contrast: ${result}`);
    }
  }
  await page.emulateMedia({ colorScheme: "dark" });
}

const text = (page, selector) => page.locator(selector).textContent();
const button = (page, name) => page.getByRole("button", { name, exact: true });
const link = (page, name) => page.getByRole("link", { name, exact: true });
const state = (page, value) => page.locator(`#sweep-state[data-state="${value}"]`).waitFor();
const recorded = async (page) => Number(await text(page, "#sweep-completed"));
const liveReady = (page) => page.locator("[data-phx-main].phx-connected").waitFor({ state: "attached" });

async function results(context, server, localPath) {
  const response = await context.request.get(new URL(localPath + "/download/results.json", server.grant).href);
  assert.equal(response.status(), 200);
  assert.match(response.headers()["cache-control"], /no-store/);
  return response.json();
}

async function verifyPlotGeometry(page, id, points) {
  const maximum = id === "ber" ? 1 : Math.max(...points.map(({ mean, sd }) => mean + (sd || 0)));
  if (maximum === 0) return 0;
  const panel = page.locator(`#sweep-plot-${id}`);
  const midpoint = await panel.locator(".sweep-plot-scale").evaluate((scale) => {
    const range = scale.getBoundingClientRect();
    const center = scale.children[1].getBoundingClientRect();
    return { x: center.left + center.width / 2, scale: range.left + range.width / 2 };
  });
  assert(Math.abs(midpoint.x - midpoint.scale) <= 1, JSON.stringify({ id, midpoint }));

  let clipped = 0;
  for (const { group, mean, sd } of points.filter(({ sd }) => sd > 0)) {
    const geometry = await panel.locator(`li[data-group="${group}"]`).evaluate((row) => {
      const track = row.querySelector(".sweep-plot-track").getBoundingClientRect();
      const mean = row.querySelector(".sweep-plot-mean").getBoundingClientRect();
      const spread = row.querySelector(".sweep-plot-whisker").getBoundingClientRect();
      return { track: track.left, length: track.width, mean: mean.left + mean.width / 2, left: spread.left, right: spread.right };
    });
    const low = Math.max(0, mean - sd);
    const high = Math.min(maximum, mean + sd);
    const physical = (value) => geometry.track + geometry.length * value / maximum;
    assert(Math.abs(geometry.mean - physical(mean)) <= 1, JSON.stringify({ id, group, geometry }));
    assert(Math.abs(geometry.left - physical(low)) <= 1 && Math.abs(geometry.right - physical(high)) <= 1.5,
      JSON.stringify({ id, group, geometry, low, high }));
    if (mean - sd < 0 || mean + sd > maximum) clipped++;
  }
  return clipped;
}

async function verifyComparisonPlots(page, observed, powerUnit, window, { clipped = false, name } = {}) {
  const table = page.locator("#sweep-summary");
  assert.equal(await table.locator("tbody tr").count(), observed.summaries.length);
  assert.equal(await text(page, "#sweep-plot-power .sweep-plot-unit"), powerUnit);
  assert.match(await text(page, "#sweep-summary-power-unit"), new RegExp(powerUnit + "; " + window));
  assert.match(await text(page, "#sweep-summary-ber-unit"), /fraction of evaluated bits in each scored block/);
  const byMetric = {};
  for (const [id, metric] of [["power", "sample_power_linear"], ["ber", "block_ber"]]) {
    const matching = await table.locator(`td[data-measure="${id}"]`).evaluateAll((cells) => cells.map((cell) =>
      ["mean", "sd"].map((kind) => cell.querySelector(`[data-stat="${kind}"]`).textContent.trim())));
    assert.deepEqual(matching.map((group) => group.map((number) => number === "Not recorded" ? null : Number(number))),
      observed.summaries.map((summary) => [summary[metric].mean, summary[metric].sample_sd]));

    const expected = observed.summaries.flatMap((summary, index) => {
      const { n, mean, sample_sd } = summary[metric];
      return n > 0 && mean !== null ? [{ group: index + 1, mean, sd: sample_sd, seeds: n }] : [];
    }).slice(0, 12);
    assert(expected.length >= 2, `the native fixture must exercise an actual ${id} comparison`);
    const plotted = await page.locator(`#sweep-plot-${id} li[data-group]`).evaluateAll((rows) => rows.map((row) => ({
      group: Number(row.dataset.group), mean: Number(row.dataset.mean),
      sd: row.dataset.spread === undefined ? null : Number(row.dataset.spread), seeds: Number(row.dataset.seeds),
    })));
    assert.deepEqual(plotted, expected);
    byMetric[id] = expected;
    for (const { group } of plotted) {
      const matched = table.locator(`#sweep-group-${group}`);
      assert.equal((await matched.locator('[scope="row"]').textContent()).trim(), `G${group}`);
      assert((await matched.textContent()).includes(String(observed.summaries[group - 1].carrier_hz)));
    }
  }

  const exactValues = link(page, "Read the comparison table");
  for (const colorScheme of ["light", "dark"]) {
    await page.setViewportSize({ width: 640, height: 580 });
    await page.emulateMedia({ colorScheme, reducedMotion: "reduce" });
    await exactValues.focus();
    const visible = await page.locator("#sweep-plot-power .sweep-plot-row").first().evaluate((row) => {
      const diamond = row.querySelector(".sweep-plot-mean");
      const track = row.querySelector(".sweep-plot-track");
      const mark = diamond.getBoundingClientRect();
      const width = track.getBoundingClientRect().width;
      const rgb = (s) => s.match(/^rgb\((\d+), (\d+), (\d+)\)$/)?.slice(1).map(Number);
      const normal = document.createElement("canvas").getContext("2d");
      const normalize = (colour) => {
        normal.clearRect(0, 0, 1, 1);
        normal.fillStyle = colour;
        normal.fillRect(0, 0, 1, 1);
        return [...normal.getImageData(0, 0, 1, 1).data.slice(0, 3)];
      };
      const luminance = (channels) => channels.map((n) => n / 255)
        .map((n) => n <= 0.04045 ? n / 12.92 : ((n + 0.055) / 1.055) ** 2.4)
        .reduce((sum, n, i) => sum + n * [0.2126, 0.7152, 0.0722][i], 0);
      const paint = getComputedStyle(diamond);
      const colors = [luminance(rgb(paint.backgroundColor)), luminance(normalize(getComputedStyle(row.closest(".sweep-sheet")).backgroundColor))]
        .sort((a, b) => b - a);
      const metrics = {
        pageWidth: document.documentElement.scrollWidth, viewportWidth: innerWidth,
        markWidth: mark.width, markLeft: mark.left, markRight: mark.right, trackWidth: width,
        transition: getComputedStyle(diamond).transitionDuration,
        reducedMotion: matchMedia("(prefers-reduced-motion: reduce)").matches,
      };
      return {
        layoutFits: metrics.pageWidth <= metrics.viewportWidth && metrics.markWidth > 7 && metrics.trackWidth > 200 &&
          metrics.markLeft >= 0 && metrics.markRight <= metrics.viewportWidth && metrics.reducedMotion && Number.parseFloat(metrics.transition) <= 0.001,
        ...metrics,
        contrast: (colors[0] + 0.05) / (colors[1] + 0.05),
      };
    });
    assert(visible.layoutFits && visible.contrast >= 3, JSON.stringify({ colorScheme, ...visible }));
    for (const [id, measured] of Object.entries(byMetric)) {
      const atBounds = await verifyPlotGeometry(page, id, measured);
      if (clipped && id === "ber") assert(atBounds > 0, "fixture must clip a non-zero sample spread at a physical bound");
    }
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => document.activeElement?.id === "sweep-table-heading");
    await page.keyboard.press("Tab");
    assert.equal(await page.evaluate(() => document.activeElement?.getAttribute("aria-label")), "Scrollable summary");
    if (evidence) {
      await page.locator("#sweep-comparison").screenshot({
        path: join(evidence, `comparison-${name || (configured ? "configured" : "wall")}-${colorScheme}-640.png`),
      });
    }
  }
  await page.setViewportSize({ width: 1280, height: 800 });
  await page.emulateMedia({ colorScheme: "dark", reducedMotion: "no-preference" });
  checks.push("native power and BER plot values, descriptive spreads and seed counts match frozen JSON; both themes fit 640px and keyboard reaches the exact table");
}

async function verifyConfigured(context, page, server) {
  assert.equal(await page.locator("#sweep-case").inputValue(), "configured-wall");
  assert.match(await text(page, "#sweep-saved-policy"), /Independent cochannel.*Trained timing receiver/s);
  for (const name of ["center", "desk"]) {
    await page.getByRole("checkbox", { name }).check();
  }
  for (const name of ["concrete", "glass"]) {
    await page.locator(`input[name="sweep[materials][]"][value="${name}"]`).check();
  }
  await page.locator("#sweep-carriers").fill("2400000000, 5800000000");
  await page.locator("#sweep-ticks").fill("7, 8");
  await page.locator("#sweep-seeds").fill("91, 92");
  await button(page, "Preview study").click();
  await page.locator("#sweep-case-count").filter({ hasText: "32 / 256" }).waitFor();
  assert.match(await text(page, "#sweep-capture-cost"), /10752 complex samples \(336 per case\)/);
  assert.match(await text(page, "#sweep-preview"), /32256 \/ 262144 sample operations \(3 blocks per case\)/);
  await capture(page, "configured-preview");
  await button(page, "Start study").click();
  await state(page, "completed");
  const path = new URL(page.url()).pathname;
  const complete = await results(context, server, path);
  assert.equal(complete.schema_version, 2);
  assert.equal(complete.engine.engine, "native");
  assert.equal(complete.rows.length, 32);
  await verifyComparisonPlots(page, complete, "relative linear renderer units", "Full raw capture before receiver correction");
  const acquired = complete.rows.find((row) => row.measurement.sync_status === "acquired");
  const missed = complete.rows.find((row) => row.measurement.sync_status === "failed");
  assert(acquired && missed);

  for (const row of [acquired, missed]) {
    await button(page, `Inspect case ${row.index}`).click();
    await page.locator("#sweep-selected-id").filter({ hasText: row.id }).waitFor();
    assert.equal(await text(page, "#sweep-selected-samples"), "336");
    assert.equal(row.samples.length, 336);
    const delta = page.locator("#sweep-power-delta");
    const referenceId = await delta.getAttribute("data-reference-id");
    const reference = complete.rows.find((candidate) => candidate.id === referenceId);
    assert(reference && reference.id !== row.id);
    for (const field of ["receiver_id", "tick", "seed"]) assert.equal(reference[field], row[field]);
    assert.equal(reference.measurement.power_unit, row.measurement.power_unit);
    assert.equal(Number(await delta.getAttribute("data-value")),
      row.measurement.observed_block_power - reference.measurement.observed_block_power);
    const detail = await text(page, ".sweep-detail");
    assert.match(detail, /Serving source\s*west \(tx-west; fixed\)/s);
    assert.match(detail, /Expected SNR\s*Unavailable \(no noise\)/s);
    assert.match(detail, /Expected SINR\s*-?\d/s);
    if (row === missed) {
      assert.match(await text(page, "#sweep-selected-sync"), /Failed/);
      assert.equal(await text(page, "#sweep-selected-ber"), "Unavailable");
      assert.equal(row.measurement.bits_evaluated, 0);
      assert.equal(row.measurement.bits_discarded, 128);
      assert.equal(row.aligned_samples.length, 0);
    } else {
      assert.equal(await text(page, "#sweep-selected-sync"), "Acquired");
      assert.match(await text(page, "#sweep-selected-ber"), /fraction/);
      assert.equal(row.aligned_samples.length, 128);
    }
  }

  const downloads = {};
  for (const name of ["source.json", "spec.json", "rows.csv", "summary.csv"]) {
    const response = await context.request.get(new URL(path + "/download/" + name, server.grant).href);
    assert.equal(response.status(), 200);
    downloads[name] = join(dir, name);
    await writeFile(downloads[name], await response.body());
  }
  const rowHeader = (await readFile(downloads["rows.csv"], "utf8")).split("\r\n")[0];
  assert.match(rowHeader, /sync_status.*snr_db.*sinr_db/);
  const summaryHeader = (await readFile(downloads["summary.csv"], "utf8")).split("\r\n")[0];
  assert.match(summaryHeader, /acquired_seeds_json,failed_sync_seeds_json,ber_unavailable_seeds_json/);
  const cli = await exec(join(release, "bin/chronos-run"), [
    "sweep", downloads["source.json"], "--plan", downloads["spec.json"],
  ], { env: { ...process.env, ERL_FLAGS: "+S 2:2" }, maxBuffer: 2 ** 22, timeout: 30000 });
  const standalone = JSON.parse(cli.stdout);
  assert.deepEqual(standalone.plan, complete.plan);
  assert.deepEqual(standalone.rows, complete.rows);
  assert.deepEqual(standalone.summaries, complete.summaries);

  const outsider = await browser.newContext();
  const unauthenticated = await outsider.request.get(new URL(path + "/download/results.json", server.grant).href, { maxRedirects: 0 });
  assert.notEqual(unauthenticated.status(), 200);
  await outsider.close();
  await assertTableContrast(page);
  await capture(page, "configured-completed");
  checks.push("authenticated native browser: 32 configured rows, both lock outcomes, 336 raw I/Q, explicit serving key and separate SNR/SINR; exported JSON and summaries exactly match frozen-project packaged CLI; unauthenticated download denied");
}

async function verifyLegacy(context, page, server, project, interactive) {
  assert.equal(await page.locator("#sweep-case").inputValue(), "concrete-wall");
  await page.locator("#sweep-carriers").fill("2.4 GHz");
  await button(page, "Preview study").click();
  await page.getByRole("alert").filter({ hasText: "integer Hz" }).waitFor();
  await page.locator("#sweep-carriers").fill("2400000000, 5800000000");
  await page.locator("#sweep-ticks").fill("7, 8");
  await page.locator("#sweep-seeds").fill("1");
  await page.locator("#sweep-repetitions").fill("16");
  for (const name of ["concrete", "glass", "brick"]) {
    await page.locator(`input[name="sweep[materials][]"][value="${name}"]`).check();
  }
  await page.getByRole("checkbox", { name: "rx1" }).check();
  const previewButton = button(page, "Preview study");
  await previewButton.focus();
  await page.keyboard.press("Enter");
  await page.locator("#sweep-case-count").filter({ hasText: "192 / 256" }).waitFor();
  await page.waitForFunction(() => document.activeElement?.id === "sweep-preview", null, { timeout: 4000 });
  await capture(page, "preview");
  await button(page, "Start study").click();
  await liveReady(page);
  await state(page, "running");
  await interactive.getByRole("button", { name: "Step", exact: true }).first().click();
  await interactive.waitForFunction(() => window.lastFrame?.tick === 8);
  await state(page, "running");
  await page.waitForFunction(() => Number(document.querySelector("#sweep-completed")?.textContent) > 0);
  await button(page, "Stop after current case").click();
  await state(page, "cancelled");
  const retained = await recorded(page);
  assert(retained > 0 && retained < 192);
  const localPath = new URL(page.url()).pathname;
  const study = localPath.split("/").at(-1);
  const before = await results(context, server, localPath);
  assert.equal(before.rows.length, retained);
  assert.equal(before.engine.engine, "native");
  assert.equal(before.status, "cancelled");
  assert.equal(before.studio_snapshot.revision, 1);
  const checkpoint = join(data, "projects", ".sweeps", project, study, "rows");
  const source = await (await context.request.get(new URL(localPath + "/download/source.json", server.grant).href)).body();
  assert.equal(hash(source), before.studio_snapshot.snapshot_sha256);
  await capture(page, "stopped");
  checks.push(`native preview 192; bench Step registered while running; stopped with ${retained} durable rows`);

  const privateCheck = await browser.newContext();
  assert.equal((await privateCheck.request.get(new URL(localPath, server.grant).href)).status(), 403);
  assert.equal((await privateCheck.request.get(new URL(localPath + "/download/results.json", server.grant).href)).status(), 403);
  await privateCheck.close();
  await context.close();
  await stop(server);

  // Reopen the actual study after a new packaged process and fresh browser
  // context, with no in-memory worker, session, or LiveView state to reuse.
  server = await start();
  ({ context, page } = await connect(server));
  await page.goto(new URL(`/studio/projects/${project}/sweeps`, server.grant).href);
  await page.getByRole("link", { name: new RegExp(study.slice(0, 10)) }).click();
  await liveReady(page);
  await state(page, "cancelled");
  assert.equal(await recorded(page), retained);
  const reopened = await results(context, server, localPath);
  assert.deepEqual(reopened.rows, before.rows);
  checks.push("fresh native process and browser reopen the exact saved plan and identical rows");

  // Put one checksummed failed row in the first unrun trial. Its render can
  // succeed on retry, which proves completed and missing rows are not retried.
  const trial = await page.locator(`#sweep-row-${retained + 1}`).evaluate((row) => ({
    index: Number(row.cells[0].textContent),
    id: row.dataset.runId,
    material: row.cells[1].textContent.trim(),
    carrier_hz: Number(row.cells[2].textContent),
    receiver_id: row.cells[3].textContent.trim(),
    tick: Number(row.cells[4].textContent),
    seed: Number(row.cells[5].textContent),
  }));
  const injected = JSON.stringify({
    ...trial,
    status: "error",
    differences_from_source: {},
    error: { code: "run_failed", field: "receiver", message: "Scratch-ledger test: receiver render stopped." },
  });
  await writeFile(join(checkpoint, `case-${trial.index}.json`), JSON.stringify({ payload: injected, sha256: hash(injected) }), { flag: "wx", mode: 0o600 });
  await page.reload();
  await liveReady(page);
  const failedButton = button(page, `Inspect case ${trial.index}`);
  await failedButton.focus();
  await page.keyboard.press("Space");
  await page.locator("#sweep-selected-error").filter({ hasText: "receiver render stopped" }).waitFor();
  await button(page, "Retry failed cases only").click();
  await state(page, "partial");
  const retried = await results(context, server, localPath);
  assert.deepEqual(retried.rows.slice(0, retained), before.rows);
  assert.equal(retried.rows.length, retained + 1);
  assert.equal(retried.rows.at(-1).id, trial.id);
  assert.equal(retried.rows.at(-1).status, "ok");
  checks.push("failed-case reason is keyboard reachable; retry only changes that row with stable ID");

  await button(page, "Resume remaining cases").click();
  await state(page, "running");
  const badOutput = join(checkpoint, "case-191.json");
  await mkdir(badOutput, { mode: 0o700 });
  await state(page, "failed");
  await page.locator("#sweep-run-error").waitFor();
  const interrupted = await results(context, server, localPath);
  assert(interrupted.rows.length >= retained + 1 && interrupted.rows.length < 192);
  assert.deepEqual(interrupted.rows.slice(0, retained + 1), retried.rows);
  await rmdir(badOutput);
  await page.reload();
  await liveReady(page);
  await button(page, "Resume remaining cases").click();
  await state(page, "completed");
  const complete = await results(context, server, localPath);
  assert.equal(complete.rows.length, 192);
  assert.equal(new Set(complete.rows.map((row) => row.id)).size, 192);
  assert.deepEqual(complete.rows.slice(0, retained + 1), retried.rows);
  assert(complete.rows.every((row, index) => row.index === index + 1 && row.status === "ok"));
  checks.push(`output write failure preserved ${interrupted.rows.length} verified rows; resume completed 192 unique ordered cases`);
  await verifyComparisonPlots(page, complete, "linear, referenced to 10 mW", "Raw receiver block before correction");

  const picked = complete.rows[0];
  await button(page, "Inspect case 1").click();
  assert.equal(await text(page, "#sweep-selected-id"), picked.id);
  assert.equal(await page.locator("#sweep-selected-power").getAttribute("data-unit"), picked.measurement.power_unit);
  assert.equal(Number(await page.locator("#sweep-selected-power").getAttribute("data-value")), picked.measurement.observed_block_power);
  const oneSpec = {
    version: 1, case_id: complete.plan.source_case_id, wall_id: complete.plan.wall_id,
    materials: [picked.material], carrier_hz: [picked.carrier_hz],
    receiver_ids: [picked.receiver_id], ticks: [picked.tick], seeds: [picked.seed],
  };
  const file = join(dir, "one.json");
  const frozen = join(dir, "source.chronos.json");
  const output = join(dir, "headless.json");
  await writeFile(file, JSON.stringify(oneSpec));
  await writeFile(frozen, source);
  await exec(join(release, "bin/chronos-run"), ["sweep", frozen, "--plan", file, "--output", output], {
    env: { PATH: "/usr/bin:/bin:/usr/sbin:/sbin", HOME: dir, TMPDIR: dir, ERL_FLAGS: "+S 2:2" },
  });
  const replay = JSON.parse(await readFile(output, "utf8"));
  assert.deepEqual(replay.rows[0].measurement, picked.measurement);
  assert.deepEqual(replay.rows[0].samples, picked.samples);
  assert.equal(replay.rows[0].effective_noise_seed, picked.effective_noise_seed);
  for (const [label, field] of [["Raw rows CSV", "observed_block_power"], ["Summary CSV", "sample_power_linear_mean"]]) {
    const saved = page.waitForEvent("download");
    await link(page, label).click();
    const downloaded = await saved;
    const csv = await readFile(await downloaded.path(), "utf8");
    assert(csv.split("\r\n")[0].includes(field));
    assert(csv.split("\r\n")[0].includes("model_version"));
  }
  await assertTableContrast(page);
  await capture(page, "completed");
  checks.push(`selected case matches packaged single-row CLI across ${picked.samples.length} I/Q samples, units and noise seed; both CSV files downloaded`);

  const ledger = join(checkpoint, "..", "study.json");
  const original = await readFile(ledger);
  const altered = JSON.parse(original);
  altered.model_version = "other-propagation-model";
  await writeFile(ledger, JSON.stringify(altered));
  await page.reload();
  await page.getByRole("heading", { name: "Sweep unavailable" }).waitFor();
  await writeFile(ledger, original);
  assert.deepEqual((await results(context, server, localPath)).rows, complete.rows);
  checks.push("wrong-model frozen identity refused; light and dark ledger/summary text contrast tested");

  await page.goto(new URL(`/studio/projects/${project}/sweeps`, server.grant).href);
  await liveReady(page);
  await button(page, "Preview study").click();
  await page.locator("#sweep-case-count").filter({ hasText: "1 / 256" }).waitFor();
  await button(page, "Start study").click();
  await state(page, "completed");
  const single = await results(context, server, new URL(page.url()).pathname);
  assert.equal(single.rows.length, 1);
  assert.equal(single.rows[0].measurement.complex_sample_count, 128);
  assert.equal(await page.locator("#sweep-comparison .sweep-plot-mean").count(), 0);
  assert.match(await text(page, "#sweep-plot-power"), /At least two groups with recorded samples/);
  checks.push("default one-case trial completes end-to-end without inventing a comparison");

  await page.goto(new URL(`/studio/projects/${project}/sweeps`, server.grant).href);
  await liveReady(page);
  await page.locator('input[name="sweep[materials][]"][value="glass"]').check();
  await page.getByLabel("Transmitter powers (dBm)").fill("13, 16");
  await page.getByLabel("Base seeds (integers)").fill("1, 15");
  await button(page, "Preview study").press("Enter");
  await page.locator("#sweep-case-count").filter({ hasText: "4 / 256" }).waitFor();
  await button(page, "Start study").press("Enter");
  await state(page, "completed");
  const clipped = await results(context, server, new URL(page.url()).pathname);
  assert.deepEqual(clipped.rows.map((row) => [row.tx_power_dbm, row.seed, row.measurement.ber]),
    [[13, 1, 0.015625], [13, 15, 0], [16, 1, 0], [16, 15, 0]]);
  await verifyComparisonPlots(page, clipped, "linear, referenced to 10 mW", "Raw receiver block before correction", {
    clipped: true, name: "clipped-ber",
  });
  checks.push("actual glass sweep clips a non-zero BER whisker to zero while displaying the full exact spread in the table");
  return { context, server };
}

try {
  await writeFile(opener, '#!/bin/sh\numask 077\nprintf "%s\\n" "$1" > "$CAPTURE_GRANT"\n', { mode: 0o700 });
  browser = await launchChromium();
  let server = await start();
  let { context, page } = await connect(server);

  await link(page, "Open projects").click();
  await page.getByRole("textbox", { name: "Project name", exact: true }).fill("Verified sweep fixture");
  await page.locator('input[type="file"]').setInputFiles(fixture);
  await button(page, "Import copy").click();
  await page.getByRole("heading", { name: "Verified sweep fixture" }).waitFor();
  await link(page, "Open saved project").click();
  await page.locator("#local-project .project-save-status").filter({ hasText: "Saved · revision 1" }).waitFor();
  const bench = new URL(page.url());
  const project = bench.pathname.match(/projects\/([0-9a-f]{32})\/bench$/)[1];
  const interactive = await context.newPage();
  await interactive.goto(bench.href);
  await interactive.waitForFunction(() => window.lastFrame?.tick === 7);
  await page.locator("#local-project-tools > summary").click();
  await link(page, "Sweep saved case").click();
  assert.equal((await context.request.get(new URL("/assets/local_sweeps.css", server.grant).href)).status(), 200);
  await page.locator("#sweep-form").waitFor();
  await liveReady(page);
  if (power) {
    const { verifySweepPower } = await import("./e2e_sweep_power.mjs");
    await verifySweepPower({ context, page, server, checks });
    const output = await results(context, server, new URL(page.url()).pathname);
    const plotted = page.locator("#sweep-plot-power .sweep-plot-row");
    assert.equal(await plotted.count(), 2);
    for (const [index, summary] of output.summaries.entries()) {
      assert.match(await plotted.nth(index).innerText(), new RegExp(`\\b${summary.tx_power_dbm} dBm TX\\b`));
      assert.equal(Number(await plotted.nth(index).getAttribute("data-mean")), summary.sample_power_linear.mean);
      assert.equal(await plotted.nth(index).getAttribute("data-seeds"), "2");
    }
    assert.match(await text(page, "#sweep-comparison"), /TX power labels refer to\s+west/);
    checks.push("both named transmitter power levels appear in the chart with native means and two measured seeds");
  } else if (configured) {
    await verifyConfigured(context, page, server);
  } else {
    ({ context, server } = await verifyLegacy(context, page, server, project, interactive));
  }
  assert.deepEqual(errors, []);
  await context.close();
  await stop(server);
  console.log(JSON.stringify({ passed: checks }));
} catch (error) {
  console.error(JSON.stringify({ passed: checks, browserErrors: errors }));
  throw error;
} finally {
  await browser?.close();
  for (const child of children) child.kill("SIGTERM");
  await Promise.all([...children].filter((child) => child.exitCode === null && child.signalCode === null).map((child) => once(child, "exit")));
  await rm(dir, { recursive: true, force: true });
}
