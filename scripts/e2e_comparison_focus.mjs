import { strict as assert } from "node:assert";
import { launchChromium } from "./browser_playwright.mjs";

const base = process.argv[2] || "http://localhost:14406";
const browser = await launchChromium();
const compare = "#wall-lab-compare";
const titleId = "bench-comparison-title";

async function focusPosition(page, id) {
  await page.waitForFunction((expected) => document.activeElement?.id === expected, id);
  return page.evaluate(() => {
    const focused = document.activeElement;
    const box = focused.getBoundingClientRect();
    const toolbar = document.querySelector(".measurement-shell > .topbar") || document.querySelector(".topbar");
    const top = Math.max(0, toolbar?.getBoundingClientRect().bottom ?? 0);
    const bottom = window.innerHeight;
    const hit = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2);
    return { top, bottom, targetTop: box.top, targetBottom: box.bottom, hit: focused.contains(hit), scrollY };
  });
}

async function expectUnobscuredFocus(page, id, transition) {
  const position = await focusPosition(page, id);
  assert(position.targetTop >= position.top && position.targetBottom <= position.bottom && position.hit,
    `${transition}: focused ${id} must be visibly inside the viewport and below the toolbar: ${JSON.stringify(position)}`);
  return position;
}

async function camera(page) {
  return page.locator("#sim-3d").evaluate((stage) => {
    const view = {};
    stage.dispatchEvent(new CustomEvent("chronos:bench-view-capture", { detail: view }));
    return view.three;
  });
}

try {
  const failures = [];
  for (const colorScheme of ["light", "dark"]) {
    const context = await browser.newContext({ viewport: { width: 690, height: 418 }, colorScheme, reducedMotion: "reduce" });
    try {
      const page = await context.newPage();
      await page.goto(base + "/studio/labs/one-wall");
      await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame.metrics.radio.engine === "native");
      await page.locator("#wall-lab-pin").press("Enter");
      await page.waitForFunction(() => document.activeElement?.id === "wall-lab-add");
      await page.keyboard.press("Enter");
      await page.waitForFunction(() => window.lastFrame?.walls.length === 1);
      await page.locator(compare).evaluate((element) => {
        element.focus({ preventScroll: true });
        window.scrollBy(0, element.getBoundingClientRect().top - Math.round(innerHeight / 2));
      });
      assert((await expectUnobscuredFocus(page, "wall-lab-compare", "Before opening")).scrollY > 100);

      await page.keyboard.press("Enter");
      try {
        const opened = await expectUnobscuredFocus(page, titleId, "Open comparison");
        console.log(`${colorScheme} opened: y=${opened.targetTop.toFixed(1)} to ${opened.targetBottom.toFixed(1)} in viewport ${opened.bottom}`);
      } catch (error) {
        failures.push(colorScheme + ": " + error.message);
      }

      await page.keyboard.press("Tab");
      await page.waitForFunction(() => document.activeElement?.id === "bench-close-compare");
      await page.keyboard.press("Enter");
      try {
        const returned = await expectUnobscuredFocus(page, "wall-lab-compare", "Back to bench");
        console.log(`${colorScheme} returned: y=${returned.targetTop.toFixed(1)} to ${returned.targetBottom.toFixed(1)} in viewport ${returned.bottom}`);
      } catch (error) {
        failures.push(colorScheme + ": " + error.message);
      }

      if (!failures.length) {
        await page.keyboard.press("Enter");
        await expectUnobscuredFocus(page, titleId, "Reopen comparison");
        await page.getByRole("button", { name: "Open pinned frame" }).press("Enter");
        await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame?.walls.length === 0);
        await expectUnobscuredFocus(page, "bench-open-compare", "Return to pinned frame");
        await page.keyboard.press("Enter");
        await expectUnobscuredFocus(page, titleId, "Compare from pinned frame");
        await page.getByRole("button", { name: "Open active frame" }).press("Enter");
        await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame?.walls.length === 1);
        await expectUnobscuredFocus(page, "wall-lab-compare", "Return to active frame");
      }
    } finally {
      await context.close();
    }
  }
  assert.deepEqual(failures, [], failures.join("\n"));

  const wide = await browser.newContext({ viewport: { width: 1600, height: 1000 }, reducedMotion: "reduce" });
  try {
    const page = await wide.newPage();
    await page.goto(base + "/studio/labs/one-wall");
    await page.waitForFunction(() => window.lastFrame?.tick === 7);
    await page.locator("#sim-3d canvas[data-engine]").waitFor({ state: "visible" });
    await page.locator("#wall-lab-pin").press("Enter");
    await page.locator("#wall-lab-add").press("Enter");
    await page.waitForFunction(() => window.lastFrame?.walls.length === 1);
    await page.locator("#sim-3d").press("3");
    await page.locator(compare).focus();
    const original = await camera(page);
    assert(original?.position.length === 3, "Capture camera from the actual 3D renderer");
    const prior = await focusPosition(page, "wall-lab-compare");
    await page.keyboard.press("Enter");
    assert.equal((await expectUnobscuredFocus(page, titleId, "Wide comparison")).scrollY, prior.scrollY);
    await page.keyboard.press("Tab");
    await page.keyboard.press("Enter");
    assert.equal((await expectUnobscuredFocus(page, "wall-lab-compare", "Wide return")).scrollY, prior.scrollY);
    const returned = await camera(page);
    for (const key of ["position", "target"]) {
      assert(returned[key].every((value, index) => Math.abs(value - original[key][index]) < 1e-6),
        `Back leaves the 3D camera ${key} in place`);
    }
  } finally {
    await wide.close();
  }
  console.log("PASS: keyboard comparison opens and returns to unobscured focus after scrolling in both themes; wide bench stays put and camera is unchanged.");
} finally {
  await browser.close();
}
