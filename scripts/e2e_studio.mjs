#!/usr/bin/env node
// Studio prove-it-works E2E suite (v0.6): drives the real LiveView dashboard
// through every scenario, chrome feature, and viewport size, and fails on any
// console error or page exception.
//
// Usage:
//   Bootstrap the pinned browser once (see qa/browser/README.md).
//   node scripts/e2e_studio.mjs                       # http://127.0.0.1:4000/ no screenshots
//   node scripts/e2e_studio.mjs http://localhost:4001 /tmp/shots   # custom URL + screenshots
//
// Defaults: http://127.0.0.1:4000/ and no screenshot directory (null). The dev
// server is `mix phx.server` on :4000; the test endpoint is `MIX_ENV=test mix
// phx.server` on :4001 (use `localhost` there: the test endpoint's check_origin
// allows the localhost origin, while a 127.0.0.1 Origin is rejected on the
// LiveView websocket).
//
// Exits 0 only when every assertion passed and zero console/page errors were
// captured; otherwise exits 1 and prints the failure list. A crisp JSON
// summary (passed assertions + captured errors) is printed either way.

import { mkdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { launchChromium } from "./browser_playwright.mjs";

const URL_ARG = process.argv[2] || "http://127.0.0.1:4000/";
const OUT_DIR = process.argv[3] || null;

const SCENARIOS = [
  { id: "orbit", name: "Orbit + corner walls" },
  { id: "open_field", name: "Open field" },
  { id: "statistical_tdl", name: "Statistical TDL (Indoor A)" },
  { id: "corridor", name: "L-corridor" },
  { id: "office_glass", name: "Glass partition" }
];

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Assertion ledger: every check is recorded with a stable key, a pass flag,
// and a human/detail string. Failures accumulate rather than throw so the
// JSON summary always prints and one bad area cannot hide the others.
const results = [];
const errors = [];

function check(key, ok, detail) {
  results.push({ key, pass: Boolean(ok), detail: String(detail ?? "") });
  return Boolean(ok);
}

// Poll `fn` until it returns truthy or the deadline passes. fn may be an async
// page evaluation; exceptions are treated as "not yet".
async function waitFor(fn, timeoutMs = 15000, stepMs = 250) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const value = await fn();
      if (value) return value;
    } catch {
      /* keep polling */
    }
    await sleep(stepMs);
  }
  return null;
}

function attachErrorCapture(page) {
  page.on("console", (msg) => {
    if (msg.type() === "error") errors.push({ kind: "console.error", text: msg.text() });
  });
  page.on("pageerror", (err) => errors.push({ kind: "pageerror", text: String(err) }));
}

async function assertNoHorizontalOverflow(page, key, label) {
  const dims = await page.evaluate(() => ({
    scrollWidth: document.documentElement.scrollWidth,
    innerWidth: window.innerWidth
  }));
  const ok = dims.scrollWidth <= dims.innerWidth + 2;
  return check(key, ok, `${label}: scrollWidth=${dims.scrollWidth} innerWidth=${dims.innerWidth}`);
}

// Click a scenario button by its stable `phx-click`/`phx-value-id` pair
// (Playwright click fires the real LiveView event), falling back to visible
// text. Returns true when a button was found and clicked.
async function clickScenarioById(page, id, name) {
  const byId = page.locator(`button[phx-click="scenario"][phx-value-id="${id}"]`);
  if ((await byId.count()) > 0) {
    await byId.first().click();
    return true;
  }
  const byText = page.getByRole("button", { name, exact: true });
  if ((await byText.count()) > 0) {
    await byText.first().click();
    return true;
  }
  return false;
}

// Wait until the server reports scenario `id` active: the segmented button
// carries `is-active`/`aria-pressed` and the scene header names the scenario.
async function waitForScenario(page, id, name) {
  return waitFor(
    () =>
      page.evaluate(
        ([sid, sname]) => {
          const btn = document.querySelector(
            `button[phx-click="scenario"][phx-value-id="${sid}"]`
          );
          const activeByAttr =
            !!btn &&
            (btn.classList.contains("is-active") ||
              btn.getAttribute("aria-pressed") === "true");
          const header = document.querySelector(".scene-panel .panel-head p");
          const activeByName = !!header && header.textContent.includes(sname);
          return activeByAttr || activeByName;
        },
        [id, name]
      ),
    15000
  );
}

// 3D WebGL canvas: must exist at a meaningful size and have rendered non-blank
// pixels. Headless WebGL commonly reports a 0-byte readback for a preserved
// drawing buffer that was never presented, so a screenshot comparison is the
// robust non-blank check; WebGL `readPixels` is still attempted. Falls back
// gracefully (skipped pixel check) when the stage fell back to Canvas 2D.
async function checkThreeCanvas(page) {
  const stage = await page.evaluate(() => {
    const el = document.getElementById("sim-3d");
    if (!el) return { exists: false };
    const spans = [...el.querySelectorAll("span")].map((s) => s.textContent || "");
    return {
      exists: true,
      hidden: el.hidden,
      note:
        (document.getElementById("stage-renderer-status")?.textContent || "").trim() ||
        (el.querySelector(".scene-3d-loading")?.textContent || "").trim() ||
        spans.join(" ").trim()
    };
  });
  if (!stage.exists) return check("webgl.canvas", false, "#sim-3d stage missing");

  const canvasInfo = await waitFor(
    () =>
      page.evaluate(() => {
        const el = document.getElementById("sim-3d");
        const canvas = el && el.querySelector("canvas");
        if (!el || !canvas) return null;
        const rect = canvas.getBoundingClientRect();
        return {
          width: rect.width,
          height: rect.height,
          drawingBufferWidth: canvas.width,
          drawingBufferHeight: canvas.height,
          hidden: el.hidden
        };
      }),
    20000
  );
  if (!canvasInfo) {
    // No WebGL canvas: acceptable only when the stage explicitly fell back.
    const note = await page.locator("#stage-renderer-status").textContent();
    const fallback = note?.includes("top-down view");
    return check(
      "webgl.canvas",
      fallback,
      fallback ? `fallback to Canvas 2D (${note})` : `no 3D canvas and no fallback note (${stage.note || "empty"})`
    );
  }

  const sizeOk = canvasInfo.width > 400 && canvasInfo.height > 200;
  if (!check("webgl.canvas", sizeOk, `3D canvas ${canvasInfo.width}x${canvasInfo.height}`)) {
    return false;
  }

  // Pixel check. Try readPixels on the live WebGL context; on failure (the
  // common headless preserveDrawingBuffer readback), compare two screenshot
  // hashes of the stage taken ~400ms apart while the sim is running: a live
  // animated scene changes between frames, a blank/stuck one does not.
  let pixelDetail = "skipped (3D fell back to Canvas 2D)";
  let pixelOk = true;
  if (!canvasInfo.fallback) {
    const live = await waitFor(
      () =>
        page.evaluate(() => {
          const el = document.getElementById("sim-3d");
          const canvas = el && el.querySelector("canvas");
          if (!el || !canvas) return null;
          const rect = canvas.getBoundingClientRect();
          if (rect.width < 8 || rect.height < 8) return null;
          try {
            const gl =
              canvas.getContext("webgl2", { preserveDrawingBuffer: true }) ||
              canvas.getContext("webgl", { preserveDrawingBuffer: true });
            if (!gl) return null;
            const w = canvas.width;
            const h = canvas.height;
            if (!w || !h) return null;
            const buf = new Uint8Array(4 * 16);
            gl.readPixels(0, 0, 16, 1, gl.RGBA, gl.UNSIGNED_BYTE, buf);
            let sum = 0;
            for (let i = 0; i < buf.length; i += 1) sum += buf[i];
            return sum > 0 ? "readPixels" : null;
          } catch {
            return null;
          }
        }),
      3000,
      200
    );
    if (live) {
      pixelDetail = "readPixels non-blank";
    } else {
      // Screenshot hash comparison needs the running scene (tick advancing).
      const shot = () =>
        page.locator("#sim-3d canvas").first().screenshot({ timeout: 20000 });
      try {
        const a = await shot();
        await sleep(400);
        const b = await shot();
        const changed = Buffer.compare(a, b) !== 0;
        pixelOk = changed;
        pixelDetail = changed
          ? "screenshot changed between frames (live render)"
          : "screenshot identical across frames (appears blank/stuck)";
      } catch (err) {
        pixelDetail = `pixel check errored: ${String(err)}`;
        pixelOk = false;
      }
    }
  }
  return check("webgl.pixels", pixelOk, pixelDetail);
}

async function selectRailTabAndHold(page, tab) {
  const btn = page.locator(`button[data-rail-tab="${tab}"]`);
  await btn.scrollIntoViewIfNeeded();
  await btn.click();
  // 600ms ≈ 6 LiveView ticks at 100ms: the tab must stay active across ticks.
  await sleep(600);
  const state = await page.evaluate((t) => {
    const activeBtn = document.querySelector(`button[data-rail-tab="${t}"]`);
    const pageEl = document.querySelector(`[data-rail-page="${t}"]`);
    return {
      active:
        document.documentElement.dataset.railTab === t ||
        (!!activeBtn && activeBtn.classList.contains("is-active")),
      pageVisible: !!pageEl && !pageEl.hidden,
      htmlActive: document.documentElement.dataset.railTab === t,
      errorBanner: !!document.querySelector(".banner-error")
    };
  }, tab);
  const ok = state.active && state.pageVisible;
  return check(`rail.${tab}`, ok, `active=${state.active} pageVisible=${state.pageVisible}`);
}

async function selectTelemetryTab(page, tab) {
  const btn = page.locator(`button[data-telemetry-tab="${tab}"]`);
  await btn.scrollIntoViewIfNeeded();
  await btn.click();
  await waitFor(
    () =>
      page.evaluate((t) => {
        const el = document.getElementById("dsp-charts");
        const b = document.querySelector(`button[data-telemetry-tab="${t}"]`);
        return (
          !!el &&
          el.dataset.telemetryMode === t &&
          !!b &&
          (b.classList.contains("is-active") ||
            b.getAttribute("aria-selected") === "true")
        );
      }, tab),
    8000
  );
  const modeOk = await page.evaluate(
    (t) => document.getElementById("dsp-charts")?.dataset.telemetryMode === t,
    tab
  );
  return check(`telemetry.tab.${tab}`, modeOk, `data-telemetry-mode=${modeOk ? tab : "(unchanged)"}`);
}

async function measureVisibleCharts(page, keyPrefix) {
  const charts = await page.evaluate(() => {
    const out = {};
    document.querySelectorAll(".chart-card").forEach((card) => {
      const name = card.getAttribute("data-chart");
      const canvas = card.querySelector(".chart canvas");
      const rect = canvas ? canvas.getBoundingClientRect() : null;
      const style = getComputedStyle(card);
      out[name] = {
        display: style.display,
        width: rect ? rect.width : 0,
        height: rect ? rect.height : 0
      };
    });
    return out;
  });
  let allOk = true;
  const details = [];
  for (const [name, info] of Object.entries(charts)) {
    const visible = info.display !== "none" && info.width > 0 && info.height > 0;
    if (visible) {
      details.push(`${name}:${Math.round(info.width)}x${Math.round(info.height)}`);
      if (!(info.width > 0)) allOk = false;
    } else if (info.display !== "none") {
      // Rendered in the tab but zero-sized: a real failure.
      details.push(`${name}:0x${Math.round(info.height)}`);
      allOk = false;
    }
  }
  return check(
    keyPrefix,
    allOk,
    details.length ? details.join(" ") : "no visible chart canvases measured"
  );
}

async function checkBadges(page) {
  const badges = await waitFor(
    () =>
      page.evaluate(() => {
        const c = document.querySelector('[data-chart-badge="constellation"]')?.textContent || "";
        const p = document.querySelector('[data-chart-badge="pdp"]')?.textContent || "";
        return c.includes("EVM") && p.includes("στ") ? { constellation: c, pdp: p } : null;
      }),
    15000
  );
  const ok = !!badges;
  check("telemetry.badge.evm", ok && badges.constellation.includes("EVM"), badges?.constellation || "(not updated)");
  check("telemetry.badge.str", ok && badges.pdp.includes("στ"), badges?.pdp || "(not updated)");
  return ok;
}

async function checkFreezeExpand(page) {
  const freezeBtn = page.locator("button[data-telemetry-freeze]");
  await freezeBtn.scrollIntoViewIfNeeded();
  await freezeBtn.click();
  await sleep(300);
  const frozen = await page.evaluate(() => {
    const b = document.querySelector("button[data-telemetry-freeze]");
    return (
      !!b &&
      (b.getAttribute("aria-pressed") === "true" ||
        b.classList.contains("is-active") ||
        /unfreeze/i.test(b.textContent || ""))
    );
  });
  check("telemetry.freeze", frozen, `freeze button state after click: ${frozen ? "frozen" : "unchanged"}`);

  await freezeBtn.click();
  await sleep(300);
  const unfrozen = await page.evaluate(() => {
    const b = document.querySelector("button[data-telemetry-freeze]");
    return (
      !!b &&
      (b.getAttribute("aria-pressed") === "false" || /freeze/i.test(b.textContent || ""))
    );
  });
  check("telemetry.unfreeze", unfrozen, `freeze button state after second click: ${unfrozen ? "live" : "still frozen"}`);

  const expandBtn = page.locator("button[data-telemetry-expand]");
  await expandBtn.scrollIntoViewIfNeeded();
  await expandBtn.click();
  await sleep(300);
  const expanded = await page.evaluate(() => {
    const b = document.querySelector("button[data-telemetry-expand]");
    return (
      document.documentElement.getAttribute("data-dock") === "expanded" ||
      (!!b && (b.getAttribute("aria-pressed") === "true" || /compact/i.test(b.textContent || "")))
    );
  });
  check("telemetry.expand", expanded, `expanded=${expanded}`);

  // Restore compact so the remaining checks run in the default dock layout.
  await expandBtn.click();
  await sleep(300);
  const compact = await page.evaluate(
    () => document.documentElement.getAttribute("data-dock") !== "expanded"
  );
  check("telemetry.compact", compact, `compact=${compact}`);
}

