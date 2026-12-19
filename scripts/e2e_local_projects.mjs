// Run against a native desktop launcher that uses an empty temporary data
// directory and captures its first-open URL in a file. Never print the grant.
import assert from "node:assert/strict";
import { mkdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { launchChromium } from "./browser_playwright.mjs";

const [, , grantFile, evidence] = process.argv;
assert(grantFile, "Usage: node scripts/e2e_local_projects.mjs <captured-grant-file> [evidence-dir]");
const grant = new URL((await readFile(grantFile, "utf8")).trim());
assert.equal(grant.hostname, "127.0.0.1");
assert.equal(grant.pathname, "/desktop");
assert(grant.hash);
if (evidence) await mkdir(evidence, { recursive: true });

const browser = await launchChromium();
const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, colorScheme: "dark" });
const page = await context.newPage();
const pages = [page];
const errors = [];
page.on("pageerror", (error) => errors.push(error.message));

const open = (pathname) => grant.origin + pathname;
const benchRoute = /\/studio\/projects\/([0-9a-f]{32})\/bench$/;
const status = (tab) => tab.locator("#local-project .project-save-status");
const tools = (tab) => tab.locator("#local-project-tools > summary");
const notes = (tab) => tab.locator("#local-project-notes > summary");
const save = async (tab) => tab.getByRole("button", { name: "Save", exact: true }).click();
const awaitText = (node, text) => node.filter({ hasText: text }).waitFor();
const revisionFrom = async (tab) => Number((await status(tab).textContent()).match(/\b(?:Draft|revision) (\d+)(?:\D|$)/)[1]);
const waitForNewAutosave = (tab, priorRevision) => tab.waitForFunction((prior) => {
  const value = document.querySelector("#local-project .project-save-status")?.textContent;
  const after = value?.match(/Draft (\d+) · recovery saved/);
  return !!after && Number(after[1]) > prior;
}, priorRevision);
const name = (tab) => tab.getByRole("textbox", { name: "Project name", exact: true });
const note = (tab) => tab.getByRole("textbox", { name: "Project notes", exact: true });
const checks = [];

async function captureMatrix(tab, label) {
  if (!evidence) return;
  for (const [width, height] of [[1280, 800], [1600, 1000]]) {
    await tab.setViewportSize({ width, height });
    for (const colorScheme of ["dark", "light"]) {
      await tab.emulateMedia({ colorScheme });
      await tab.screenshot({ path: join(evidence, label + "-" + colorScheme + "-" + width + ".png"), fullPage: true });
    }
  }
  await tab.setViewportSize({ width: 1280, height: 800 });
  await tab.emulateMedia({ colorScheme: "dark" });
}

