import { strict as assert } from "node:assert";
import { launchChromium } from "./browser_playwright.mjs";

const base = process.argv[2] || "http://localhost:14406";
const browser = await launchChromium();
const compare = "#wall-lab-compare";
const title = "#bench-comparison-title";

async function focusPosition(page, selector) {
  await page.waitForFunction((expected) => document.activeElement?.matches(expected), selector);
  return page.evaluate(() => {
    const focused = document.activeElement;
    const box = focused.getBoundingClientRect();
    const toolbar = document.querySelector(".measurement-shell > .topbar") || document.querySelector(".topbar");
    const top = Math.max(0, toolbar?.getBoundingClientRect().bottom ?? 0);
    const bottom = window.innerHeight;
    const x = box.left + box.width / 2;
    const hit = [box.top + 1, box.top + box.height / 2, box.bottom - 1]
      .every((y) => focused.contains(document.elementFromPoint(x, y)));
    return { top, bottom, targetTop: box.top, targetBottom: box.bottom, hit, scrollY };
  });
}

async function expectUnobscuredFocus(page, selector, transition) {
  const position = await focusPosition(page, selector);
  assert(position.targetTop >= position.top && position.targetBottom <= position.bottom && position.hit,
    `${transition}: focused ${selector} must be visibly inside the viewport and below the toolbar: ${JSON.stringify(position)}`);
  return position;
}

async function tabTo(page, selector, key) {
  for (let attempt = 0; attempt < 60; attempt++) {
    if (await page.evaluate((target) => document.activeElement?.matches(target), selector)) return;
    await page.keyboard.press(key);
  }
  assert.fail(`Could not reach ${selector} with ${key}`);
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
      assert((await expectUnobscuredFocus(page, compare, "Before opening")).scrollY > 100);

      await page.keyboard.press("Enter");
      try {
        const opened = await expectUnobscuredFocus(page, title, "Open comparison");
        console.log(`${colorScheme} opened: y=${opened.targetTop.toFixed(1)} to ${opened.targetBottom.toFixed(1)} in viewport ${opened.bottom}`);
      } catch (error) {
        failures.push(colorScheme + ": " + error.message);
      }

      await page.keyboard.press("Tab");
      await page.waitForFunction(() => document.activeElement?.id === "bench-close-compare");
      await page.keyboard.press("Enter");
      try {
        const returned = await expectUnobscuredFocus(page, compare, "Back to bench");
        console.log(`${colorScheme} returned: y=${returned.targetTop.toFixed(1)} to ${returned.targetBottom.toFixed(1)} in viewport ${returned.bottom}`);
      } catch (error) {
        failures.push(colorScheme + ": " + error.message);
      }

      if (!failures.length) {
        await page.keyboard.press("Enter");
        await expectUnobscuredFocus(page, title, "Reopen comparison");
        await page.getByRole("button", { name: "Open pinned frame" }).press("Enter");
        await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame?.walls.length === 0);
        await expectUnobscuredFocus(page, "#bench-open-compare", "Return to pinned frame");
        await page.keyboard.press("Enter");
        await expectUnobscuredFocus(page, title, "Compare from pinned frame");
        await page.getByRole("button", { name: "Open active frame" }).press("Enter");
        await page.waitForFunction(() => window.lastFrame?.tick === 7 && window.lastFrame?.walls.length === 1);
        await expectUnobscuredFocus(page, compare, "Return to active frame");

        // Compact CSS viewport regression; real browser zoom is a separate check.
        await tabTo(page, "[data-bench-wave-table]", "Tab");
        await page.keyboard.press("Enter");
        await page.locator("#bench-wave-numerical tbody tr").first().waitFor();
        const step = '#bench-transport button[phx-click="step"]';
        await tabTo(page, step, "Shift+Tab");
        const stepFocus = await expectUnobscuredFocus(page, step, "Return from numerical waveform to Step");
        await page.waitForFunction(() => window.lastFrame?.tick === 7);
        await page.keyboard.press("Enter");
        await page.waitForFunction(() => window.lastFrame?.tick === 8);
        console.log(`${colorScheme} Step: y=${stepFocus.targetTop.toFixed(1)} to ${stepFocus.targetBottom.toFixed(1)} in viewport ${stepFocus.bottom}; tick 7→8`);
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
    const prior = await focusPosition(page, compare);
    await page.keyboard.press("Enter");
    assert.equal((await expectUnobscuredFocus(page, title, "Wide comparison")).scrollY, prior.scrollY);
    await page.keyboard.press("Tab");
    await page.keyboard.press("Enter");
    assert.equal((await expectUnobscuredFocus(page, compare, "Wide return")).scrollY, prior.scrollY);
    const returned = await camera(page);
    for (const key of ["position", "target"]) {
      assert(returned[key].every((value, index) => Math.abs(value - original[key][index]) < 1e-6),
        `Back leaves the 3D camera ${key} in place`);
    }
  } finally {
    await wide.close();
  }
  console.log("PASS: keyboard comparison opens and returns to unobscured focus after scrolling in both themes; compact waveform returns to visible Step (tick 7→8); wide bench stays put and camera is unchanged.");
} finally {
  await browser.close();
}