async function checkCommandPalette(page) {
  // Open with Cmd+K (meta). Fall back to the topbar button if the key chord
  // does not reach the page (headless focus quirks).
  const open = await waitFor(
    () => page.evaluate(() => !!document.querySelector("dialog#cmdk")),
    3000,
    200
  );
  await page.keyboard.press("Meta+k").catch(() => {});
  let dialogOpen = await waitFor(
    () => page.evaluate(() => document.querySelector("dialog#cmdk")?.open === true),
    3000,
    200
  );
  if (!dialogOpen) {
    const btn = page.locator('button[data-action="command-palette"]');
    if ((await btn.count()) > 0) await btn.click();
    dialogOpen = await waitFor(
      () => page.evaluate(() => document.querySelector("dialog#cmdk")?.open === true),
      3000,
      200
    );
  }
  if (!check("palette.open", dialogOpen, `⌘K opened command palette: ${!!dialogOpen}`) || !open) {
    // `open` is only a soft probe of whether the dialog was pre-built; the
    // assertion above is what counts. Continue to the filter check regardless.
  }

  const input = page.locator("#cmdk-input");
  await input.click({ timeout: 5000 }).catch(() => {});
  await input.fill("L-corridor").catch(async () => {
    await page.keyboard.type("L-corridor");
  });
  await sleep(400);
  const filtered = await page.evaluate(() => {
    const list = document.getElementById("cmdk-list");
    if (!list) return { hasCorridor: false, count: 0 };
    const items = [...list.querySelectorAll("li[data-index]")];
    return {
      hasCorridor: items.some((li) => li.textContent.includes("L-corridor")),
      count: items.length
    };
  });
  check(
    "palette.filter.corridor",
    filtered.hasCorridor,
    `filter "L-corridor" -> ${filtered.count} item(s), L-corridor present=${filtered.hasCorridor}`
  );

  await page.keyboard.press("Enter");
  await sleep(600);
  const executed = await waitFor(
    () =>
      page.evaluate(() => {
        const btn = document.querySelector(
          'button[phx-click="scenario"][phx-value-id="corridor"]'
        );
        const header = document.querySelector(".scene-panel .panel-head p");
        const closed = !document.querySelector("dialog#cmdk")?.open;
        return (
          (closed &&
            (!!btn &&
              (btn.classList.contains("is-active") ||
                btn.getAttribute("aria-pressed") === "true"))) ||
          (!!header && header.textContent.includes("L-corridor"))
        );
      }),
    10000
  );
  check("palette.execute.corridor", !!executed, "corridor scenario active after palette run");
}

async function checkShortcutSheet(page) {
  // Press "?" (Shift+/ on US layouts). Fall back to the topbar "?" button.
  await page.keyboard.press("?").catch(() => {});
  let sheetOpen = await waitFor(
    () => page.evaluate(() => document.querySelector("dialog#cmdk-shortcuts")?.open === true),
    3000,
    200
  );
  if (!sheetOpen) {
    const btn = page.locator('button[data-action="shortcuts"]');
    if ((await btn.count()) > 0) await btn.click();
    sheetOpen = await waitFor(
      () => page.evaluate(() => document.querySelector("dialog#cmdk-shortcuts")?.open === true),
      3000,
      200
    );
  }
  check("shortcuts.open", sheetOpen, `? opened shortcut sheet: ${!!sheetOpen}`);

  await page.keyboard.press("Escape");
  await sleep(400);
  const closed = await waitFor(
    () => page.evaluate(() => document.querySelector("dialog#cmdk-shortcuts")?.open !== true),
    3000,
    200
  );
  check("shortcuts.escape-close", !!closed, "Escape closed shortcut sheet");
}

async function checkTopDown(page) {
  const btn = page.locator('button[phx-click="view_mode"][phx-value-mode="top_down"]');
  await btn.scrollIntoViewIfNeeded();
  await btn.click();
  const switched = await waitFor(
    () =>
      page.evaluate(() => {
        const canvas = document.querySelector("#sim-canvas canvas");
        const wrap = document.getElementById("sim-canvas");
        const rect = canvas ? canvas.getBoundingClientRect() : null;
        return (
          !!wrap &&
          !wrap.hidden &&
          !!canvas &&
          !!rect &&
          rect.width > 0 &&
          rect.height > 0
        );
      }),
    10000
  );
  check("view.topdown.canvas", !!switched, "#sim-canvas canvas visible with size");

  // Restore the default 3D view for subsequent (mobile/tablet) checks.
  const btn3d = page.locator('button[phx-click="view_mode"][phx-value-mode="three_d"]');
  if ((await btn3d.count()) > 0) {
    await btn3d.scrollIntoViewIfNeeded().catch(() => {});
    await btn3d.click().catch(() => {});
    await sleep(800);
  }
}

async function checkSelectedTickCharts(browser) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1 });
  attachErrorCapture(page);
  page.setDefaultTimeout(8000);
  const click = (selector) => page.locator(selector).first().click();

  async function drawn(tick, walls = null) {
    await page.waitForFunction(([n, count]) => {
      const frame = window.lastFrame;
      if (frame?.tick !== n || (count !== null && frame.walls.length !== count)) return false;
      const el = document.querySelector("#chart-ber");
      const data = window.echarts?.getInstanceByDom(el)?.getOption()?.series?.[0]?.data;
      return data?.at(-1)?.[0] === n && data.at(-1)[1] === frame.metrics.ber;
    }, [tick, walls]);
    await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  }

  async function read() {
    return page.evaluate(() => {
      const chart = window.echarts.getInstanceByDom(document.querySelector("#chart-ber"));
      const canvas = document.querySelector("#chart-spectrum-waterfall");
      const { width, height } = canvas;
      const pixels = canvas.getContext("2d").getImageData(0, 0, width, height).data;
      const rows = [];
      for (let y = 0; y < height; y++) {
        const offset = y * width * 4;
        if (pixels[offset + 3]) rows.push(pixels.slice(offset, offset + width * 4).join(","));
      }
      return { ber: chart.getOption().series[0].data, rows, walls: window.lastFrame.walls.length };
    });
  }

  try {
    await page.goto(URL_ARG);
    await page.getByRole("button", { name: "Pause", exact: true }).click();
    await click('[data-telemetry-tab="all"]');
    await click("[data-waterfall-toggle]");
    await click('button[phx-click="reset"]');
    await drawn(0);
    for (let n = 1; n <= 4; n++) {
      await click('button[phx-click="step"]');
      await drawn(n);
    }
    const before = await read();

    await click('[data-rail-tab="scene"]');
    await click('button[phx-click="add_wall"]');
    await drawn(4, before.walls + 1);
    const edited = await read();

    await click('[data-rail-tab="controls"]');
    await click('button[phx-click="undo"]');
    await drawn(4, before.walls);
    const undone = await read();

    await click('button[phx-click="reset"]');
    await drawn(0);
    const reset = await read();

    const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
    const ticks = (snapshot) => snapshot.ber.map(([tick]) => tick);
    const olderRows = (snapshot) => snapshot.rows.slice(reset.rows.length);
    const berOk =
      same(ticks(before), [0, 1, 2, 3, 4]) &&
      same(ticks(edited), ticks(before)) &&
      same(edited.ber.slice(0, -1), before.ber.slice(0, -1)) &&
      same(undone.ber, before.ber) &&
      same(ticks(reset), [0]);
    const waterfallOk =
      reset.rows.length > 0 &&
      reset.rows.length < before.rows.length &&
      edited.rows.length === before.rows.length &&
      same(olderRows(edited), olderRows(before)) &&
      !same(edited.rows, before.rows) &&
      same(undone.rows, before.rows);
    check("dsp.selected-tick-history", berOk && waterfallOk,
      `BER ticks ${ticks(before)} → ${ticks(edited)} → ${ticks(undone)} → ${ticks(reset)}; waterfall rows ${[before, edited, undone, reset].map((x) => x.rows.length)}`);
  } catch (error) {
    check("dsp.selected-tick-history", false, String(error));
  } finally {
    await page.close();
  }
}