try {
  await page.goto(grant.href);
  await page.waitForURL("**/studio");
  await page.getByRole("link", { name: "Open projects", exact: true }).click();
  await page.waitForURL("**/studio/projects");
  await page.getByRole("heading", { name: "Projects", exact: true }).waitFor();
  await captureMatrix(page, "projects");

  await page.getByRole("link", { name: "New project", exact: true }).click();
  await name(page).fill("Native wall notebook");
  await notes(page).click();
  await note(page).fill("Manual checkpoint");
  await save(page);
  await page.waitForURL(benchRoute);
  await awaitText(status(page), /Saved · revision/);
  const savedUrl = page.url();
  const id = savedUrl.match(benchRoute)[1];
  const initialRevision = await revisionFrom(page);
  const detail = open("/studio/projects/" + id);
  const jsonUrl = (revision) => detail + "/export?revision=" + revision;
  const initial = await (await context.request.get(jsonUrl(initialRevision))).json();

  const scene = () => page.getByRole("tab", { name: "Scene & Walls", exact: true });
  if (!(await scene().isVisible())) {
    await page.getByRole("button", { name: "Properties", exact: true }).click();
  }
  await scene().click();
  await page.locator('[data-rail-page="scene"] button[phx-click="add_wall"]').click();
  await waitForNewAutosave(page, initialRevision);
  const changedGeometry = await revisionFrom(page);
  await page.locator("#tx-power").fill("24");
  await waitForNewAutosave(page, changedGeometry);
  const changedConfig = await revisionFrom(page);
  await tools(page).click();
  await page.getByRole("button", { name: "Capture frame as new case", exact: true }).click();
  await waitForNewAutosave(page, changedConfig);
  const beforeSave = await context.request.get(jsonUrl(initialRevision));
  assert.deepEqual(await beforeSave.json(), initial);
  await save(page);
  await awaitText(status(page), /Saved · revision/);
  const revision = await revisionFrom(page);
  assert(revision > initialRevision);
  const portable = await (await context.request.get(jsonUrl(revision))).json();
  const originalCase = initial.variants.find((item) => item.id === initial.active_variant);
  const selected = portable.variants.find((item) => item.id === portable.active_variant);
  assert.equal(selected.settings.values.tx_power, 24);
  assert.equal(selected.checkpoint.world.walls.length, originalCase.checkpoint.world.walls.length + 1);
  assert.notEqual(selected.id, initial.active_variant);
  assert.equal(selected.provenance.engine, "native");
  checks.push("manual-save-config-geometry-case-native");

  const second = await context.newPage();
  pages.push(second);
  second.on("pageerror", (error) => errors.push(error.message));
  await second.goto(savedUrl);
  await awaitText(status(second), /Saved · revision/);
  await tools(second).click();
  assert.equal(
    await second.getByRole("button", { name: selected.id + " · tick " + selected.settings.values.tick, exact: true }).getAttribute("aria-pressed"),
    "true",
  );
  await second.waitForFunction((tick) => window.lastFrame?.tick === tick, selected.settings.values.tick);
  const step = second.getByRole("button", { name: "Step", exact: true }).first();
  await step.click();
  await second.waitForFunction((tick) => window.lastFrame?.tick === tick + 1, selected.settings.values.tick);
  // One full debounce interval without edits must not create a new recovery.
  await second.waitForTimeout(1100);
  await awaitText(status(second), new RegExp("Saved · revision " + revision + "$"));
  const afterStep = await (await context.request.get(detail)).text();
  assert(!afterStep.includes("Newest autosave"));
  checks.push("reopen-exact-case-and-playback-does-not-autosave");

  // Both tabs have the same generation. A real autosave in the first tab
  // advances it, and must not allow the second tab's save to overwrite it.
  const noteBox = note(page);
  if (!(await noteBox.isVisible())) await notes(page).click();
  await noteBox.fill("Interruption test: keep this recoverable");
  await awaitText(status(page), /recovery saved/);
  if (!(await note(second).isVisible())) await notes(second).click();
  await note(second).fill("Second tab draft");
  await save(second);
  await awaitText(status(second), /Write blocked/);
  await second.getByText("Project changed. Reopen it before saving.", { exact: true }).waitFor();
  await second.getByRole("link", { name: "Reload saved version (discard this tab’s draft)", exact: true }).click();
  await awaitText(status(second), /Recovery available/);
  assert.equal(await name(second).inputValue(), "Native wall notebook");
  checks.push("two-tab-conflict-truthful-refresh");

  const review = await context.newPage();
  pages.push(review);
  await review.goto(open("/studio/projects"));
  await review.getByRole("link", { name: "Recover", exact: true }).press("Enter");
  await review.getByRole("heading", { name: "Interrupted drafts", exact: true }).waitFor();
  const reviewDraft = review.getByRole("link", { name: "Review Native wall notebook", exact: true });
  assert.equal(await reviewDraft.count(), 1, "The accessible link name must say Review, not Open");
  assert.equal((await reviewDraft.textContent()).trim(), "Review");
  await reviewDraft.focus();
  await review.keyboard.press("Enter");
  await review.waitForURL(detail);
  await review.getByRole("heading", { name: "Compare before recovering" }).waitFor();
  checks.push("recover-list-label-and-keyboard-activation");
  await review.getByText("Manual checkpoint", { exact: true }).first().waitFor();
  await review.getByText("Interruption test: keep this recoverable", { exact: true }).waitFor();
  await captureMatrix(review, "recovery");
  await review.locator('form:has(input[value="autosave"]) input[name="name"]').fill("Recovered separately");
  await review.getByRole("button", { name: "Recover as copy", exact: true }).click();
  await review.getByRole("heading", { name: "Recovered separately" }).waitFor();
  assert.notEqual(review.url(), detail);
  await review.getByText("Interruption test: keep this recoverable", { exact: true }).waitFor();
  const original = await (await context.request.get(detail)).text();
  assert(original.includes("Manual checkpoint") && original.includes("Newest autosave"));
  checks.push("recover-independent-id-original-intact");

  await review.getByRole("link", { name: "Open saved project", exact: true }).click();
  await awaitText(status(review), /Saved · revision 1/);
  const recoveredBench = review.url();
  await tools(review).click();
  await review.getByRole("textbox", { name: "Copy name", exact: true }).fill("Saved as separate");
  await review.getByRole("button", { name: "Save As", exact: true }).click();
  await review.waitForURL((url) => url.href !== recoveredBench && benchRoute.test(url.pathname));
  assert.equal(await name(review).inputValue(), "Saved as separate");
  checks.push("save-as-independent-id");

  await tools(review).click();
  await review.getByRole("link", { name: "Saved versions and export", exact: true }).click();
  const completedDownload = review.waitForEvent("download");
  await review.getByRole("link", { name: "Export saved JSON", exact: true }).click();
  const download = await completedDownload;
  const bytes = await readFile(await download.path());
  assert.equal(JSON.parse(bytes).format, "chronos-project");
  await review.goto(open("/studio/projects"));
  const input = review.locator('input[type="file"]');
  const projectName = review.getByRole("textbox", { name: "Project name", exact: true });
  await projectName.fill("Imported from the portable file");
  await input.setInputFiles({ name: download.suggestedFilename(), mimeType: "application/json", buffer: bytes });
  await review.getByRole("button", { name: "Import copy", exact: true }).click();
  await review.getByRole("heading", { name: "Imported from the portable file", exact: true }).waitFor();

  await review.goto(open("/studio/projects"));
  await projectName.fill("Unsupported file");
  await input.setInputFiles({
    name: "future-version.chronos.json",
    mimeType: "application/json",
    buffer: Buffer.from(JSON.stringify({ ...JSON.parse(bytes), version: 999 })),
  });
  await review.getByRole("button", { name: "Import copy", exact: true }).click();
  await review.getByRole("alert").filter({ hasText: "version" }).waitFor();
  await review.getByRole("link", { name: "Open Imported from the portable file", exact: true }).waitFor();
  checks.push("browser-export-browser-import-unsupported-keeps-work");

  await review.goto(open("/studio/projects"));
  const list = review.getByRole("heading", { name: "Recent saves", exact: true });
  await list.waitFor();
  const openSaved = review.getByRole("link", { name: "Open Saved as separate", exact: true });
  assert.equal((await openSaved.textContent()).trim(), "Open");
  await openSaved.press("Enter");
  await awaitText(status(review), /Saved · revision 1/);
  checks.push("recent-saves-and-open");
  assert.deepEqual(errors, []);
  console.log(JSON.stringify({ passed: checks }));
} finally {
  await Promise.all(pages.map((tab) => tab.close()));
  await browser.close();
}
