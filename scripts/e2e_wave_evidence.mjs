import {strict as assert} from "node:assert";
import {readFile} from "node:fs/promises";
import {launchChromium} from "./browser_playwright.mjs";

const base = process.argv[2] || "http://localhost:14406";
const browser = await launchChromium();
const context = await browser.newContext({viewport: {width: 1280, height: 800}, reducedMotion: "reduce", acceptDownloads: true});
await context.addInitScript(() => {
  const original = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function (type, ...args) {
    return /webgl/i.test(type) ? null : original.call(this, type, ...args);
  };
});
const page = await context.newPage();
page.setDefaultTimeout(7500);
const errors = [];
page.on("pageerror", (error) => errors.push(error.message));
const currentPlot = () => page.evaluate(() => window.echarts.getInstanceByDom(document.getElementById("chart-waveform")).getOption().series[0].data);
try {
  await page.goto(base + "/studio/labs/one-wall");
  await page.waitForFunction(() => window.lastFrame?.tick === 7);
  const pin = await page.evaluate(() => window.lastFrame.dsp.waveform[0]);
  await page.locator(".bench-plot-options summary").press("Enter");
  await page.getByRole("tab", {name:"Waveform", exact: true}).press("ArrowRight");
  assert.equal(await page.getByRole("tab", {name:"Spectrum", exact: true}).getAttribute("aria-selected"), "true");
  await page.getByRole("tab", {name:"Spectrum", exact: true}).press("ArrowLeft");
  assert.equal(await page.getByRole("tab", {name:"Waveform", exact: true}).getAttribute("aria-selected"), "true");
  assert.equal(await page.getByRole("tab", {name:"Spectrum", exact: true}).getAttribute("tabindex"), "-1");
  assert(await page.getByRole("tabpanel", {name: "Waveform", exact: true}).isVisible());
  await page.locator(".bench-plot-options summary").press("Enter");
  await page.waitForFunction(() => window.echarts.getInstanceByDom(document.getElementById("chart-waveform"))?.getOption().series[0].data.length > 0);
  const original = await currentPlot();
  assert.equal(original[0][1], pin);
  const splitter = page.getByRole("separator", {name: "Resize evidence dock"});
  await splitter.press("Enter");
  assert.equal(await splitter.getAttribute("aria-valuenow"), "0");
  assert(!await page.locator("#evidence-dock").isVisible());
  await splitter.press("Enter");
  assert(await page.locator("#evidence-dock").isVisible());
  const priorSize = Number(await splitter.getAttribute("aria-valuenow"));
  await splitter.press("ArrowUp");
  assert(Number(await splitter.getAttribute("aria-valuenow")) > priorSize);
  await page.getByRole("button", {name:"Freeze waveform", exact: true}).press("Enter");
  await page.waitForFunction(() => document.querySelector("[data-bench-wave-controls]").dataset.waveState === "frozen");
  await splitter.press("Home");
  await page.locator("#bench-transport [phx-click=step]").press("Enter");
  await page.waitForFunction(() => window.lastFrame?.tick === 8);
  assert.equal(await splitter.getAttribute("aria-valuetext"), "Collapsed");
  await splitter.press("Enter");
  assert.deepEqual(await currentPlot(), original);
  assert.match(await page.locator("[data-bench-wave-status]").innerText(), /Frozen waveform.*rx1.*tick 7/);

  await page.locator("#bench-wave-cursor").press("End");
  assert.match(await page.locator("[data-bench-wave-value]").innerText(), /\[127\]/);
  await page.getByRole("button",{name:"Waveform table"}).press("Enter");
  const row = page.locator("#bench-wave-numerical tbody tr").last();
  assert.deepEqual(await row.locator("td").allInnerTexts(), ["127", original.at(-1)[1].toFixed(6), "—"]);
  const download = page.waitForEvent("download");
  await page.getByRole("button",{name:"Export waveform CSV"}).press("Enter");
  const report = await download;
  assert.equal(report.suggestedFilename(),"chronos-waveform-tick-7.csv");
  assert.match(await readFile(await report.path(), "utf8"), /7,\d+,"""rx1""",0,.*renderer_amplitude/);

  await context.setOffline(true);
  assert.match(await page.locator("[data-bench-wave-status]").innerText(), /Frozen waveform.*tick 7/);
  await page.getByRole("button",{name:"Unfreeze waveform", exact: true}).press("Enter");
  await page.waitForFunction(() => document.querySelector("[data-bench-wave-controls]").dataset.waveState === "stale");
  assert.equal(await page.locator("#bench-wave-numerical tbody tr").count(), 0);
  assert(await page.getByRole("button",{name:"Export waveform CSV"}).isDisabled());
  assert.deepEqual(errors, []);
  console.log("PASS: keyboard plot selection and dock resize, exact I samples held through collapse/reopen, Step and disconnect, accessible table/cursor, frozen CSV, stale state without old export");
} finally {
  await browser.close();
}
