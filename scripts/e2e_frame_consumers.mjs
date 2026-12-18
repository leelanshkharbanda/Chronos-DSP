// Use the same Playwright installation and local endpoint as e2e_studio.mjs.
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { chromium } = require("playwright");
const url = new URL(process.argv[2] || "http://localhost:4001/");
url.searchParams.set("seed", "1");

const browser = await chromium.launch();
try {
  for (const view of ["top_down", "three_d"]) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, acceptDownloads: true });
    const errors = [];
    page.on("pageerror", (error) => errors.push(error));
    page.setDefaultTimeout(8000);
    const click = (selector) => page.locator(selector).first().click();
    const samples = () => page.evaluate(() => window.__chronosWalkState.samples);
    const reportReady = () => page.waitForFunction(() => {
      const f = window.lastFrame;
      return f?.frame_revision != null && window.__chronosCoverageState?.frameRevision === f.frame_revision;
    });

    try {
      await page.goto(url.href);
      await page.getByRole("button", { name: "Pause", exact: true }).click();
      await click('button[phx-click="scenario"][phx-value-id="open_field"]');
      await page.waitForFunction(() => window.lastFrame?.tick === 0 && window.lastFrame.walls.length === 0);
      if (view === "top_down") await click('button[phx-click="view_mode"][phx-value-mode="top_down"]');
      await reportReady();
      await click('#walk-test [data-walk-action="toggle"]');
      await click('button[phx-click="step"]');
      await page.waitForFunction(() => window.__chronosWalkState?.samples.at(-1)?.tick === 1);
      await reportReady();
      await click('button[phx-click="pin_baseline"]');
      await page.evaluate(() => {
        const createObjectURL = URL.createObjectURL;
        URL.createObjectURL = (blob) => {
          if (blob.type.startsWith("text/markdown")) {
            blob.text().then((text) => { window.__testReport = text; });
          }
          return createObjectURL.call(URL, blob);
        };
        window.addEventListener("chronos:frame", () => window.exportRfReport(), { once: true });
      });
      const before = await samples();
      await click('[data-rail-tab="scene"]');
      await click('button[phx-click="add_wall"]');
      await page.waitForFunction(() => window.__testReport && window.lastFrame?.walls.length === 1);
      assert.equal(await page.evaluate(() => window.lastFrame.tick), 1);
      assert.deepEqual(await samples(), before, `${view}: wall edit adds no duration or observation`);
      assert.ok(!await page.evaluate(() => window.__testReport.includes("Spatial Coverage vs Baseline")));

      await reportReady();
      await page.evaluate(() => window.exportRfReport());
      await page.waitForFunction(() => window.__testReport.includes("Spatial Coverage vs Baseline"));

      await click('[data-rail-tab="controls"]');
      await page.locator("details:has(#link-budget) > summary").click();
      await page.locator("#link-budget").selectOption("physical");
      await page.waitForFunction(() => window.lastFrame?.metrics?.link_budget_mode === "physical");
      assert.deepEqual(await samples(), before, `${view}: unit change adds no paused observation`);

      await click('button[phx-click="step"]');
      await page.waitForFunction(() => window.__chronosWalkState?.samples.at(-1)?.tick === 2);
      const stepped = await samples();
      assert.deepEqual(stepped.map((sample) => sample.tick), [1, 2]);
      assert.notEqual(stepped[1].segment, stepped[0].segment);
      assert.equal(stepped[1].rssi_unit, "dB");

      await click('button[phx-click="reset"]');
      await page.waitForFunction(() => window.lastFrame?.tick === 0);
      assert.deepEqual(await samples(), stepped);
      await click('button[phx-click="step"]');
      await page.waitForFunction(() => window.__chronosWalkState?.samples.length === 3);
      const restarted = await samples();
      assert.deepEqual(restarted.map((sample) => sample.tick), [1, 2, 1]);
      assert.notEqual(restarted[2].segment, restarted[1].segment);
      assert.ok(restarted[2].dist_m - restarted[1].dist_m < 0.004, "reset adds no position-jump distance");
      assert.deepEqual(errors, []);
      console.log(`PASS ${view}: elapsed walk samples and coverage revision match the selected frame`);
    } finally {
      await page.close();
    }
  }
} finally {
  await browser.close();
}