async function main() {
  if (OUT_DIR) mkdirSync(OUT_DIR, { recursive: true });

  const browser = await launchChromium();
  const summary = {
    url: URL_ARG,
    outDir: OUT_DIR,
    chromiumVersion: browser.version(),
    startedAt: new Date().toISOString()
  };

  try {
    // --- Desktop session -------------------------------------------------
    const desktop = await browser.newContext({
      viewport: { width: 1440, height: 900 },
      deviceScaleFactor: 1
    });
    const page = await desktop.newPage();
    attachErrorCapture(page);

    await page.goto(URL_ARG, { waitUntil: "load", timeout: 60000 });
    await page.waitForSelector("#app-shell", { state: "attached", timeout: 45000 });
    await page.waitForSelector("#sim-canvas", { state: "attached", timeout: 45000 });
    await page.waitForSelector("#sample-rate", { state: "attached", timeout: 45000 });
    await page.waitForSelector("#sim-3d canvas", { timeout: 45000 });
    // Let the first sim frame + charts settle.
    await page.waitForSelector("#chart-constellation canvas", { timeout: 45000 });
    await sleep(1500);

    await checkSelectedTickCharts(browser);

    await assertNoHorizontalOverflow(page, "desktop.no-overflow", "desktop 1440x900");

    await checkThreeCanvas(page);

    // All five scenarios switch cleanly (each click is a real LiveView event;
    // a switch is proven by the active button/header, not just no-throw).
    for (const scenario of SCENARIOS) {
      const before = errors.length;
      const clicked = await clickScenarioById(page, scenario.id, scenario.name);
      const active = clicked ? await waitForScenario(page, scenario.id, scenario.name) : null;
      await sleep(300);
      const clean = errors.length === before;
      check(
        `scenario.${scenario.id}`,
        Boolean(clicked && active && clean),
        `clicked=${clicked} active=${Boolean(active)} newErrors=${errors.length - before}`
      );
    }

    // Inspector rail tabs persist across LiveView ticks, then restore.
    for (const tab of ["scene", "share", "controls"]) {
      await selectRailTabAndHold(page, tab);
    }

    // Telemetry dock: tabs, visible chart sizes, badges, freeze/expand.
    await selectTelemetryTab(page, "overview");
    await measureVisibleCharts(page, "telemetry.charts.overview");
    await selectTelemetryTab(page, "all");
    await sleep(600);
    await measureVisibleCharts(page, "telemetry.charts.all");
    await selectTelemetryTab(page, "pdp");
    await sleep(600);
    await measureVisibleCharts(page, "telemetry.charts.pdp");
    await checkBadges(page);
    await checkFreezeExpand(page);

    await checkCommandPalette(page);
    await checkShortcutSheet(page);

    // v0.80 chrome assertions (desktop), run right before the
    // view.topdown.canvas check inside checkTopDown.
    {
      const hud = await waitFor(
        () =>
          page.evaluate(() => {
            const el = document.querySelector("[data-link-hud]");
            const toggle = document.querySelector(".view-toggle");
            const dot = document.querySelector("[data-hud-dot]");
            if (!el || !dot || !/is-(good|warn|bad|neutral)/.test(dot.className || "")) return null;
            const rect = el.getBoundingClientRect();
            const tRect = toggle ? toggle.getBoundingClientRect() : null;
            const overlaps =
              !!tRect &&
              rect.left < tRect.right &&
              rect.right > tRect.left &&
              rect.top < tRect.bottom &&
              rect.bottom > tRect.top;
            const text = el.textContent || "";
            return {
              visible: rect.width > 0 && rect.height > 0,
              hasSnr: text.includes("SNR"),
              hasQpsk: text.includes("QPSK"),
              overlaps,
              dotOk: true
            };
          }),
        10000
      );
      check(
        "hud.link-health",
        Boolean(hud && hud.visible && hud.hasSnr && hud.hasQpsk && !hud.overlaps && hud.dotOk),
        hud
          ? `visible=${hud.visible} SNR=${hud.hasSnr} QPSK=${hud.hasQpsk} overlapsToggle=${hud.overlaps} dotOk=${hud.dotOk}`
          : "[data-link-hud] not visible or [data-hud-dot] missing is-* class"
      );
    }

    {
      let fresnel = null;
      try {
        const btn = page.locator(".fresnel-btn").first();
        await btn.scrollIntoViewIfNeeded().catch(() => {});
        await btn.click({ timeout: 5000 });
        fresnel = await waitFor(
          () =>
            page.evaluate(() => {
              const b = document.querySelector(".fresnel-btn");
              return document.documentElement.dataset.chronosFresnel === "on" &&
                !!b &&
                b.getAttribute("aria-pressed") === "true"
                ? {
                    dataset: document.documentElement.dataset.chronosFresnel,
                    pressed: b.getAttribute("aria-pressed")
                  }
                : null;
            }),
          5000
        );
      } catch {}
      check(
        "three.fresnel",
        Boolean(fresnel),
        fresnel
          ? `chronosFresnel=${fresnel.dataset} aria-pressed=${fresnel.pressed}`
          : ".fresnel-btn did not set chronosFresnel=on with aria-pressed=true"
      );
    }

    {
      let antenna = null;
      try {
        const btn = page.locator(".pattern-btn").first();
        await btn.scrollIntoViewIfNeeded().catch(() => {});
        await btn.click({ timeout: 5000 });
        antenna = await waitFor(
          () =>
            page.evaluate(() => {
              const b = document.querySelector(".pattern-btn");
              return document.documentElement.dataset.chronosAntennaPattern === "on" &&
                !!b &&
                b.getAttribute("aria-pressed") === "true"
                ? {
                    dataset: document.documentElement.dataset.chronosAntennaPattern,
                    pressed: b.getAttribute("aria-pressed")
                  }
                : null;
            }),
          5000
        );
      } catch {}
      check(
        "three.antenna",
        Boolean(antenna),
        antenna
          ? `chronosAntennaPattern=${antenna.dataset} aria-pressed=${antenna.pressed}`
          : ".pattern-btn did not set chronosAntennaPattern=on with aria-pressed=true"
      );
    }

    {
      let heat = null;
      try {
        const select = page.locator("#sim-3d .heat-metric-select").first();
        await select.scrollIntoViewIfNeeded().catch(() => {});
        await select.selectOption("snr", { timeout: 5000 });
        heat = await waitFor(
          () =>
            page.evaluate(() => {
              const legend = document.querySelector(".scene-3d-heat-legend");
              const text = legend ? legend.textContent || "" : "";
              return document.documentElement.dataset.chronosHeatMetric === "snr" &&
                text.includes("SNR") &&
                text.includes("dB")
                ? { text: text.trim() }
                : null;
            }),
          5000
        );
      } catch {}
      check(
        "three.heat-metric",
        Boolean(heat),
        heat ? heat.text : "#sim-3d .heat-metric-select=snr did not set chronosHeatMetric=snr with SNR/dB legend"
      );
    }

    {
      let hf = null;
      try {
        const tab = page.locator('[data-telemetry-tab="hf"]').first();
        await tab.scrollIntoViewIfNeeded().catch(() => {});
        await tab.click({ timeout: 5000 });
        hf = await waitFor(
          () =>
            page.evaluate(() => {
              const chart = document.getElementById("chart-hf");
              const canvas = chart ? chart.querySelector("canvas") : null;
              const target = canvas || chart;
              if (!target) return null;
              const rect = target.getBoundingClientRect();
              const badge =
                document.querySelector('[data-chart-badge="hf"]')?.textContent || "";
              const mode = document.getElementById("dsp-charts")?.dataset.telemetryMode;
              return mode === "hf" && rect.width > 200 && rect.height > 60 && badge.includes("Bc")
                ? { width: rect.width, height: rect.height, badge: badge.trim() }
                : null;
            }),
          10000
        );
      } catch {}
      check(
        "telemetry.tab.hf",
        Boolean(hf),
        hf
          ? `#chart-hf ${Math.round(hf.width)}x${Math.round(hf.height)} badge="${hf.badge}"`
          : '#chart-hf did not render >200x>60 with [data-chart-badge="hf"] including "Bc"'
      );
    }

    {
      let walk = null;
      try {
        const toggle = page.locator('#walk-test [data-walk-action="toggle"]').first();
        await toggle.scrollIntoViewIfNeeded().catch(() => {});
        await toggle.click({ timeout: 5000 });
        await sleep(550);
        await toggle.click({ timeout: 5000 });
        const exportEnabled = await waitFor(
          () =>
            page.evaluate(() => {
              const b = document.querySelector('#walk-test [data-walk-action="export"]');
              return !!b && !b.disabled ? true : null;
            }),
          5000
        );
        const snrBtn = page.locator('[data-walk-metric="snr"]').first();
        await snrBtn.scrollIntoViewIfNeeded().catch(() => {});
        await snrBtn.click({ timeout: 5000 });
        const snrPressed = await waitFor(
          () =>
            page.evaluate(() => {
              const b = document.querySelector('[data-walk-metric="snr"]');
              return b && b.getAttribute("aria-pressed") === "true" ? true : null;
            }),
          5000
        );
        walk = { exportEnabled: Boolean(exportEnabled), snrPressed: Boolean(snrPressed) };
      } catch {}
      check(
        "walktest.record",
        Boolean(walk && walk.exportEnabled && walk.snrPressed),
        walk
          ? `exportEnabled=${walk.exportEnabled} snrPressed=${walk.snrPressed}`
          : "walk-test toggle/record/export/metric interaction failed"
      );
    }

    {
      let exportJson = null;
      try {
        const enabled = await waitFor(
          () =>
            page.evaluate(() => {
              const b = document.querySelector('#walk-test [data-walk-action="export-json"]');
              return !!b && !b.disabled ? true : null;
            }),
          5000
        );
        let filename = "";
        if (enabled) {
          const btn = page.locator('#walk-test [data-walk-action="export-json"]').first();
          await btn.scrollIntoViewIfNeeded().catch(() => {});
          const [download] = await Promise.all([
            page.waitForEvent("download", { timeout: 5000 }),
            btn.click({ timeout: 5000 })
          ]);
          filename =
            typeof download.suggestedFilename === "function" ? download.suggestedFilename() : "";
          const filePath = await download.path().catch(() => null);
          let content = null;
          if (filePath) {
            try {
              content = readFileSync(filePath, "utf8");
            } catch {}
          }
          if (!content) {
            try {
              const stream = await download.createReadStream();
              if (stream) {
                const chunks = [];
                for await (const chunk of stream) chunks.push(Buffer.from(chunk));
                content = Buffer.concat(chunks).toString("utf8");
              }
            } catch {}
          }
          if (content) {
            const data = JSON.parse(content);
            const samples = Array.isArray(data.samples) ? data.samples : [];
            const segments = Array.isArray(data.segments) ? data.segments : [];
            const groups = [];
            for (const row of samples) {
              if (!groups.length || groups.at(-1)[0].segment_id !== row.segment_id) groups.push([]);
              groups.at(-1).push(row);
            }
            const compareStats = (stat, rows, key) => {
              const values = rows.map((row) => row[key]).filter(Number.isFinite);
              if (stat?.count !== values.length) return false;
              if (!values.length) return stat.min === null && stat.mean === null && stat.max === null;
              const mean = values.reduce((sum, value) => sum + value, 0) / values.length;
              return stat.min === Math.min(...values) && stat.max === Math.max(...values) && Number.isFinite(stat.mean) &&
                Math.abs(stat.mean - mean) <= 1e-12 * Math.max(1, Math.abs(mean));
            };
            exportJson = {
              enabled: Boolean(enabled),
              filename,
              samplesOk: samples.length > 0,
              statsOk: data.schema_version === 2 && !Object.hasOwn(data, "stats") &&
                Number.isInteger(data.export_frame_tick) && typeof data.display_metric === "string" &&
                groups.length === segments.length &&
                new Set(groups.map(([row]) => row.segment_id)).size === groups.length &&
                segments.every((segment, index) => {
                  const rows = groups[index];
                  return Number.isInteger(segment.segment_id) &&
                    segment.segment_id === rows[0].segment_id && segment.count === rows.length &&
                    segment.first_tick === rows[0].tick && segment.last_tick === rows.at(-1).tick &&
                    rows.every((row) => row.rssi_unit === segment.power_unit && row.ratio_unit === segment.ratio_unit) &&
                    ["rssi", "snr_db", "sinr_db"].every((key) => compareStats(segment[key], rows, key));
                }),
              sampleCount: samples.length,
              segmentCount: segments.length
            };
          }
        }
        if (!exportJson) {
          exportJson = {
            enabled: Boolean(enabled),
            filename,
            samplesOk: false,
            statsOk: false,
            sampleCount: 0,
            segmentCount: 0
          };
        }
      } catch {}
      check(
        "walktest.export-json",
        Boolean(
          exportJson &&
          exportJson.enabled &&
          exportJson.filename.endsWith(".json") &&
          exportJson.samplesOk &&
          exportJson.statsOk
        ),
        exportJson
          ? `enabled=${exportJson.enabled} file="${exportJson.filename}" samples=${exportJson.sampleCount} unit-safe segments=${exportJson.segmentCount}`
          : '#walk-test [data-walk-action="export-json"] download check failed'
      );
    }

    {
      let trail = null;
      try {
        await waitFor(
          () =>
            page.evaluate(() => {
              const count = Number(document.documentElement.dataset.chronosWalkTrailCount || "0");
              return Number.isFinite(count) && count > 0 ? true : null;
            }),
          1500,
          100
        );
        const trailAfterRecord = Number(
          await page.evaluate(() => document.documentElement.dataset.chronosWalkTrailCount || "0")
        );
        // Verify the 2D floorplan trail in Top-down before clearing.
        let topdownBtn = page.locator('[data-view="topdown"]').first();
        if ((await topdownBtn.count()) === 0) {
          topdownBtn = page
            .locator('button[phx-click="view_mode"][phx-value-mode="top_down"]')
            .first();
        }
        await topdownBtn.scrollIntoViewIfNeeded().catch(() => {});
        await topdownBtn.click({ timeout: 5000 });
        const trail2dSeen = await waitFor(
          () =>
            page.evaluate(() => {
              const count = Number(document.documentElement.dataset.chronosWalkTrail2dCount || "0");
              return Number.isFinite(count) && count > 0 ? true : null;
            }),
          2500,
          100
        );
        const trail2dAfterRecord = Number(
          await page.evaluate(() => document.documentElement.dataset.chronosWalkTrail2dCount || "0")
        );
        const clearBtn = page.locator('#walk-test [data-walk-action="clear"]').first();
        await clearBtn.scrollIntoViewIfNeeded().catch(() => {});
        await clearBtn.click({ timeout: 5000 });
        const cleared = await waitFor(
          () =>
            page.evaluate(() => {
              return document.documentElement.dataset.chronosWalkTrailCount === "0" &&
                document.documentElement.dataset.chronosWalkTrail2dCount === "0"
                ? true
                : null;
            }),
          2500,
          100
        );
        const trailAfterClear = Number(
          await page.evaluate(() => document.documentElement.dataset.chronosWalkTrailCount || "0")
        );
        const trail2dAfterClear = Number(
          await page.evaluate(() => document.documentElement.dataset.chronosWalkTrail2dCount || "0")
        );
        // Restore 3D for subsequent 3D assertions.
        let view3dBtn = page.locator('[data-view="3d"]').first();
        if ((await view3dBtn.count()) === 0) {
          view3dBtn = page
            .locator('button[phx-click="view_mode"][phx-value-mode="three_d"]')
            .first();
        }
        await view3dBtn.scrollIntoViewIfNeeded().catch(() => {});
        await view3dBtn.click({ timeout: 5000 }).catch(() => {});
        trail = {
          trailAfterRecord,
          trail2dAfterRecord,
          trailAfterClear,
          trail2dAfterClear,
          cleared: Boolean(cleared),
          trail2dSeen: Boolean(trail2dSeen)
        };
      } catch {}
      check(
        "walktest.trail",
        Boolean(
          trail &&
          trail.trailAfterRecord > 0 &&
          trail.trail2dAfterRecord > 0 &&
          trail.trailAfterClear === 0 &&
          trail.trail2dAfterClear === 0
        ),
        trail
          ? `chronosWalkTrailCount after record=${trail.trailAfterRecord} after clear=${trail.trailAfterClear} chronosWalkTrail2dCount after record=${trail.trail2dAfterRecord} after clear=${trail.trail2dAfterClear}`
          : "chronosWalkTrailCount trail check failed"
      );
    }

    {
      let lab = null;
      try {
        const menu = page.locator("[data-lab-menu]").first();
        await menu.scrollIntoViewIfNeeded().catch(() => {});
        await menu.click({ timeout: 5000 });
        const revealed = await waitFor(
          () =>
            page.evaluate(() => {
              const p = document.querySelector("[data-lab-popover]");
              if (!p) return null;
              const rect = p.getBoundingClientRect();
              const style = getComputedStyle(p);
              const visible =
                !p.hidden &&
                style.display !== "none" &&
                style.visibility !== "hidden" &&
                rect.width > 0 &&
                rect.height > 0;
              return visible ? true : null;
            }),
          5000
        );
        let bannerText = "";
        if (revealed) {
          const item = page.locator('[data-lab-item="l-corridor"]').first();
          await item.scrollIntoViewIfNeeded().catch(() => {});
          await item.click({ timeout: 5000 });
          bannerText =
            (await waitFor(
              () =>
                page.evaluate(() => {
                  const b = document.querySelector("[data-lab-banner]");
                  if (!b || b.hidden) return null;
                  const text = (b.textContent || "").trim();
                  const rect = b.getBoundingClientRect();
                  return text.length > 0 && rect.width > 0 ? text : null;
                }),
              5000
            )) || "";
        }
        lab = { revealed: Boolean(revealed), bannerText };
      } catch {}
      check(
        "lab.guide",
        Boolean(lab && lab.revealed && lab.bannerText),
        lab
          ? `popover=${lab.revealed} banner="${lab.bannerText.slice(0, 80)}"`
          : "[data-lab-menu]/[data-lab-popover]/[data-lab-banner] interaction failed"
      );
    }

    {
      let exportsOk = false;
      try {
        exportsOk = Boolean(
          await waitFor(
            () =>
              page.evaluate(() => {
                const isVis = (sel) => {
                  const el = document.querySelector(sel);
                  if (!el) return false;
                  const r = el.getBoundingClientRect();
                  const s = getComputedStyle(el);
                  return (
                    !el.hidden &&
                    s.display !== "none" &&
                    s.visibility !== "hidden" &&
                    r.width > 0 &&
                    r.height > 0
                  );
                };
                return isVis('[data-action="snapshot-png"]') &&
                  isVis('[data-action="copy-scene-json"]')
                  ? true
                  : null;
              }),
            5000
          )
        );
      } catch {}
      check(
        "topbar.exports",
        exportsOk,
        exportsOk
          ? '[data-action="snapshot-png"] and [data-action="copy-scene-json"] visible'
          : '[data-action="snapshot-png"]/ [data-action="copy-scene-json"] not both visible'
      );
    }

    {
      let carrier = null;
      let originalValue = null;
      const freq = page.locator("#carrier-freq").first();
      const restoreCarrier = async (original) => {
        if (original != null && String(original).length > 0) {
          await freq.selectOption(String(original), { timeout: 5000 }).catch(() => {});
        }
      };
      try {
        const summary = page.locator("details.rf-disclosure summary").first();
        await summary.scrollIntoViewIfNeeded().catch(() => {});
        await summary.click({ timeout: 5000 });
        await sleep(350);
        const freqVisible = await freq.isVisible().catch(() => false);
        originalValue = await freq.evaluate((el) => el.value || null).catch(() => null);
        const readFspl = async () =>
          page.evaluate(() => {
            const el = document.querySelector(".stats");
            const text = el ? el.textContent || "" : "";
            const m = text.match(/FSPL\s+([0-9.]+)\s*dB/);
            return m ? parseFloat(m[1]) : null;
          });
        const tickOf = async () =>
          page.evaluate(() => {
            const f = window.lastFrame;
            return f && Number.isFinite(Number(f.tick)) ? Number(f.tick) : null;
          });
        const waitForFrame = async (pred, arg, timeoutMs = 10000) =>
          waitFor(async () => {
            const ok = await page.evaluate(pred, arg);
            return ok ? true : null;
          }, timeoutMs);
        let beforeTick = await tickOf();
        let beforeFspl = await readFspl();
        if (beforeTick == null || beforeFspl == null) {
          beforeTick = await waitFor(async () => {
            const t = await tickOf();
            const fspl = await readFspl();
            return t != null && fspl != null ? t : null;
          }, 10000);
          if (beforeTick != null) beforeFspl = await readFspl();
        }
        await freq.selectOption("2400000000", { timeout: 5000 });
        let baseline = null;
        if (beforeTick != null) {
          baseline = await waitForFrame(
            (baselineTick) => {
              const f = window.lastFrame;
              const el = document.querySelector(".stats");
              const text = el ? el.textContent || "" : "";
              const m = text.match(/FSPL\s+([0-9.]+)\s*dB/);
              return (
                !!f &&
                Number.isFinite(Number(f.tick)) &&
                Number(f.tick) > baselineTick &&
                ((f.metrics && Number(f.metrics.carrier_freq_hz) === 2400000000) ||
                  (document.querySelector("#carrier-freq")?.value === "2400000000" && !!m))
              );
            },
            beforeTick,
            10000
          );
        }
        if (beforeTick == null && !baseline) {
          baseline = await waitFor(
            async () => {
              const t = await tickOf();
              const fspl = await readFspl();
              return t != null && fspl != null ? { tick: t, fspl } : null;
            },
            10000
          );
          if (baseline && typeof baseline === "object") {
            beforeTick = baseline.tick;
            beforeFspl = baseline.fspl;
          }
        } else {
          // Baseline FSPL must be read from a 2.4 GHz frame, not a stale
          // pre-selection frame from another carrier.
          const freshFspl = await waitFor(async () => {
            const t = await tickOf();
            const fspl = await readFspl();
            return t != null && fspl != null && t > (beforeTick ?? -1) ? fspl : null;
          }, 10000);
          if (freshFspl != null) {
            beforeFspl = freshFspl;
            beforeTick = await tickOf();
          }
        }
        await freq.selectOption("28000000000", { timeout: 5000 });
        let afterFspl = null;
        if (beforeTick != null) {
          const gotHigh = await waitForFrame(
            (baselineTick) => {
              const f = window.lastFrame;
              return (
                !!f &&
                Number.isFinite(Number(f.tick)) &&
                Number(f.tick) > baselineTick &&
                f.metrics &&
                Number(f.metrics.carrier_freq_hz) === 28000000000
              );
            },
            beforeTick,
            10000
          );
          if (gotHigh) {
            afterFspl = await waitFor(async () => {
              const t = await tickOf();
              const fspl = await readFspl();
              return t != null && fspl != null && t > (beforeTick ?? -1) ? fspl : null;
            }, 5000);
          }
        }
        if (afterFspl == null) {
          await sleep(600);
          afterFspl = await readFspl();
        }
        const delta =
          beforeFspl != null && afterFspl != null ? afterFspl - beforeFspl : null;
        const deltaOk = delta != null && delta >= 20.5 && delta <= 22.0;
        carrier = { beforeFspl, afterFspl, delta, freqVisible, deltaOk };
        await restoreCarrier(originalValue);
        await summary.click({ timeout: 5000 }).catch(() => {});
      } catch {
        await restoreCarrier(originalValue).catch(() => {});
      }
      check(
        "rf.carrier-28ghz",
        Boolean(carrier && carrier.freqVisible && carrier.deltaOk),
        carrier
          ? `FSPL ${carrier.beforeFspl} -> ${carrier.afterFspl} dB delta=${carrier.delta} visible=${carrier.freqVisible}`
          : "carrier 28 GHz FSPL interaction failed"
      );
    }

    {
      let waterfall = null;
      try {
        const tab = page.locator('[data-telemetry-tab="overview"]').first();
        await tab.scrollIntoViewIfNeeded().catch(() => {});
        await tab.click({ timeout: 5000 });
        const toggle = page.locator("[data-waterfall-toggle]").first();
        await toggle.scrollIntoViewIfNeeded().catch(() => {});
        await toggle.click({ timeout: 5000 });
        await sleep(400);
        const box = await page
          .locator("#chart-spectrum-waterfall")
          .first()
          .boundingBox()
          .catch(() => null);
        waterfall = box ? { width: box.width, height: box.height } : null;
        await toggle.click({ timeout: 5000 }).catch(() => {});
      } catch {}
      check(
        "dsp.waterfall",
        Boolean(waterfall && waterfall.width > 120 && waterfall.height > 50),
        waterfall
          ? `#chart-spectrum-waterfall ${Math.round(waterfall.width)}x${Math.round(waterfall.height)}`
          : "#chart-spectrum-waterfall did not render >120x>50 after [data-waterfall-toggle]"
      );
    }

    {
      let ray = null;
      try {
        const sceneTab = page.locator('[data-rail-tab="scene"]').first();
        await sceneTab.scrollIntoViewIfNeeded().catch(() => {});
        await sceneTab.click({ timeout: 5000 });
        await sleep(300);
        const count = await page.locator("[data-ray-rows] tr").count();
        const countText =
          (await page
            .locator("[data-ray-count]")
            .first()
            .textContent()
            .catch(() => "")) || "";
        ray = { count, countText: countText.trim() };
        const controlsTab = page.locator('[data-rail-tab="controls"]').first();
        await controlsTab.scrollIntoViewIfNeeded().catch(() => {});
        await controlsTab.click({ timeout: 5000 }).catch(() => {});
      } catch {}
      check(
        "rail.ray-inspector",
        Boolean(ray && ray.count >= 2 && ray.countText.includes("paths")),
        ray
          ? `[data-ray-rows] tr=${ray.count} [data-ray-count]="${ray.countText}"`
          : "ray inspector interaction failed"
      );
    }

    {
      let report = null;
      try {
        const btn = page.locator('[data-action="export-report"]').first();
        await btn.scrollIntoViewIfNeeded().catch(() => {});
        await btn.waitFor({ state: "visible", timeout: 5000 }).catch(() => {});
        const visible = await btn.isVisible().catch(() => false);
        if (visible) {
          const downloadPromise = page.waitForEvent("download", { timeout: 10000 });
          await btn.click({ timeout: 5000 });
          const download = await downloadPromise;
          let content = null;
          try {
            const stream = await download.createReadStream();
            if (stream) {
              const chunks = [];
              for await (const chunk of stream) chunks.push(Buffer.from(chunk));
              content = Buffer.concat(chunks).toString("utf8");
            }
          } catch {}
          if (!content) {
            const filePath = await download.path().catch(() => null);
            if (filePath) {
              try {
                content = readFileSync(filePath, "utf8");
              } catch {}
            }
          }
          const suggested = typeof download.suggestedFilename === "function"
            ? download.suggestedFilename()
            : "";
          report = {
            visible,
            fileName: suggested,
            hasTitle: !!content && content.includes("# Chronos-DSP RF Link Report"),
            hasBudget: !!content && content.includes("## Link Budget"),
            hasMeasurementDetails:
              !!content &&
              ["Observed RX block", "Expected clean signal", "Path power sum", "Auto selection SNR"]
                .every((label) => content.includes(`| ${label} |`)),
            hasDelaySpread: !!content && content.includes("RMS Delay Spread"),
            hasCoherenceBw: !!content && content.includes("Coherence Bandwidth"),
            hasChannelBw: !!content && content.includes("Channel Bandwidth")
          };
        } else {
          report = { visible };
        }
      } catch {}
      check(
        "topbar.report",
        Boolean(report && report.visible && report.hasTitle && report.hasBudget && report.hasMeasurementDetails),
        report
          ? `visible=${report.visible} file="${report.fileName || ""}" hasTitle=${report.hasTitle} hasBudget=${report.hasBudget} measurements=${report.hasMeasurementDetails}`
          : '[data-action="export-report"] download check failed'
      );
      const hasDelaySpread = Boolean(report && report.hasDelaySpread);
      const hasCoherenceBw = Boolean(report && report.hasCoherenceBw);
      const hasChannelBw = Boolean(report && report.hasChannelBw);
      check(
        "topbar.report-multipath",
        hasDelaySpread && hasCoherenceBw && hasChannelBw,
        report
          ? `hasDelaySpread=${hasDelaySpread} hasCoherenceBw=${hasCoherenceBw} hasChannelBw=${hasChannelBw}`
          : '[data-action="export-report"] download check failed'
      );
    }

    {
      let mmwave = null;
      try {
        const menu = page.locator("[data-lab-menu]").first();
        await menu.scrollIntoViewIfNeeded().catch(() => {});
        await menu.click({ timeout: 5000 });
        const exists = await waitFor(() =>
          page.evaluate(() => {
            const pop = document.querySelector("[data-lab-popover]");
            return !!pop && !!pop.querySelector('[data-lab-item="mmwave-28"]');
          }), 5000);
        mmwave = { exists: Boolean(exists) };
        await page.keyboard.press("Escape");
      } catch {}
      check(
        "lab.mmwave28",
        Boolean(mmwave && mmwave.exists),
        mmwave
          ? `[data-lab-item="mmwave-28"] exists inside [data-lab-popover]=${mmwave.exists}`
          : "[data-lab-menu]/[data-lab-popover] mmWave 28 GHz lab interaction failed"
      );
    }

    // v1.1.0-v1.3.0 assertions (desktop 1440x900, before the tablet/mobile
    // sessions): new scenarios, spatial coverage %, 3D tape measure,
    // draw-wall brush, config download, and the palette measure entry.

    {
      let scenarioOk = false;
      const before = errors.length;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        const btn = page.locator('button[phx-click="scenario"][phx-value-id="urban_canyon"]').first();
        await btn.scrollIntoViewIfNeeded().catch(() => {});
        await btn.click({ timeout: 5000 });
        scenarioOk = Boolean(await waitForScenario(page, "urban_canyon", "Urban canyon"));
        await sleep(300);
      } catch {}
      check(
        "scenario.urban_canyon",
        scenarioOk && errors.length === before,
        `clicked scenario urban_canyon active=${scenarioOk} newErrors=${errors.length - before}`
      );
    }

    {
      let scenarioOk = false;
      const before = errors.length;
      try {
        const btn = page.locator('button[phx-click="scenario"][phx-value-id="warehouse"]').first();
        await btn.scrollIntoViewIfNeeded().catch(() => {});
        await btn.click({ timeout: 5000 });
        scenarioOk = Boolean(await waitForScenario(page, "warehouse", "Metal warehouse"));
        await sleep(300);
      } catch {}
      check(
        "scenario.warehouse",
        scenarioOk && errors.length === before,
        `clicked scenario warehouse active=${scenarioOk} newErrors=${errors.length - before}`
      );
    }

    {
      let coverage = null;
      try {
        coverage = await waitFor(
          () =>
            page.evaluate(() => {
              const el = document.querySelector(".scene-3d-heat-coverage");
              const pctEl = document.querySelector("[data-heat-coverage-pct]");
              const raw = pctEl ? pctEl.getAttribute("data-heat-coverage-pct") : null;
              const pct = raw == null ? NaN : Number(raw);
              const text = el ? el.textContent || "" : "";
              return text.includes("%") && Number.isFinite(pct) && pct >= 0 && pct <= 100
                ? { text: text.trim(), pct }
                : null;
            }),
          10000
        );
      } catch {}
      check(
        "three.coverage-pct",
        Boolean(coverage),
        coverage
          ? `.scene-3d-heat-coverage="${coverage.text}" data-heat-coverage-pct=${coverage.pct}`
          : ".scene-3d-heat-coverage with % text and [data-heat-coverage-pct] in [0, 100] not found"
      );
    }

    {
      let measure = null;
      try {
        await page.keyboard.press("m");
        const on = await waitFor(
          () => page.evaluate(() => document.documentElement.dataset.chronosMeasure === "on"),
          5000
        );
        let canvas = page.locator('#sim-3d canvas[data-engine]').first();
        if ((await canvas.count()) === 0) canvas = page.locator("#sim-3d canvas").first();
        const canvasBox = await canvas.boundingBox().catch(() => null);
        if (on && canvasBox) {
          await page.mouse.click(canvasBox.x + canvasBox.width * 0.35, canvasBox.y + canvasBox.height * 0.5);
          await page.mouse.click(canvasBox.x + canvasBox.width * 0.65, canvasBox.y + canvasBox.height * 0.5);
        }
        const label = await waitFor(
          () =>
            page.evaluate(() => {
              const el = document.querySelector(".scene-3d-label.is-measure");
              const text = el ? el.textContent || "" : "";
              return text.includes("m · FSPL") && text.includes("r₁") ? text.trim() : null;
            }),
          10000
        );
        const lockedText = label ? String(label).trim() : "";
        let afterMoveText = "";
        if (canvasBox && lockedText) {
          await page.mouse.move(canvasBox.x + canvasBox.width * 0.8, canvasBox.y + canvasBox.height * 0.25);
          await sleep(150);
          afterMoveText =
            (await page
              .evaluate(() => {
                const el = document.querySelector(".scene-3d-label.is-measure");
                return el ? (el.textContent || "").trim() : "";
              })
              .catch(() => "")) || "";
        }
        const locked = Boolean(lockedText) && afterMoveText === lockedText;
        await canvas.focus().catch(() => {});
        await page.keyboard.press("Escape");
        await sleep(300);
        const cleared = await waitFor(
          () =>
            page.evaluate(
              () => document.querySelectorAll(".scene-3d-label.is-measure").length === 0
            ),
          5000
        );
        measure = { on: Boolean(on), label: lockedText || label, locked, afterMoveText, cleared: Boolean(cleared) };
      } catch {}
      check(
        "three.measure",
        Boolean(measure && measure.on && measure.label && measure.locked && measure.cleared),
        measure
          ? `measureOn=${measure.on} label="${measure.label || ""}" locked=${measure.locked} afterMove="${measure.afterMoveText || ""}" cleared=${measure.cleared}`
          : "3D RF tape measure interaction failed"
      );
    }

    {
      let drawWall = null;
      try {
        const topBtn = page
          .locator('button[phx-click="view_mode"][phx-value-mode="top_down"]')
          .first();
        await topBtn.scrollIntoViewIfNeeded().catch(() => {});
        await topBtn.click({ timeout: 5000 });
        await waitFor(
          () =>
            page.evaluate(() => {
              const canvas = document.querySelector("#sim-canvas canvas");
              const wrap = document.getElementById("sim-canvas");
              const rect = canvas ? canvas.getBoundingClientRect() : null;
              return (
                !!wrap && !wrap.hidden && !!canvas && !!rect && rect.width > 0 && rect.height > 0
              );
            }),
          10000
        );
        const wallCount = () =>
          page.evaluate(() => document.querySelectorAll(".wall-card").length);
        const before = await wallCount();
        const beforeWallCardIds = await page.evaluate(() =>
          [...document.querySelectorAll('[id^="wall-card-"]')].map((el) => el.id)
        );
        const drawBtn = page.locator(".draw-wall-btn").first();
        await drawBtn.scrollIntoViewIfNeeded().catch(() => {});
        await drawBtn.click({ timeout: 5000 });
        const materialVisible = await waitFor(
          () =>
            page.evaluate(() => {
              const el = document.querySelector(".draw-wall-material");
              if (!el || el.hidden) return null;
              const rect = el.getBoundingClientRect();
              return rect.width > 0 && rect.height > 0 ? true : null;
            }),
          5000
        );
        await page.locator(".draw-wall-material").first().selectOption("glass", { timeout: 5000 });
        const canvasBox = await page.locator("#sim-canvas canvas").first().boundingBox();
        if (canvasBox) {
          const y = canvasBox.y + canvasBox.height * 0.5;
          await page.mouse.move(canvasBox.x + canvasBox.width * 0.35, y);
          await page.mouse.down();
          await page.mouse.move(canvasBox.x + canvasBox.width * 0.65, y, { steps: 12 });
          await page.mouse.up();
        }
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 });
        const newWallCardId = await waitFor(
          async () => {
            const ids = await page.evaluate(() =>
              [...document.querySelectorAll('[id^="wall-card-"]')].map((el) => el.id)
            );
            const found = ids.find((id) => !beforeWallCardIds.includes(id));
            return found || null;
          },
          10000
        );
        const added = await waitFor(
          async () => ((await wallCount()) === before + 1 ? true : null),
          10000
        );
        const newWall = newWallCardId
          ? await page.evaluate((cardId) => {
              const card = document.getElementById(cardId);
              if (!card) return { found: false, material: "", metaText: "" };
              const select = card.querySelector("select");
              const metaEl = card.querySelector(".wall-meta");
              return {
                found: true,
                material: select ? select.value || "" : "",
                metaText: metaEl ? metaEl.textContent || "" : ""
              };
            }, newWallCardId)
          : { found: false, material: "", metaText: "" };
        const meta = newWall.metaText || "";
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 });
        await page.locator('button[phx-click="undo"]').first().click({ timeout: 5000 });
        const reverted = await waitFor(
          async () => ((await wallCount()) === before ? true : null),
          10000
        );
        const newWallRemoved = newWallCardId
          ? await waitFor(
              () =>
                page.evaluate((cardId) => !document.getElementById(cardId), newWallCardId),
              5000
            )
          : null;
        drawWall = {
          materialVisible: Boolean(materialVisible),
          added: Boolean(added),
          newWallCardId: newWallCardId || "",
          isGlass: newWall.material === "glass",
          material: newWall.material || "",
          foundNewWall: Boolean(newWall.found),
          metaText: meta,
          metaOk: meta.includes("m ·") && meta.includes("dB"),
          removedAfterUndo: Boolean(newWallRemoved),
          reverted: Boolean(reverted)
        };
        const btn3d = page
          .locator('button[phx-click="view_mode"][phx-value-mode="three_d"]')
          .first();
        await btn3d.click({ timeout: 5000 }).catch(() => {});
        await sleep(500);
      } catch {}
      check(
        "view.draw-wall-brush",
        Boolean(
          drawWall &&
            drawWall.materialVisible &&
            drawWall.added &&
            drawWall.foundNewWall &&
            drawWall.isGlass &&
            drawWall.metaOk &&
            drawWall.removedAfterUndo &&
            drawWall.reverted
        ),
        drawWall
          ? `materialVisible=${drawWall.materialVisible} added=${drawWall.added} newWall="${drawWall.newWallCardId}" material="${drawWall.material}" wall-meta="${drawWall.metaText}" removedAfterUndo=${drawWall.removedAfterUndo} reverted=${drawWall.reverted}`
          : "draw-wall brush interaction failed"
      );
    }

    {
      let share = null;
      try {
        await page.locator('[data-rail-tab="share"]').first().click({ timeout: 5000 });
        await sleep(300);
        const details = page.locator("details:has(#download-config-btn)").first();
        const isOpen = await details.evaluate((el) => el.open === true).catch(() => false);
        if (!isOpen) {
          await details.locator("summary").first().click({ timeout: 5000 });
          await sleep(300);
        }
        const btn = page.locator("#download-config-btn").first();
        await btn.scrollIntoViewIfNeeded().catch(() => {});
        await btn.waitFor({ state: "visible", timeout: 5000 });
        const downloadPromise = page.waitForEvent("download", { timeout: 10000 });
        await btn.click({ timeout: 5000 });
        const download = await downloadPromise;
        let content = null;
        try {
          const stream = await download.createReadStream();
          if (stream) {
            const chunks = [];
            for await (const chunk of stream) chunks.push(Buffer.from(chunk));
            content = Buffer.concat(chunks).toString("utf8");
          }
        } catch {}
        if (!content) {
          const filePath = await download.path().catch(() => null);
          if (filePath) {
            try {
              content = readFileSync(filePath, "utf8");
            } catch {}
          }
        }
        const suggested =
          typeof download.suggestedFilename === "function" ? download.suggestedFilename() : "";
        share = {
          fileName: suggested,
          hasScenario: !!content && content.includes("scenario=")
        };
      } catch {}
      check(
        "share.download-config",
        Boolean(share && share.fileName === "chronos-config.txt" && share.hasScenario),
        share
          ? `file="${share.fileName}" hasScenario=${share.hasScenario}`
          : "#download-config-btn download check failed"
      );
    }

    {
      let paletteMeasure = null;
      try {
        await page.keyboard.press("Meta+k").catch(() => {});
        let dialogOpen = await waitFor(
          () => page.evaluate(() => document.querySelector("dialog#cmdk")?.open === true),
          3000,
          200
        );
        if (!dialogOpen) {
          const btn = page.locator('button[data-action="command-palette"]').first();
          if ((await btn.count()) > 0) await btn.click({ timeout: 5000 });
          dialogOpen = await waitFor(
            () => page.evaluate(() => document.querySelector("dialog#cmdk")?.open === true),
            3000,
            200
          );
        }
        if (dialogOpen) {
          const input = page.locator("#cmdk-input").first();
          await input.click({ timeout: 5000 }).catch(() => {});
          await input.fill("Measure").catch(async () => {
            await page.keyboard.type("Measure");
          });
          paletteMeasure = await waitFor(
            () =>
              page.evaluate(() => {
                const list = document.getElementById("cmdk-list");
                if (!list) return null;
                const item = [...list.querySelectorAll("li[data-index]")].find((li) =>
                  (li.textContent || "").includes("Measure RF Distance")
                );
                return item ? item.textContent.trim() : null;
              }),
            5000
          );
        }
        await page.keyboard.press("Escape");
        await sleep(400);
        const closed = await page.evaluate(
          () => document.querySelector("dialog#cmdk")?.open !== true
        );
        if (!closed) {
          await page
            .evaluate(() => document.querySelector("dialog#cmdk")?.close())
            .catch(() => {});
        }
      } catch {}
      check(
        "palette.measure",
        Boolean(paletteMeasure),
        paletteMeasure
          ? `palette item "${paletteMeasure}" for filter "Measure"`
          : 'filter "Measure" did not reveal "Measure RF Distance" item'
      );
    }

    {
      let covTier = null;
      try {
        const covEl = page.locator(".scene-3d-heat-coverage").first();
        await covEl.scrollIntoViewIfNeeded().catch(() => {});
        const readPct = () =>
          page.evaluate(() => {
            const el = document.querySelector("[data-heat-coverage-pct]");
            return el ? Number(el.getAttribute("data-heat-coverage-pct")) : NaN;
          });
        const nomPct = await readPct();
        await covEl.click({ timeout: 5000 });
        const high = await waitFor(
          () =>
            page.evaluate(() => {
              const cov = document.querySelector(".scene-3d-heat-coverage");
              const text = cov ? cov.textContent || "" : "";
              const pctEl = document.querySelector("[data-heat-coverage-pct]");
              const pct = pctEl ? Number(pctEl.getAttribute("data-heat-coverage-pct")) : NaN;
              return document.querySelector('[data-cov-tier="high"]') &&
                (text.includes("20 dB") || text.includes("-65 dBm")) &&
                Number.isFinite(pct)
                ? { tier: "high", text: text.trim(), pct }
                : null;
            }),
          10000
        );
        await covEl.click({ timeout: 5000 });
        const edge = await waitFor(
          () =>
            page.evaluate(() => {
              const cov = document.querySelector(".scene-3d-heat-coverage");
              const text = cov ? cov.textContent || "" : "";
              const pctEl = document.querySelector("[data-heat-coverage-pct]");
              const pct = pctEl ? Number(pctEl.getAttribute("data-heat-coverage-pct")) : NaN;
              return document.querySelector('[data-cov-tier="edge"]') &&
                (text.includes("3 dB") || text.includes("-85 dBm")) &&
                Number.isFinite(pct)
                ? { tier: "edge", text: text.trim(), pct }
                : null;
            }),
          10000
        );
        await covEl.click({ timeout: 5000 });
        const nominal = await waitFor(
          () =>
            page.evaluate(() => {
              const el = document.querySelector('[data-cov-tier="nominal"]');
              return el ? { text: (el.textContent || "").trim() } : null;
            }),
          10000
        );
        const monotonic =
          Number.isFinite(nomPct) &&
          high != null &&
          edge != null &&
          high.pct <= nomPct &&
          nomPct <= edge.pct &&
          high.pct < edge.pct;
        covTier = {
          nomPct,
          high: Boolean(high),
          highPct: high ? high.pct : NaN,
          highText: high ? high.text : "",
          edge: Boolean(edge),
          edgePct: edge ? edge.pct : NaN,
          edgeText: edge ? edge.text : "",
          nominal: nominal != null,
          monotonic
        };
      } catch {}
      check(
        "three.cov-tier-cycle",
        Boolean(covTier && covTier.high && covTier.edge && covTier.nominal && covTier.monotonic),
        covTier
          ? `high=${covTier.highPct}% (${covTier.highText}) nom=${covTier.nomPct}% edge=${covTier.edgePct}% (${covTier.edgeText}) monotonic=${covTier.monotonic} returnedToNominal=${covTier.nominal}`
          : ".scene-3d-heat-coverage cov-tier cycle interaction failed"
      );
    }

    {
      let clearWalls = null;
      try {
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 });
        await sleep(300);
        const wallCount = () =>
          page.evaluate(() => document.querySelectorAll(".wall-card").length);
        const before = await wallCount();
        const clearBtn = page.locator('button[phx-click="clear_walls"]').first();
        await clearBtn.scrollIntoViewIfNeeded().catch(() => {});
        await clearBtn.click({ timeout: 5000 });
        const cleared = await waitFor(
          async () => ((await wallCount()) === 0 ? true : null),
          10000
        );
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 });
        await page.locator('button[phx-click="undo"]').first().click({ timeout: 5000 });
        const restored = await waitFor(
          async () => ((await wallCount()) === before ? true : null),
          10000
        );
        clearWalls = { before, cleared: Boolean(cleared), restored: Boolean(restored) };
      } catch {}
      check(
        "scene.clear-walls-undo",
        Boolean(clearWalls && clearWalls.before > 0 && clearWalls.cleared && clearWalls.restored),
        clearWalls
          ? `wallsBefore=${clearWalls.before} cleared=${clearWalls.cleared} restoredAfterUndo=${clearWalls.restored}`
          : "clear_walls / undo interaction failed"
      );
    }

    {
      let warehouseLab = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 });
        const orbitBtn = page.locator('button[phx-click="scenario"][phx-value-id="orbit"]').first();
        await orbitBtn.click({ timeout: 5000 });
        await waitForScenario(page, "orbit", "Orbit + corner walls");
        const menu = page.locator("[data-lab-menu]").first();
        await menu.scrollIntoViewIfNeeded().catch(() => {});
        await menu.click({ timeout: 5000 });
        const popoverVisible = await waitFor(
          () =>
            page.evaluate(() => {
              const pop = document.querySelector("[data-lab-popover]");
              return !!pop && !pop.hidden && !!pop.querySelector('[data-lab-item="warehouse-metal"]');
            }),
          5000
        );
        await page.locator('[data-lab-item="warehouse-metal"]').first().click({ timeout: 5000 });
        const activated = Boolean(await waitForScenario(page, "warehouse", "Metal warehouse"));
        const snrApplied = await waitFor(
          () =>
            page.evaluate(() => {
              const legend = document.querySelector(".scene-3d-heat-legend");
              return legend && legend.dataset.heatMetric === "snr";
            }),
          5000
        );
        warehouseLab = {
          popoverVisible: Boolean(popoverVisible),
          activated,
          snrApplied: Boolean(snrApplied)
        };
      } catch {}
      check(
        "lab.warehouse-metal",
        Boolean(warehouseLab && warehouseLab.popoverVisible && warehouseLab.activated && warehouseLab.snrApplied),
        warehouseLab
          ? `popoverVisible=${warehouseLab.popoverVisible} warehouseActive=${warehouseLab.activated} snrHeatmap=${warehouseLab.snrApplied}`
          : "[data-lab-menu]/[data-lab-popover] warehouse-metal lab interaction failed"
      );
    }

    {
      let modulation = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 });
        const disclosure = page.locator(".rf-disclosure").first();
        const isOpen = await disclosure.evaluate((el) => el.open === true).catch(() => false);
        if (!isOpen) {
          await disclosure.locator("summary").first().click({ timeout: 5000 }).catch(() => {});
        }
        await page.locator("#modulation-select").first().selectOption("qam16", { timeout: 5000 });
        const health = await waitFor(
          () =>
            page.evaluate(() => {
              const hud = document.querySelector("[data-link-hud]");
              const badge =
                document.querySelector('[data-chart-badge="constellation"]')?.textContent || "";
              const hudText = hud ? hud.textContent || "" : "";
              return hudText.includes("16-QAM") && badge.includes("16-QAM")
                ? { hud: hudText.trim(), badge: badge.trim() }
                : null;
            }),
          10000
        );
        modulation = health
          ? { hud: health.hud, badge: health.badge }
          : { hud: "", badge: "" };
      } catch {}
      await page
        .locator("#modulation-select")
        .first()
        .selectOption("qpsk", { timeout: 5000 })
        .catch(() => {});
      check(
        "dsp.modulation-qam16",
        Boolean(modulation && modulation.hud.includes("16-QAM") && modulation.badge.includes("16-QAM")),
        modulation && modulation.hud
          ? `hud="${modulation.hud}" badge="${modulation.badge}"`
          : "[data-link-hud] and constellation badge did not include 16-QAM after selecting qam16"
      );
    }

    {
      let modulation = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 });
        const disclosure = page.locator(".rf-disclosure").first();
        const isOpen = await disclosure.evaluate((el) => el.open === true).catch(() => false);
        if (!isOpen) {
          await disclosure.locator("summary").first().click({ timeout: 5000 }).catch(() => {});
        }
        await page.locator("#modulation-select").first().selectOption("auto", { timeout: 5000 });
        const health = await waitFor(
          () =>
            page.evaluate(() => {
              const hud = document.querySelector("[data-link-hud]");
              const badge =
                document.querySelector('[data-chart-badge="constellation"]')?.textContent || "";
              const hudText = hud ? hud.textContent || "" : "";
              return hudText.includes("AMC · ") && badge.includes("AMC · ")
                ? { hud: hudText.trim(), badge: badge.trim() }
                : null;
            }),
          10000
        );
        modulation = health
          ? { hud: health.hud, badge: health.badge }
          : { hud: "", badge: "" };
      } catch {}
      await page
        .locator("#modulation-select")
        .first()
        .selectOption("qpsk", { timeout: 5000 })
        .catch(() => {});
      check(
        "dsp.modulation-amc",
        Boolean(modulation && modulation.hud.includes("AMC · ") && modulation.badge.includes("AMC · ")),
        modulation && modulation.hud
          ? `hud="${modulation.hud}" badge="${modulation.badge}"`
          : "[data-link-hud] and constellation badge did not include AMC · after selecting auto"
      );
    }

    {
      let observed = null;
      try {
        const select = page.locator("#modulation-select").first();
        await select.selectOption("auto", { timeout: 5000 });
        observed = await waitFor(() => page.evaluate(() => {
          const radio = window.lastFrame?.metrics?.radio;
          if (radio?.requested_modulation !== "auto" || radio.power_unit !== "dBm") return null;
          const read = (selector) => document.querySelector(selector)?.textContent?.trim();
          const observed = read("[data-lb-rx]");
          const estimate = read("[data-lb-clean]");
          const paths = read("[data-lb-path-power]");
          const selection = read("[data-lb-selection]");
          const windowText = read("[data-lb-window]");
          if (selection !== `${radio.selection_snr_db?.toFixed(2)} dB`) return null;
          if (observed !== `${radio.observed_block_power?.toFixed(2)} dBm`) return null;
          if (estimate !== `${radio.expected_clean_signal_power?.toFixed(2)} dBm`) return null;
          if (paths !== `${radio.path_power_sum?.toFixed(2)} dBm`) return null;
          if (!windowText?.startsWith("128 samples")) return null;
          return { observed, estimate, paths, selection, windowText };
        }), 5000, 100);
        await select.selectOption("qpsk", { timeout: 5000 });
      } catch {}
      check(
        "rf.separate-measurements",
        observed !== null,
        observed ? JSON.stringify(observed) : "Link Budget did not show the model's separate power and Auto SNR values"
      );
    }

    {
      let addTx = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        const whBtn = page.locator('button[phx-click="scenario"][phx-value-id="warehouse"]').first();
        await whBtn.scrollIntoViewIfNeeded().catch(() => {});
        await whBtn.click({ timeout: 5000 }).catch(() => {});
        await waitForScenario(page, "warehouse", "Metal warehouse");
        await sleep(500);
        const readCov = () =>
          page.evaluate(() => {
            const el = document.querySelector("[data-heat-coverage-pct]");
            const raw = el ? el.getAttribute("data-heat-coverage-pct") : null;
            return raw == null ? NaN : Number(raw);
          });
        const covBeforeResult = await waitFor(
          async () => {
            const pct = await readCov();
            return Number.isFinite(pct) ? { pct } : null;
          },
          10000
        );
        const covBefore = covBeforeResult ? covBeforeResult.pct : null;
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 });
        await sleep(300);
        const addBtn = page.locator('button[phx-click="add_tx"]').first();
        await addBtn.scrollIntoViewIfNeeded().catch(() => {});
        await addBtn.click({ timeout: 5000 });
        const boosted = await waitFor(
          async () => {
            const removeCount = await page
              .locator('button[phx-click="remove_tx"][phx-value-id="tx2"]')
              .count()
              .catch(() => 0);
            if (removeCount === 0) return null;
            const pct = await readCov();
            return covBefore != null && Number.isFinite(pct) && pct > covBefore ? { pct } : null;
          },
          15000
        );
        const covAfter = boosted ? boosted.pct : NaN;
        const removeBtn = page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').first();
        if ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count()) > 0) {
          await removeBtn.click({ timeout: 5000 }).catch(() => {});
        }
        const removed = await waitFor(
          async () =>
            ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count().catch(() => -1)) === 0 ? true : null),
          10000
        );
        addTx = {
          covBefore,
          covAfter,
          added: Boolean(boosted),
          removed: Boolean(removed)
        };
      } catch {}
      check(
        "scene.add-remove-tx",
        Boolean(
          addTx &&
            addTx.covBefore != null &&
            Number.isFinite(addTx.covBefore) &&
            Number.isFinite(addTx.covAfter) &&
            addTx.covAfter > addTx.covBefore &&
            addTx.added &&
            addTx.removed
        ),
        addTx
          ? `covBefore=${addTx.covBefore} covAfter=${addTx.covAfter} added=${addTx.added} removed=${addTx.removed}`
          : "add_tx / remove_tx tx2 interaction failed"
      );
    }

    {
      let multiFresnel = null;
      try {
        const fresnelOn = await page.evaluate(() => document.documentElement.dataset.chronosFresnel === "on");
        if (!fresnelOn) {
          await page.keyboard.press("f");
          await waitFor(
            () => page.evaluate(() => document.documentElement.dataset.chronosFresnel === "on"),
            5000
          );
        }
        const countOf = () =>
          page.evaluate(() => document.documentElement.dataset.chronosFresnelCount);
        const oneTx = await waitFor(
          async () => ((await countOf()) === "1" ? true : null),
          10000
        );
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const addBtn = page.locator('button[phx-click="add_tx"]').first();
        await addBtn.scrollIntoViewIfNeeded().catch(() => {});
        await addBtn.click({ timeout: 5000 });
        const twoTx = await waitFor(
          async () => ((await countOf()) === "2" ? true : null),
          15000
        );
        const removeBtn = page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').first();
        if ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count()) > 0) {
          await removeBtn.click({ timeout: 5000 }).catch(() => {});
        }
        const backToOne = await waitFor(
          async () => ((await countOf()) === "1" ? true : null),
          15000
        );
        multiFresnel = {
          oneTx: Boolean(oneTx),
          twoTx: Boolean(twoTx),
          backToOne: Boolean(backToOne)
        };
      } catch {}
      check(
        "three.multi-fresnel",
        Boolean(multiFresnel && multiFresnel.oneTx && multiFresnel.twoTx && multiFresnel.backToOne),
        multiFresnel
          ? `chronosFresnelCount 1=${multiFresnel.oneTx} 2=${multiFresnel.twoTx} backTo1=${multiFresnel.backToOne}`
          : "chronosFresnelCount did not track 1 -> 2 -> 1 across add_tx / remove_tx tx2"
      );
    }

    {
      let multiApSummary = null;
      try {
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const addBtn = page.locator('button[phx-click="add_tx"]').first();
        await addBtn.scrollIntoViewIfNeeded().catch(() => {});
        await addBtn.click({ timeout: 5000 });
        const addedTx = await waitFor(
          async () =>
            ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count().catch(() => 0)) > 0
              ? true
              : null),
          10000
        );
        // Stay on Scene & Walls: the ray inspector (and [data-ap-summary])
        // lives there, so assert Playwright-visibility on this tab rather
        // than switching to Controls where the panel is hidden.
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 }).catch(() => {});
        await page.evaluate(() => {
          const host = document.querySelector("#ray-inspector");
          const details = host ? host.closest("details") : null;
          if (details && !details.open) details.open = true;
        });
        const summaryVisible = await waitFor(
          async () =>
            ((await page.locator("[data-ap-summary]").isVisible().catch(() => false)) === true ? true : null),
          3000
        );
        const summary = await waitFor(
          () =>
            page.evaluate(() => {
              const el = document.querySelector("[data-ap-summary]:not([hidden])");
              const text = el ? el.textContent || "" : "";
              return text.includes("tx1") && text.includes("tx2") ? { text: text.trim() } : null;
            }),
          3000
        );
        const removeBtn = page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').first();
        if ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count()) > 0) {
          await removeBtn.scrollIntoViewIfNeeded().catch(() => {});
          await removeBtn.click({ timeout: 5000 }).catch(() => {});
        }
        const removed = await waitFor(
          async () =>
            ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count().catch(() => -1)) === 0 ? true : null),
          10000
        );
        const hiddenAgain = await waitFor(
          () =>
            page.evaluate(() => {
              const el = document.querySelector("[data-ap-summary]");
              return el && (el.hidden || el.hasAttribute("hidden")) ? true : null;
            }),
          10000
        );
        const summaryVisibleAfterRemove = await waitFor(
          async () =>
            ((await page.locator("[data-ap-summary]").isVisible().catch(() => true)) === false ? true : null),
          3000
        );
        multiApSummary = {
          added: Boolean(addedTx),
          shown: Boolean(summary) && Boolean(summaryVisible),
          summaryText: summary ? summary.text : "",
          removed: Boolean(removed),
          hiddenAgain: Boolean(hiddenAgain) && Boolean(summaryVisibleAfterRemove)
        };
      } catch {}
      check(
        "rail.multi-ap-summary",
        Boolean(
          multiApSummary &&
            multiApSummary.added &&
            multiApSummary.shown &&
            multiApSummary.removed &&
            multiApSummary.hiddenAgain
        ),
        multiApSummary
          ? `added=${multiApSummary.added} shown=${multiApSummary.shown} (Playwright-visible on Scene & Walls; hidden again after remove) summary="${multiApSummary.summaryText}" removed=${multiApSummary.removed} hiddenAgain=${multiApSummary.hiddenAgain}`
          : "[data-ap-summary] was not Playwright-visible on Scene & Walls listing tx1 and tx2 after add_tx, or did not hide after remove_tx tx2"
      );
    }

    {
      let floorplanTemplate = null;
      try {
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 });
        await sleep(300);
        const wallIds = () =>
          page.evaluate(() =>
            [...document.querySelectorAll('[id^="wall-card-"]')].map((c) => c.id).sort()
          );
        const idsMatch = (a, b) =>
          Array.isArray(a) &&
          Array.isArray(b) &&
          a.length === b.length &&
          a.every((id, i) => id === b[i]);
        const beforeIds = await wallIds();
        const officeBtn = page.locator('[data-template="office"]').first();
        await officeBtn.scrollIntoViewIfNeeded().catch(() => {});
        await officeBtn.click({ timeout: 5000 });
        const applied = await waitFor(
          async () => {
            const ids = await wallIds();
            return ids.length === 3 && !idsMatch(ids, beforeIds) ? { ids } : null;
          },
          10000
        );
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 });
        await page.locator('button[phx-click="undo"]').first().click({ timeout: 5000 });
        const restored = Boolean(
          await waitFor(
            async () => (idsMatch(await wallIds(), beforeIds) ? true : null),
            10000
          )
        );
        floorplanTemplate = {
          before: beforeIds.length,
          applied: Boolean(applied),
          restored
        };
      } catch {}
      check(
        "scene.floorplan-template",
        Boolean(
          floorplanTemplate &&
            floorplanTemplate.before != null &&
            floorplanTemplate.applied &&
            floorplanTemplate.restored
        ),
        floorplanTemplate
          ? `wallsBefore=${floorplanTemplate.before} officeApplied3=${floorplanTemplate.applied} restoredAfterUndo=${floorplanTemplate.restored}`
          : "[data-template=\"office\"] floorplan template interaction failed"
      );
    }

    {
      let clip = null;
      try {
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        let view3dBtn = page.locator('[data-view="3d"]').first();
        if ((await view3dBtn.count()) === 0) {
          view3dBtn = page
            .locator('button[phx-click="view_mode"][phx-value-mode="three_d"]')
            .first();
        }
        await view3dBtn.click({ timeout: 5000 }).catch(() => {});
        await sleep(600);
        clip = await page.evaluate(() => {
          const rectOf = (sel) => {
            const el = document.querySelector(sel);
            return el ? el.getBoundingClientRect() : null;
          };
          const rail = rectOf(".rail, aside.sidebar, .side");
          const scenePanel = rectOf(".panel.scene-panel");
          const telemetryPanel = rectOf(".panel.telemetry");
          const stage3d = rectOf("#sim-3d, .scene-3d");
          const craftHud = rectOf(".scene-3d-craft-hud");
          const rayHud = rectOf(".scene-3d-hud");
          const fmt = (r) =>
            r
              ? `left=${Math.round(r.left)} right=${Math.round(r.right)} top=${Math.round(r.top)} bottom=${Math.round(r.bottom)}`
              : "missing";
          const visible = (r) => Boolean(r && r.width > 0 && r.height > 0);
          const ok1 = visible(rail) && visible(scenePanel) && scenePanel.right <= rail.left + 2;
          const ok2 = visible(rail) && visible(telemetryPanel) && telemetryPanel.right <= rail.left + 2;
          const ok3 = visible(stage3d) && visible(craftHud) && craftHud.right <= stage3d.right + 2;
          const ok4 =
            visible(rayHud) &&
            visible(craftHud) &&
            (rayHud.bottom <= craftHud.top + 2 ||
              rayHud.top >= craftHud.bottom - 2 ||
              rayHud.right <= craftHud.left + 2);
          return {
            pass: ok1 && ok2 && ok3 && ok4,
            detail:
              `scene<=rail:${ok1} telemetry<=rail:${ok2} craft<=stage:${ok3} hudNoOverlap:${ok4} ` +
              `rail[${fmt(rail)}] scene[${fmt(scenePanel)}] telemetry[${fmt(telemetryPanel)}] ` +
              `stage[${fmt(stage3d)}] craftHud[${fmt(craftHud)}] rayHud[${fmt(rayHud)}]`
          };
        });
      } catch {}
      check(
        "desktop.no-stage-clip",
        Boolean(clip && clip.pass),
        clip
          ? clip.detail
          : "desktop.no-stage-clip layout evaluation failed"
      );
    }

    {
      let lb = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        const readGrid = () =>
          page.evaluate(() => {
            const grid = document.getElementById("link-budget-grid");
            if (!grid) return null;
            const read = (sel) => {
              const el = grid.querySelector(sel);
              return el ? (el.textContent || "").trim() : "";
            };
            return {
              tx: read("[data-lb-tx]"),
              fspl: read("[data-lb-fspl]"),
              excess: read("[data-lb-excess]"),
              rx: read("[data-lb-rx]"),
              noise: read("[data-lb-noise]"),
              snr: read("[data-lb-snr]"),
              req: read("[data-lb-req]"),
              margin: read("[data-lb-margin]")
            };
          });
        lb = await waitFor(
          async () => {
            const vals = await readGrid().catch(() => null);
            if (!vals) return null;
            const ok = [vals.tx, vals.fspl, vals.rx, vals.noise, vals.snr, vals.margin].every(
              (v) => typeof v === "string" && v.includes("dB") && !v.includes("—") && !v.includes("NaN")
            );
            return ok ? vals : null;
          },
          3000,
          100
        );
        if (!lb) lb = await readGrid().catch(() => null);
      } catch {}
      const lbOk = Boolean(
        lb &&
          [lb.tx, lb.fspl, lb.rx, lb.noise, lb.snr, lb.margin].every(
            (v) => typeof v === "string" && v.includes("dB") && !v.includes("—") && !v.includes("NaN")
          )
      );
      check(
        "controls.link-budget-breakdown",
        lbOk,
        lb
          ? `TX=${lb.tx} FSPL=${lb.fspl} Excess=${lb.excess} RX=${lb.rx} Noise=${lb.noise} SNR=${lb.snr} Margin=${lb.margin}`
          : "#link-budget-grid [data-lb-*] readouts did not populate with dB values"
      );
    }

    {
      let highlight = null;
      try {
        const sceneTab = page.locator('[data-rail-tab="scene"]').first();
        await sceneTab.scrollIntoViewIfNeeded().catch(() => {});
        await sceneTab.click({ timeout: 5000 });
        await sleep(300);
        await page.evaluate(() => {
          const host = document.querySelector("#ray-inspector");
          const details = host
            ? host.closest("details")
            : document.querySelector("[data-ray-rows]")?.closest("details");
          if (details && !details.open) details.open = true;
        });
        const row = page.locator("[data-ray-rows] tr[data-ray-idx]").first();
        await row.scrollIntoViewIfNeeded().catch(() => {});
        const idx =
          (await row.getAttribute("data-ray-idx").catch(() => null)) || "0";
        await row.click({ timeout: 5000 });
        const locked = await waitFor(
          () =>
            page.evaluate(() => {
              const selected = document.querySelector('[data-ray-rows] tr[aria-selected="true"]');
              return selected && document.documentElement.dataset.chronosHighlightedRay === selected.dataset.rayIdx;
            }),
          2000,
          100
        );
        const selectedRow = page.locator('[data-ray-rows] tr[aria-selected="true"]').first();
        await selectedRow.click({ timeout: 5000 });
        const menu = page.locator("[data-lab-menu]").first();
        await menu.hover({ timeout: 5000 });
        await menu.focus();
        const unlocked = await waitFor(
          () =>
            page.evaluate(() => !document.querySelector('[data-ray-rows] tr[aria-selected="true"]') &&
              document.documentElement.dataset.chronosHighlightedRay === ""),
          2000,
          100
        );
        await menu.click({ timeout: 5000 });
        const labExists = await waitFor(
          () =>
            page.evaluate(() => {
              const pop = document.querySelector("[data-lab-popover]");
              return !!pop && !!pop.querySelector('[data-lab-item="multi-ap-survey"]');
            }),
          5000
        );
        await page.keyboard.press("Escape");
        highlight = {
          idx,
          locked: Boolean(locked),
          unlocked: Boolean(unlocked),
          labExists: Boolean(labExists)
        };
        const controlsTab = page.locator('[data-rail-tab="controls"]').first();
        await controlsTab.scrollIntoViewIfNeeded().catch(() => {});
        await controlsTab.click({ timeout: 5000 }).catch(() => {});
      } catch {}
      check(
        "rail.ray-highlight",
        Boolean(highlight && highlight.locked && highlight.unlocked && highlight.labExists),
        highlight
          ? `data-ray-idx=${highlight.idx} locked=${highlight.locked} unlocked=${highlight.unlocked} [data-lab-item="multi-ap-survey"]=${highlight.labExists}`
          : '[data-ray-rows] tr[data-ray-idx] click did not set/clear chronosHighlightedRay, or [data-lab-item="multi-ap-survey"] missing'
      );
    }

    {
      let baselineCov = null;
      let coverageError = null;
      let resumeAfterPin = false;
      const transport = page.getByRole("group", { name: "Simulation transport" }).first();
      const pause = transport.getByRole("button", { name: "Pause", exact: true });
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        const whBtn = page.locator('button[phx-click="scenario"][phx-value-id="warehouse"]').first();
        await whBtn.scrollIntoViewIfNeeded().catch(() => {});
        await whBtn.click({ timeout: 5000 }).catch(() => {});
        const warehouseActive = Boolean(await waitForScenario(page, "warehouse", "Metal warehouse"));
        await sleep(300);
        const heatSelect = page.locator("#sim-3d .heat-metric-select").first();
        if ((await heatSelect.count().catch(() => 0)) > 0) {
          await heatSelect.selectOption("snr", { timeout: 5000 }).catch(() => {});
          await waitFor(
            () => page.evaluate(() => document.documentElement.dataset.chronosHeatMetric === "snr"),
            3000
          );
        }
        const heatMetric =
          (await page
            .evaluate(() => document.documentElement.dataset.chronosHeatMetric || "")
            .catch(() => "")) || "(current RSSI/SNR)";
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        resumeAfterPin = await pause.isVisible();
        if (resumeAfterPin) await pause.click();
        await transport.getByRole("button", { name: "Play", exact: true }).waitFor({ timeout: 5000 });
        await page.waitForFunction(() => {
          const frame = window.lastFrame;
          const coverage = window.__chronosCoverageState;
          const pin = document.querySelector('button[phx-click="pin_baseline"]');
          return frame?.frame_revision && coverage?.frameRevision === frame.frame_revision &&
            Number(pin?.getAttribute("phx-value-frame_revision")) === frame.frame_revision;
        }, { timeout: 5000 });
        const covBefore = Number(
          await page
            .evaluate(() => document.querySelector("[data-heat-coverage-pct]")?.dataset.heatCoveragePct)
            .catch(() => NaN)
        );
        await transport.getByRole("button", { name: "Pin baseline", exact: true }).click({ timeout: 5000 });
        await transport.getByRole("button", { name: "Clear baseline", exact: true })
          .waitFor({ timeout: 5000 });
        await page.waitForFunction(() =>
          window.__chronosBaselineCov?.frameRevision === window.lastFrame?.frame_revision &&
          window.lastFrame?.frame_revision != null
        );
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 });
        const addBtn = page.locator('button[phx-click="add_tx"]').first();
        await addBtn.scrollIntoViewIfNeeded().catch(() => {});
        await addBtn.click({ timeout: 5000 });
        const deltaInfo = await waitFor(
          () =>
            page.evaluate(() => {
              const delta = Number(document.documentElement.dataset.chronosCovDelta);
              const el = document.querySelector("[data-heat-cov-delta]");
              const text = el ? el.textContent || "" : "";
              return Number.isFinite(delta) && delta > 0 && text.includes("+")
                ? { delta, text: text.trim() }
                : null;
            }),
          4000,
          100
        );
        const deltaRaw = deltaInfo
          ? String(deltaInfo.delta)
          : await page
              .evaluate(() => document.documentElement.dataset.chronosCovDelta || "")
              .catch(() => "");
        const deltaText = deltaInfo ? deltaInfo.text : "";
        const covAfter = Number(
          await page
            .evaluate(() => document.querySelector("[data-heat-coverage-pct]")?.dataset.heatCoveragePct)
            .catch(() => NaN)
        );
        const expectedDelta = covAfter - covBefore;
        const deltaMatches =
          Number.isFinite(covBefore) &&
          Number.isFinite(covAfter) &&
          Number.isFinite(Number(deltaRaw)) &&
          Math.abs(Number(deltaRaw) - expectedDelta) <= 0.2 &&
          deltaText.includes(`+${expectedDelta.toFixed(1)}%`);
        const removeBtn = page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').first();
        if ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count().catch(() => 0)) > 0) {
          await removeBtn.click({ timeout: 5000 }).catch(() => {});
        }
        const removed = await waitFor(
          async () =>
            ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count().catch(() => -1)) === 0
              ? true
              : null),
          5000
        );
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        await transport.getByRole("button", { name: "Clear baseline", exact: true }).click({ timeout: 5000 });
        const cleared = await waitFor(
          () =>
            page.evaluate(
              () =>
                document.documentElement.dataset.chronosCovDelta === "" &&
                document.querySelector("[data-heat-cov-delta]") === null
            ),
          2000,
          100
        );
        baselineCov = {
          warehouseActive,
          heatMetric,
          delta: deltaRaw,
          deltaText,
          covBefore,
          covAfter,
          expectedDelta,
          deltaMatches,
          removed: Boolean(removed),
          cleared: Boolean(cleared)
        };
      } catch (error) {
        coverageError = String(error).split("\n")[0];
      } finally {
        if (resumeAfterPin) {
          await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
          const play = transport.getByRole("button", { name: "Play", exact: true });
          if (await play.isVisible()) await play.click({ timeout: 5000 }).catch(() => {});
        }
      }
      check(
        "three.baseline-cov-delta",
        Boolean(
          baselineCov &&
            baselineCov.warehouseActive &&
            Number(baselineCov.delta) > 0 &&
            baselineCov.deltaText.includes("+") &&
            baselineCov.deltaMatches &&
            baselineCov.cleared
        ),
        baselineCov
          ? `warehouse=${baselineCov.warehouseActive} heatMetric=${baselineCov.heatMetric} chronosCovDelta=${baselineCov.delta} expectedDelta=${baselineCov.expectedDelta} covBefore=${baselineCov.covBefore} covAfter=${baselineCov.covAfter} deltaMatches=${baselineCov.deltaMatches} [data-heat-cov-delta]="${baselineCov.deltaText}" removedTx2=${baselineCov.removed} cleared=${baselineCov.cleared}`
          : (coverageError || "Pin, Add TX, or Clear did not complete.")
      );
    }

    {
      let handoff = null;
      try {
        const readHandoffCells = () =>
          page.evaluate(
            () => Number(document.documentElement.dataset.chronosHandoffCells || "0")
          );
        const beforeCells = await readHandoffCells().catch(() => NaN);
        const sceneTab = page.locator('[data-rail-tab="scene"]').first();
        await sceneTab.scrollIntoViewIfNeeded().catch(() => {});
        await sceneTab.click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const addBtn = page.locator('button[phx-click="add_tx"]').first();
        await addBtn.scrollIntoViewIfNeeded().catch(() => {});
        await addBtn.click({ timeout: 5000 });
        await waitFor(
          () =>
            page.evaluate(
              () => Number(document.documentElement.dataset.chronosHandoffCells || "0") > 20
            ),
          4000,
          100
        );
        const afterAddCells = await readHandoffCells().catch(() => NaN);
        const topDownBtn = page.locator('button[phx-click="view_mode"][phx-value-mode="top_down"]').first();
        await topDownBtn.scrollIntoViewIfNeeded().catch(() => {});
        await topDownBtn.click({ timeout: 5000 }).catch(() => {});
        await waitFor(
          () =>
            page.evaluate(
              () => Number(document.documentElement.dataset.chronosHandoffCells || "0") > 20
            ),
          3000,
          100
        );
        const afterAdd2dCells = await readHandoffCells().catch(() => NaN);
        const back3dBtn = page.locator('button[phx-click="view_mode"][phx-value-mode="three_d"]').first();
        await back3dBtn.scrollIntoViewIfNeeded().catch(() => {});
        await back3dBtn.click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const removeBtn = page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').first();
        if ((await page.locator('button[phx-click="remove_tx"][phx-value-id="tx2"]').count().catch(() => 0)) > 0) {
          await removeBtn.click({ timeout: 5000 }).catch(() => {});
        }
        await waitFor(
          () =>
            page.evaluate(
              () => document.documentElement.dataset.chronosHandoffCells === "0"
            ),
          4000,
          100
        );
        const afterRemoveCells = await readHandoffCells().catch(() => NaN);
        handoff = { beforeCells, afterAddCells, afterAdd2dCells, afterRemoveCells };
      } catch {}
      check(
        "three.handoff-boundary",
        Boolean(
          handoff &&
            handoff.beforeCells === 0 &&
            handoff.afterAddCells > 20 &&
            handoff.afterAdd2dCells > 20 &&
            handoff.afterRemoveCells === 0
        ),
        handoff
          ? `chronosHandoffCells before=${handoff.beforeCells} afterAdd=${handoff.afterAddCells} afterAdd2d=${handoff.afterAdd2dCells} afterRemove=${handoff.afterRemoveCells}`
          : "chronosHandoffCells dataset did not go 0 -> >20 (add tx2) -> 0 (remove tx2) in Metal warehouse"
      );
    }

    {
      let wallSelectionSync = null;
      try {
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        await waitFor(
          async () =>
            ((await page.locator('[id^="wall-card-"]').count().catch(() => 0)) > 0 ? true : null),
          5000,
          100
        );
        const card = page.locator('[id^="wall-card-"]').first();
        const cardId = await card.getAttribute("id").catch(() => null);
        const expectedWallId = cardId ? cardId.replace(/^wall-card-/, "") : "";
        wallSelectionSync = {
          cardId: cardId || "",
          expectedWallId,
          selected: false,
          cleared: false
        };
        if (cardId) {
          await card.scrollIntoViewIfNeeded().catch(() => {});
          try {
            await card.locator("[data-select-wall]").first().click({ timeout: 5000 });
          } catch {
            await card.click({ timeout: 5000, position: { x: 20, y: 12 } });
          }
          const selected = await waitFor(
            () =>
              page.evaluate(
                ([expectedId, id]) =>
                  document.documentElement.dataset.chronosSelectedWall === expectedId &&
                  document.documentElement.dataset.chronos3dSelectedWall === expectedId &&
                  document.documentElement.dataset.chronos2dSelectedWall === expectedId &&
                  document
                    .querySelector(`#${CSS.escape(id)} [data-select-wall]`)
                    ?.getAttribute("aria-pressed") === "true" &&
                  document.getElementById(id)?.classList.contains("is-selected") === true,
                [expectedWallId, cardId]
              ),
            2000,
            100
          );
          await page.keyboard.press("Escape");
          const cleared = await waitFor(
            () =>
              page.evaluate(
                (id) =>
                  document.documentElement.dataset.chronosSelectedWall === "" &&
                  document.documentElement.dataset.chronos3dSelectedWall === "" &&
                  document.documentElement.dataset.chronos2dSelectedWall === "" &&
                  document
                    .querySelector(`#${CSS.escape(id)} [data-select-wall]`)
                    ?.getAttribute("aria-pressed") === "false" &&
                  !document.getElementById(id)?.classList.contains("is-selected"),
                cardId
              ),
            2000,
            100
          );
          wallSelectionSync.selected = Boolean(selected);
          wallSelectionSync.cleared = Boolean(cleared);
        }
      } catch {}
      check(
        "scene.wall-selection-sync",
        Boolean(
          wallSelectionSync &&
            wallSelectionSync.cardId &&
            wallSelectionSync.expectedWallId &&
            wallSelectionSync.selected &&
            wallSelectionSync.cleared
        ),
        wallSelectionSync && wallSelectionSync.cardId
          ? `card="${wallSelectionSync.cardId}" expectedWallId=${wallSelectionSync.expectedWallId} selected=${wallSelectionSync.selected} cleared=${wallSelectionSync.cleared}`
          : "first wall card click did not set chronosSelectedWall/is-selected, or Escape did not clear it"
      );
    }

    {
      let bandwidth = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const disclosure = page.locator("details.advanced-rf, details.rf-disclosure").first();
        const isOpen = await disclosure.evaluate((el) => el.open === true).catch(() => false);
        if (!isOpen) {
          await disclosure.locator("summary").first().click({ timeout: 5000 }).catch(() => {});
          await sleep(300);
        }
        const ofBtn = page.locator('button[phx-click="scenario"][phx-value-id="open_field"]').first();
        await ofBtn.scrollIntoViewIfNeeded().catch(() => {});
        await ofBtn.click({ timeout: 5000 }).catch(() => {});
        await waitForScenario(page, "open_field", "Open field").catch(() => null);
        const select = page.locator("#bandwidth-select").first();
        await select.scrollIntoViewIfNeeded().catch(() => {});
        await select.selectOption("100000000", { timeout: 5000 });
        await waitFor(
          () =>
            page.evaluate(
              () => window.lastFrame?.metrics?.bandwidth_hz === 100000000
            ),
          10000
        );
        const readMbps = () =>
          page.evaluate(() => {
            const el = document.querySelector("[data-link-hud] [data-hud-capacity]");
            const text = el ? el.textContent || "" : "";
            const m = text.match(/([0-9]+(?:\.[0-9]+)?)\s*Mbps/);
            return m ? parseFloat(m[1]) : null;
          });
        const mbps100 = await waitFor(
          async () => {
            const v = await readMbps();
            return v != null && Number.isFinite(v) && v > 0 ? v : null;
          },
          10000
        );
        await select.selectOption("20000000", { timeout: 5000 });
        await waitFor(
          () =>
            page.evaluate(
              () => window.lastFrame?.metrics?.bandwidth_hz === 20000000
            ),
          10000
        );
        const mbps20 = await waitFor(
          async () => {
            const v = await readMbps();
            return v != null && mbps100 != null && v < mbps100 * 0.5 ? v : null;
          },
          3000,
          100
        );
        bandwidth = {
          mbps100: mbps100 ?? null,
          mbps20: mbps20 ?? (await readMbps().catch(() => null))
        };
        await select.selectOption("100000000", { timeout: 5000 }).catch(() => {});
      } catch {}
      check(
        "rf.channel-bandwidth",
        Boolean(
          bandwidth &&
            bandwidth.mbps100 > 0 &&
            bandwidth.mbps20 > 0 &&
            bandwidth.mbps20 < bandwidth.mbps100 * 0.5
        ),
        bandwidth
          ? `Mbps@100MHz=${bandwidth.mbps100} Mbps@20MHz=${bandwidth.mbps20}`
          : "#bandwidth-select 100MHz -> 20MHz did not drop [data-link-hud] capacity below 50%"
      );
    }

    {
      let cableCopy = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const disclosure = page.locator("details.advanced-rf, details.rf-disclosure").first();
        const isOpen = await disclosure.evaluate((el) => el.open === true).catch(() => false);
        if (!isOpen) {
          await disclosure.locator("summary").first().click({ timeout: 5000 }).catch(() => {});
          await sleep(300);
        }
        const beforeLoss = await page
          .evaluate(() => window.lastFrame?.metrics?.cable_loss_db ?? null)
          .catch(() => null);
        const slider = page.locator("#cable-loss-slider").first();
        await slider.scrollIntoViewIfNeeded().catch(() => {});
        await slider.fill("8", { timeout: 5000 }).catch(() => {});
        await slider
          .evaluate((el) => {
            el.value = "8";
            el.dispatchEvent(new Event("input", { bubbles: true }));
            el.dispatchEvent(new Event("change", { bubbles: true }));
          })
          .catch(() => {});
        const got8 = await waitFor(
          () => page.evaluate(() => window.lastFrame?.metrics?.cable_loss_db === 8),
          3000,
          100
        );
        const copyBtn = page.locator('[data-action="copy-link-budget"]').first();
        await copyBtn.scrollIntoViewIfNeeded().catch(() => {});
        // Spy on the actual clipboard write so the test verifies the exact
        // string handed to navigator.clipboard.writeText (headless Chromium
        // may reject or silently drop the real write), while still calling
        // through to the original implementation when present.
        await page
          .evaluate(() => {
            window.__chronosClipboardWrites = [];
            const clipboard = navigator.clipboard;
            const original =
              clipboard && typeof clipboard.writeText === "function"
                ? clipboard.writeText.bind(clipboard)
                : null;
            const spy = async (text) => {
              window.__chronosClipboardWrites.push(String(text));
              if (original) {
                try {
                  return await original(text);
                } catch {
                  return undefined;
                }
              }
              return undefined;
            };
            window.__chronosClipboardSpy = spy;
            try {
              if (clipboard) clipboard.writeText = spy;
            } catch {}
            if (!clipboard || clipboard.writeText !== spy) {
              try {
                Object.defineProperty(navigator, "clipboard", {
                  value: { writeText: spy },
                  configurable: true,
                  writable: true
                });
              } catch {}
            }
          })
          .catch(() => {});
        await copyBtn.click({ timeout: 5000 }).catch(() => {});
        const copied = await waitFor(
          () =>
            page.evaluate(() => {
              const writes = window.__chronosClipboardWrites || [];
              const text = writes.length ? String(writes[writes.length - 1]) : "";
              return (
                text.includes("TX Power") &&
                text.includes("Cable Loss") &&
                text.includes("8.0 dB") &&
                text.includes("Fade Margin")
              );
            }),
          2000,
          100
        );
        const panelOpen = await page
          .evaluate(() => {
            const el = document.querySelector("details[data-link-budget-panel]");
            return !!el && el.open === true;
          })
          .catch(() => false);
        // Restore the default cable loss (2 dB).
        await slider
          .evaluate((el) => {
            el.value = "2";
            el.dispatchEvent(new Event("input", { bubbles: true }));
            el.dispatchEvent(new Event("change", { bubbles: true }));
          })
          .catch(() => {});
        cableCopy = {
          beforeLoss,
          lossOk: Boolean(got8),
          copied: Boolean(copied),
          panelOpen: Boolean(panelOpen)
        };
      } catch {}
      check(
        "rf.cable-loss-and-copy",
        Boolean(cableCopy && cableCopy.lossOk && cableCopy.copied && cableCopy.panelOpen),
        cableCopy
          ? `cable_loss_db ${cableCopy.beforeLoss} -> 8 ok=${cableCopy.lossOk} copied=${cableCopy.copied} panelOpen=${cableCopy.panelOpen}`
          : '#cable-loss-slider=8 / [data-action="copy-link-budget"] interaction failed'
      );
    }

    {
      let nfFocus = null;
      try {
        await page.locator('[data-rail-tab="controls"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const disclosure = page.locator("details.advanced-rf, details.rf-disclosure").first();
        const isOpen = await disclosure.evaluate((el) => el.open === true).catch(() => false);
        if (!isOpen) {
          await disclosure.locator("summary").first().click({ timeout: 5000 }).catch(() => {});
          await sleep(300);
        }
        const readFrame = () =>
          page.evaluate(() => {
            const m = window.lastFrame?.metrics || {};
            return {
              noiseFigureDb: m.noise_figure_db ?? null,
              snrDb: m.snr_db ?? null
            };
          });
        const before = await waitFor(async () => {
          const f = await readFrame();
          return f.noiseFigureDb != null && f.snrDb != null ? f : null;
        }, 10000);
        const slider = page.locator("#noise-figure-slider").first();
        await slider.scrollIntoViewIfNeeded().catch(() => {});
        await slider
          .evaluate((el) => {
            el.value = "10";
            el.dispatchEvent(new Event("input", { bubbles: true }));
            el.dispatchEvent(new Event("change", { bubbles: true }));
          })
          .catch(() => {});
        await waitFor(
          () => page.evaluate(() => window.lastFrame?.metrics?.noise_figure_db === 10),
          10000
        );
        const after = await waitFor(async () => {
          const f = await readFrame();
          return f.noiseFigureDb === 10 && f.snrDb != null ? f : null;
        }, 10000);
        await slider
          .evaluate((el) => {
            el.value = "40";
            el.dispatchEvent(new Event("input", { bubbles: true }));
            el.dispatchEvent(new Event("change", { bubbles: true }));
          })
          .catch(() => {});
        await waitFor(
          () => page.evaluate(() => window.lastFrame?.metrics?.noise_figure_db === 40),
          10000
        );
        await page.locator('[data-rail-tab="scene"]').first().click({ timeout: 5000 }).catch(() => {});
        await sleep(300);
        const focusBtn = page.locator('[data-focus-node="rx1"]').first();
        await focusBtn.scrollIntoViewIfNeeded().catch(() => {});
        await focusBtn.click({ timeout: 5000 }).catch(() => {});
        const focusedNode = await waitFor(
          () =>
            page.evaluate(() => {
              // Poll the window marker: a LiveView tick patching #sim-3d can
              // wipe the dataset marker before we read it.
              return window.__chronosFocusedNode === "rx1"
                ? window.__chronosFocusedNode
                : null;
            }),
          5000,
          100
        );
        nfFocus = {
          beforeNf: before?.noiseFigureDb ?? null,
          beforeSnr: before?.snrDb ?? null,
          afterNf: after?.noiseFigureDb ?? null,
          afterSnr: after?.snrDb ?? null,
          snrOk: Boolean(
            before &&
              after &&
              Number.isFinite(Number(before.snrDb)) &&
              Number.isFinite(Number(after.snrDb)) &&
              Number(after.snrDb) > Number(before.snrDb) + 15
          ),
          focusedNode: focusedNode ?? null
        };
      } catch {}
      check(
        "rf.noise-figure-and-focus",
        Boolean(nfFocus && nfFocus.snrOk && nfFocus.focusedNode === "rx1"),
        nfFocus
          ? `noise_figure_db ${nfFocus.beforeNf} -> 10 SNR ${nfFocus.beforeSnr} -> ${nfFocus.afterSnr} dB ok=${nfFocus.snrOk} focusedNode=${nfFocus.focusedNode}`
          : '#noise-figure-slider=10 SNR check / [data-focus-node="rx1"] interaction failed'
      );
    }

    await checkTopDown(page);

    if (OUT_DIR) {
      await page.screenshot({ path: join(OUT_DIR, "e2e_desktop.png"), fullPage: false });
    }
    await desktop.close();

    // --- Tablet session --------------------------------------------------
    const tablet = await browser.newContext({
      viewport: { width: 820, height: 1180 },
      deviceScaleFactor: 1
    });
    const tpage = await tablet.newPage();
    attachErrorCapture(tpage);
    await tpage.goto(URL_ARG, { waitUntil: "load", timeout: 60000 });
    await tpage.waitForSelector("#app-shell", { state: "attached", timeout: 45000 });
    await tpage.waitForSelector("#sim-canvas", { state: "attached", timeout: 45000 });
    await tpage.waitForSelector("#sample-rate", { state: "attached", timeout: 45000 });
    await tpage.waitForSelector("#sim-3d canvas", { timeout: 45000 });
    await sleep(1200);
    await assertNoHorizontalOverflow(tpage, "tablet.no-overflow", "tablet 820x1180");
    if (OUT_DIR) {
      await tpage.screenshot({ path: join(OUT_DIR, "e2e_tablet.png"), fullPage: false });
    }
    await tablet.close();

    // --- Mobile session --------------------------------------------------
    const mobile = await browser.newContext({
      viewport: { width: 390, height: 844 },
      deviceScaleFactor: 1,
      isMobile: true,
      hasTouch: true
    });
    const mpage = await mobile.newPage();
    attachErrorCapture(mpage);
    await mpage.goto(URL_ARG, { waitUntil: "load", timeout: 60000 });
    await mpage.waitForSelector("#app-shell", { state: "attached", timeout: 45000 });
    await mpage.waitForSelector("#sim-canvas", { state: "attached", timeout: 45000 });
    await mpage.waitForSelector("#sample-rate", { state: "attached", timeout: 45000 });
    await mpage.waitForSelector("#sim-3d canvas", { timeout: 45000 });
    await sleep(1200);
    await assertNoHorizontalOverflow(mpage, "mobile.no-overflow", "mobile 390x844");
    if (OUT_DIR) {
      await mpage.screenshot({ path: join(OUT_DIR, "e2e_mobile.png"), fullPage: false });
    }
    await mobile.close();
  } catch (err) {
    summary.fatal = String(err && err.stack ? err.stack : err);
    check("suite.completed", false, `fatal: ${summary.fatal}`);
  } finally {
    await browser.close().catch(() => {});
  }

  const passed = results.filter((r) => r.pass).length;
  const failed = results.filter((r) => !r.pass);
  summary.assertions = { total: results.length, passed, failed: failed.length };
  summary.results = results;
  summary.consoleErrors = errors;
  summary.finishedAt = new Date().toISOString();
  summary.pass = failed.length === 0 && errors.length === 0 && !summary.fatal;

  console.log(JSON.stringify(summary, null, 2));
  if (!summary.pass) {
    console.error(
      `FAIL: ${failed.length} assertion(s) failed, ${errors.length} console/page error(s)` +
        (summary.fatal ? `, fatal error present` : "")
    );
    process.exit(1);
  }
  console.log(`PASS: ${passed}/${results.length} assertions, 0 console/page errors`);
  process.exit(0);
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
