"use strict";

import { SimCanvas } from "./js/sim_canvas.js";
import { ThreeScene } from "./js/three_scene.js";
import { DspCharts, linkHealth } from "./js/dsp_charts.js";

// Undo shortcut (#37): Ctrl/Cmd+Z pushes the same "undo" event as the Undo
// button. Text inputs keep their native undo.
const UndoKeys = {
  mounted() {
    this.onFrame = (frame) => {
      window.lastFrame = frame;
      window.dispatchEvent(new CustomEvent("chronos:frame", { detail: frame }));
    };
    this.handleEvent("sim_frame", this.onFrame);
    this.handleEvent("baseline_pinned", ({ frame_revision: revision, case_name: caseName, tick }) => {
      const accepted = pendingBaseline?.revision === revision ? pendingBaseline : null;
      pendingBaseline = null;
      publishBaselineCoverage(accepted?.coverage ?? null);
      benchViews.baseline = accepted?.view ?? null;
      window.dispatchEvent(new CustomEvent("chronos:bench-baseline", { detail: accepted?.frame ?? null }));
      benchViews.variant = null;
      if (accepted?.view?.focusId === "wall-lab-pin") focusBench("wall-lab-add");
      toast(caseName ? "Pinned " + caseName + " at tick " + tick + "." : "Baseline pinned.");
    });
    this.handleEvent("baseline_pin_rejected", ({ frame_revision: revision }) => {
      if (pendingBaseline?.revision === revision) pendingBaseline = null;
      toast("The frame changed before Pin. Pause and try again.");
    });
    this.handleEvent("baseline_cleared", () => {
      pendingBaseline = null;
      benchViews.baseline = null;
      benchViews.variant = null;
      window.dispatchEvent(new CustomEvent("chronos:bench-baseline", { detail: null }));
      publishBaselineCoverage(null);
      toast("Baseline cleared");
    });
    this.handleEvent("bench_focus", ({ target }) => focusBench(target));
    this.handleEvent("bench_comparison_opened", ({ reused, frame_revision: revision }) => {
      if (!reused) {
        benchViews.variant = pendingBenchCompare?.revision === revision ? pendingBenchCompare.view : null;
      }
      benchCompareTrigger = pendingBenchCompare?.view?.focusId || "bench-open-compare";
      pendingBenchCompare = null;
      focusBench("bench-comparison-title");
    });
    this.handleEvent("bench_comparison_closed", () => focusBench(benchCompareTrigger, "bench-open-compare"));
    this.handleEvent("bench_case_opened", ({ side }) => restoreBenchView(benchViews[side]));
    this.handleEvent("sim_history_reset", () => {
      window.lastFrame = null;
      window.__chronosCoverageState = null;
      window.dispatchEvent(new Event("chronos:timeline-reset"));
    });
    this.onKeyDown = (event) => {
      if (!(event.ctrlKey || event.metaKey) || event.shiftKey || event.altKey) return;
      if (event.key !== "z" && event.key !== "Z") return;
      const target = event.target;
      const tag = target ? target.tagName : "";
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
      if (target && target.isContentEditable) return;
      event.preventDefault();
      this.pushEvent("undo", {});
    };
    window.addEventListener("keydown", this.onKeyDown);
  },
  destroyed() {
    window.removeEventListener("keydown", this.onKeyDown);
  }
};

// Studio chrome: singleton toast, inspector rail tabs, the Cmd-K command
// palette, the shortcut sheet, and global hotkeys. Plain DOM + events only.

// --- Singleton toast -------------------------------------------------------

let toastTimer = null;

function toast(msg) {
  let el = document.getElementById("toast");
  if (!el) {
    el = document.createElement("div");
    el.id = "toast";
    el.className = "toast";
    el.setAttribute("role", "status");
    el.setAttribute("aria-live", "polite");
    document.body.appendChild(el);
  }
  el.textContent = msg;
  el.classList.add("is-on");
  if (toastTimer) window.clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => {
    el.classList.remove("is-on");
  }, 2200);
  return el;
}
window.toast = toast;

// --- Shared helpers --------------------------------------------------------

function isDisabledEl(el) {
  return (
    !!el &&
    (!!el.disabled ||
      (typeof el.hasAttribute === "function" && el.hasAttribute("disabled")) ||
      el.getAttribute("aria-disabled") === "true")
  );
}

function closestFrom(node, selector) {
  let current = node;
  while (current && current.nodeType !== 1) current = current.parentNode;
  return current && typeof current.closest === "function" ? current.closest(selector) : null;
}

function isTyping(event) {
  const target = event ? event.target : null;
  if (!target) return false;
  const tag = target.tagName || "";
  if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return true;
  if (target.isContentEditable) return true;
  if (
    typeof target.closest === "function" &&
    target.closest('[contenteditable="true"], [contenteditable=""]')
  ) {
    return true;
  }
  return false;
}

function clickElement(el) {
  if (!el || isDisabledEl(el)) return false;
  el.click();
  return true;
}

function clickPhx(phxClick) {
  return clickElement(document.querySelector(`[phx-click="${phxClick}"]`));
}

function clickByText(texts) {
  if (!texts || !texts.length) return false;
  const needles = texts.map((t) => t.toLowerCase());
  const candidates = Array.from(
    document.querySelectorAll("button, a, [phx-click], [role='button']")
  ).filter((el) => !isDisabledEl(el));
  const passes = [
    (text) => needles.includes(text),
    (text) => needles.some((n) => text.startsWith(n)),
    (text) => needles.some((n) => text.includes(n))
  ];
  for (const pass of passes) {
    const el = candidates.find((c) => pass((c.textContent || "").trim().toLowerCase()));
    if (el) {
      el.click();
      return true;
    }
  }
  return false;
}

function activate(valueAttrs, values, phxClicks, texts) {
  const vals = Array.isArray(values) ? values : [values];
  for (const value of vals) {
    for (const attr of valueAttrs || []) {
      if (clickElement(document.querySelector(`[${attr}="${value}"]`))) return true;
    }
  }
  for (const phxClick of phxClicks || []) {
    if (clickElement(document.querySelector(`[phx-click="${phxClick}"]`))) return true;
    for (const value of vals) {
      for (const attr of valueAttrs || []) {
        if (clickElement(document.querySelector(`[phx-click="${phxClick}"][${attr}="${value}"]`))) {
          return true;
        }
      }
    }
  }
  return clickByText(texts);
}

function toggleTelemetryFreeze() {
  const btn = document.querySelector("button[data-telemetry-freeze]");
  if (!btn || isDisabledEl(btn)) return false;
  const wasFrozen = btn.getAttribute("aria-pressed") === "true" || btn.classList.contains("is-active");
  btn.click();
  toast(wasFrozen ? "Trace unfrozen" : "Trace frozen");
  return true;
}

function toggleWalkTestRecording() {
  const toggle = document.querySelector('#walk-test [data-walk-action="toggle"]');
  if (!toggle || isDisabledEl(toggle)) return false;
  const wasRecording = toggle.getAttribute("aria-pressed") === "true" || toggle.classList.contains("is-active");
  toggle.click();
  toast(wasRecording ? "Walk-test stopped" : "Walking… recording RX");
  return true;
}

// --- Transport actions (shared by hotkeys and the palette) -----------------

function togglePlayPause() {
  return (
    clickPhx("toggle_play") ||
    clickPhx("play_pause") ||
    clickPhx("toggle_play_pause") ||
    clickByText(["pause", "play"])
  );
}

function stepSimulation() {
  return clickPhx("step") || clickByText(["step"]);
}

function resetSimulation() {
  return clickPhx("reset") || clickByText(["reset"]);
}

function undoLast() {
  if (clickPhx("undo")) return true;
  window.dispatchEvent(
    new KeyboardEvent("keydown", { key: "z", metaKey: true, ctrlKey: true, bubbles: true })
  );
  return false;
}

function revertSimulation() {
  return clickPhx("revert") || clickByText(["revert"]);
}

// --- Camera presets and 3D layer toggles -----------------------------------

function ensureThreeDView() {
  return activate(
    ["phx-value-view", "data-view", "phx-value-mode"],
    "three_d",
    ["set_view", "setView", "view"],
    ["3d view"]
  );
}

function dispatchCamera(preset) {
  const stage = document.getElementById("sim-3d");
  if (!stage) return false;
  const hidden =
    stage.hidden ||
    stage.classList.contains("hidden") ||
    (typeof window.getComputedStyle === "function" &&
      window.getComputedStyle(stage).display === "none");
  if (hidden) ensureThreeDView();
  stage.dispatchEvent(
    new CustomEvent("chronos:camera", { detail: { preset }, bubbles: true })
  );
  return true;
}

function dispatchFocusNode(nodeId) {
  if (!nodeId) return false;
  window.__chronosPendingFocusNode = String(nodeId);
  ensureThreeDView();
  window.dispatchEvent(
    new CustomEvent("chronos:focus-node", { detail: { nodeId: String(nodeId) } })
  );
  return true;
}

function dispatchLayerToggle(layer, message) {
  const stage = document.getElementById("sim-3d");
  if (stage) {
    stage.dispatchEvent(
      new CustomEvent("chronos:layer", { detail: { layer, toggle: true }, bubbles: true })
    );
  }
  if (message) toast(message);
  return true;
}

// --- Guided RF Labs --------------------------------------------------------
// Curated one-click experiments (scenario + Fresnel/heatmap/telemetry/sample
// rate presets) surfaced via the topbar popover, the Cmd-K palette, and a
// dismissible insight banner. Fresnel state is read from the <html> dataset
// BEFORE any chronos:layer dispatch so forcing ON never toggles OFF.

const RF_LABS = [
  {
    id: "fspl",
    title: "Free-Space Path Loss · 2.4 GHz",
    scenario: "open_field",
    carrierFreq: "2400000000",
    fresnel: true,
    fresnelOn: true,
    heatmap: "rssi",
    heatMetric: "rssi",
    metric: "rssi",
    insight: "FSPL drops 6 dB per distance doubling — watch concentric RSSI rings & clear Fresnel zone."
  },
  {
    id: "fresnel-block",
    title: "Concrete Fresnel Blockage",
    scenario: "corridor",
    fresnel: true,
    fresnelOn: true,
    heatmap: "shadow",
    heatMetric: "shadow",
    metric: "shadow",
    telemetryTab: "hf",
    telemetry: "hf",
    insight: "Wall obstruction grazes/blocks the 1st Fresnel zone and carves notches into |H(f)|."
  },
  {
    id: "l-corridor",
    title: "L-Corridor Waveguide Multipath",
    scenario: "corridor",
    sampleRate: "100000000",
    sample_rate: "100000000",
    telemetryTab: "hf",
    telemetry: "hf",
    insight: "Corridor reflections create multipath delay spread and frequency-selective fading in |H(f)|."
  },
  {
    id: "glass-snr",
    title: "Glass Partition SNR Budget",
    scenario: "office_glass",
    heatmap: "snr",
    heatMetric: "snr",
    metric: "snr",
    telemetryTab: "overview",
    telemetry: "overview",
    insight: "Thin glass introduces modest penetration loss — inspect SNR coverage & link margin."
  },
  {
    id: "tdl-fading",
    title: "Statistical TDL Indoor-A Fading",
    scenario: "statistical_tdl",
    sampleRate: "100000000",
    sample_rate: "100000000",
    telemetryTab: "hf",
    telemetry: "hf",
    insight: "Stochastic indoor multipath taps create dynamic frequency-selective fading across |H(f)|."
  },
  {
    id: "mmwave-28",
    title: "28 GHz mmWave Attenuation",
    scenario: "corridor",
    carrierFreq: "28000000000",
    fresnel: true,
    fresnelOn: true,
    heatmap: "shadow",
    heatMetric: "shadow",
    metric: "shadow",
    telemetryTab: "hf",
    telemetry: "hf",
    insight: "28 GHz adds +21.3 dB FSPL over 2.4 GHz and shrinks the 1st Fresnel ellipsoid 3.4×."
  },
  { id: "urban-canyon", title: "Urban Canyon · Multipath Reflections", scenario: "urban_canyon", carrierFreq: "5800000000", fresnel: true, fresnelOn: true, heatmap: "rssi", heatMetric: "rssi", metric: "rssi", telemetryTab: "pdp", telemetry: "pdp", insight: "Parallel concrete & brick facades trap reflections down the canyon — inspect CIR/PDP taps." },
  { id: "warehouse-metal", title: "Metal Warehouse · 40 dB Shadow Cliff", scenario: "warehouse", carrierFreq: "2400000000", fresnel: true, fresnelOn: true, heatmap: "snr", heatMetric: "snr", metric: "snr", telemetryTab: "overview", telemetry: "overview", insight: "Metallic racking adds 40 dB per-wall transmission loss — watch coverage % & Fresnel blockage." },
  { id: "amc-orbit", title: "Adaptive Modulation (AMC) · Live MCS Stepping", scenario: "warehouse", carrierFreq: "2400000000", modulation: "auto", fresnel: true, fresnelOn: true, heatmap: "snr", heatMetric: "snr", metric: "snr", telemetryTab: "overview", telemetry: "overview", insight: "Auto (AMC) steps live between BPSK, QPSK, 16-QAM & 64-QAM as the receiver crosses the metallic warehouse racking shadows." },
  { id: "multi-ap-survey", title: "Multi-AP Site-Survey · Coverage Boost", scenario: "warehouse", carrierFreq: "2400000000", heatmap: "snr", heatMetric: "snr", metric: "snr", fresnel: true, fresnelOn: true, insight: "At 2.4 GHz, open Scene & Walls and click Add AP (TX) to place tx2 — watch SNR coverage jump sharply with independent 3D Fresnel zones." }
];
window.RF_LABS = RF_LABS;

let activeLabId = null;
let activeLabInsight = null;
let labBannerDismissed = false;
let labChromeWired = false;

function findRfLab(id) {
  if (!id) return null;
  return RF_LABS.find((lab) => lab.id === id) || null;
}

function labScenarioTexts(scenario) {
  if (scenario === "open_field") return ["open field"];
  if (scenario === "orbit") return ["orbit + corner walls", "orbit"];
  if (scenario === "corridor") return ["l-corridor", "l corridor", "corridor"];
  if (scenario === "office_glass") return ["glass partition", "office glass", "glass"];
  if (scenario === "statistical_tdl") return ["statistical tdl", "statistical"];
  if (scenario === "urban_canyon") return ["urban canyon", "urban"];
  if (scenario === "warehouse") return ["metal warehouse", "warehouse", "metal"];
  return [String(scenario || "")];
}

function applyLabSampleRate(lab) {
  const target = lab.sampleRate || lab.sample_rate;
  if (!target) return false;
  const sel = document.getElementById("sample-rate");
  if (!sel) return false;
  const options = sel.options ? Array.from(sel.options) : [];
  const match =
    options.find((opt) => opt.value === "100000000") ||
    options.find((opt) => Number(opt.value) === 100000000);
  if (match) {
    sel.value = match.value;
  } else if (options.length === 0) {
    sel.value = "100000000";
  } else {
    return false;
  }
  if (typeof sel.dispatchEvent === "function") {
    sel.dispatchEvent(new Event("change", { bubbles: true }));
  }
  return true;
}

function applyLabCarrierFreq(lab) {
  const target = String(lab.carrierFreq || lab.carrier_freq || lab.carrier_freq_hz || "");
  if (!target) return false;
  const sel = document.getElementById("carrier-freq");
  if (!sel) return false;
  const options = sel.options ? Array.from(sel.options) : [];
  const match =
    options.find((opt) => opt.value === target) ||
    options.find((opt) => Number(opt.value) === Number(target));
  if (match) {
    sel.value = match.value;
  } else if (options.length === 0) {
    sel.value = target;
  } else {
    return false;
  }
  if (typeof sel.dispatchEvent === "function") {
    sel.dispatchEvent(new Event("change", { bubbles: true }));
  }
  return true;
}

function applyLabModulation(lab) {
  const target = String(lab.modulation || "");
  if (!target) return false;
  const sel = document.getElementById("modulation-select");
  if (!sel) return false;
  const options = sel.options ? Array.from(sel.options) : [];
  const match =
    options.find((opt) => opt.value === target) ||
    options.find((opt) => Number(opt.value) === Number(target));
  if (match) {
    sel.value = match.value;
  } else if (options.length === 0) {
    sel.value = target;
  } else {
    return false;
  }
  if (typeof sel.dispatchEvent === "function") {
    sel.dispatchEvent(new Event("change", { bubbles: true }));
  }
  return true;
}

function setLayerOn(layer) {
  const fresnelRaw = document.documentElement.dataset.chronosFresnel;
  const fresnelOn = fresnelRaw === "on" || fresnelRaw === "true" || fresnelRaw === "1";
  const antennaRaw = document.documentElement.dataset.chronosAntenna;
  const antennaOn = antennaRaw === "on" || antennaRaw === "true" || antennaRaw === "1";
  const heatmapRaw = document.documentElement.dataset.chronosHeatmap;
  const heatmapOn = heatmapRaw === "on" || heatmapRaw === "true" || heatmapRaw === "1";
  if (layer === "fresnel") {
    if (!fresnelOn) document.documentElement.dataset.chronosFresnel = "on";
  } else if (layer === "antenna") {
    if (!antennaOn) document.documentElement.dataset.chronosAntenna = "on";
  } else if (layer === "heatmap") {
    if (!heatmapOn) document.documentElement.dataset.chronosHeatmap = "on";
  }
  const stage = document.getElementById("sim-3d");
  const target = stage || document;
  if (!target || typeof target.dispatchEvent !== "function") return false;
  target.dispatchEvent(
    new CustomEvent("chronos:layer", {
      detail: { layer, toggle: false, on: true, visible: true },
      bubbles: true
    })
  );
  return true;
}

function showLabBanner(lab) {
  activeLabId = lab.id;
  activeLabInsight = lab.insight;
  labBannerDismissed = false;
  let banner = document.querySelector("[data-lab-banner]");
  if (!banner) banner = injectLabBanner();
  if (!banner) return false;
  const textEl = banner.querySelector("[data-lab-banner-text]");
  if (textEl) textEl.textContent = lab.insight;
  banner.hidden = false;
  return true;
}

function applyRfLab(id) {
  const lab = findRfLab(id);
  if (!lab) return false;
  if (lab.scenario) {
    activate(
      ["phx-value-scenario", "phx-value-id", "data-scenario"],
      lab.scenario,
      ["set_scenario", "scenario"],
      labScenarioTexts(lab.scenario)
    );
  }
  applyLabSampleRate(lab);
  applyLabCarrierFreq(lab);
  applyLabModulation(lab);
  if (lab.fresnel || lab.fresnelOn) setLayerOn("fresnel");
  if (lab.antenna || lab.antennaOn) setLayerOn("antenna");
  const metric = lab.heatmap || lab.heatMetric || lab.metric;
  if (metric) {
    setLayerOn("heatmap");
    window.dispatchEvent(new CustomEvent("chronos:heat-metric", { detail: { metric } }));
  }
  const telemetryTab = lab.telemetryTab || lab.telemetry;
  if (telemetryTab) {
    const tabBtn = document.querySelector(`[data-telemetry-tab="${telemetryTab}"]`);
    if (tabBtn) tabBtn.click();
  }
  showLabBanner(lab);
  return true;
}
window.applyRfLab = applyRfLab;

function labPopoverItemsHtml() {
  return RF_LABS.map(
    (lab) =>
      `<button type="button" class="lab-popover-item" data-lab-item="${lab.id}" role="menuitem">${lab.title}</button>`
  ).join("");
}

function injectLabBanner() {
  const existing = document.querySelector("[data-lab-banner]");
  if (existing) return existing;
  if (!document.body) return null;
  document.body.insertAdjacentHTML(
    "beforeend",
    `<div class="lab-banner" data-lab-banner hidden aria-live="polite"><span data-lab-banner-text></span><button type="button" class="lab-banner-close" data-lab-dismiss aria-label="Dismiss lab note">×</button></div>`
  );
  const banner = document.querySelector("[data-lab-banner]");
  if (banner && activeLabInsight && !labBannerDismissed) {
    const textEl = banner.querySelector("[data-lab-banner-text]");
    if (textEl) textEl.textContent = activeLabInsight;
    banner.hidden = false;
  }
  return banner;
}

function injectLabChrome() {
  injectLabBanner();
  if (!document.body) return;
  if (!document.querySelector("[data-lab-popover]")) {
    document.body.insertAdjacentHTML(
      "beforeend",
      `<div class="lab-popover" data-lab-popover role="menu" hidden>${labPopoverItemsHtml()}</div>`
    );
  }
}

function setLabPopoverOpen(open) {
  const menuBtn = document.querySelector("[data-lab-menu]");
  let popover = document.querySelector("[data-lab-popover]");
  if (!popover) popover = injectLabChrome(), document.querySelector("[data-lab-popover]");
  if (popover) {
    popover.hidden = !open;
    if (open) {
      popover.style.position = "fixed";
      popover.style.top = "48px";
      popover.style.right = "16px";
      popover.style.zIndex = "50";
      if (menuBtn && typeof menuBtn.getBoundingClientRect === "function") {
        const rect = menuBtn.getBoundingClientRect();
        if (rect && rect.height) {
          popover.style.top = `${rect.bottom + 4}px`;
          popover.style.right = `${Math.max(16, window.innerWidth - rect.right)}px`;
        }
      }
      const popoverWidth = popover.offsetWidth || 0;
      if (menuBtn && typeof menuBtn.getBoundingClientRect === "function") {
        const rect = menuBtn.getBoundingClientRect();
        const left = Math.max(8, Math.min(rect.right - popoverWidth, window.innerWidth - popoverWidth - 8));
        popover.style.left = left + "px";
        popover.style.right = "auto";
      }
      const firstItem = popover.querySelector("[data-lab-item]");
      if (firstItem && typeof firstItem.focus === "function") firstItem.focus();
    }
  }
  if (menuBtn) menuBtn.setAttribute("aria-expanded", open ? "true" : "false");
  return open;
}

function closeLabPopover() {
  return setLabPopoverOpen(false);
}

function initRfLabs() {
  injectLabChrome();
  if (labChromeWired) return;
  labChromeWired = true;
  document.addEventListener("click", (event) => {
    const dismissBtn = closestFrom(event.target, "[data-lab-dismiss]");
    if (dismissBtn) {
      labBannerDismissed = true;
      const banner = document.querySelector("[data-lab-banner]");
      if (banner) banner.hidden = true;
      return;
    }
    const item = closestFrom(event.target, "[data-lab-item]");
    if (item) {
      const id = item.getAttribute("data-lab-item");
      closeLabPopover();
      applyRfLab(id);
      return;
    }
    const menuBtn = closestFrom(event.target, "[data-lab-menu]");
    if (menuBtn) {
      const popover = document.querySelector("[data-lab-popover]");
      const isOpen = !!(popover && !popover.hidden);
      setLabPopoverOpen(!isOpen);
      return;
    }
    const popover = document.querySelector("[data-lab-popover]");
    if (popover && !popover.hidden) {
      const insidePopover = closestFrom(event.target, "[data-lab-popover]");
      const insideMenu = closestFrom(event.target, "[data-lab-menu]");
      if (!insidePopover && !insideMenu) closeLabPopover();
    }
  });
  document.addEventListener("keydown", (event) => {
    const popover = document.querySelector("[data-lab-popover]");
    const isOpen = !!(popover && !popover.hidden);
    if (event.key === "Escape") {
      if (isOpen) {
        closeLabPopover();
        const menuBtn = document.querySelector("[data-lab-menu]");
        if (menuBtn && typeof menuBtn.focus === "function") menuBtn.focus();
      }
      return;
    }
    if (!isOpen) return;
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    const items = Array.from(popover.querySelectorAll("[data-lab-item]"));
    if (!items.length) return;
    event.preventDefault();
    const currentIndex = items.indexOf(document.activeElement);
    let nextIndex;
    if (currentIndex === -1) {
      nextIndex = event.key === "ArrowDown" ? 0 : items.length - 1;
    } else if (event.key === "ArrowDown") {
      nextIndex = (currentIndex + 1) % items.length;
    } else {
      nextIndex = (currentIndex - 1 + items.length) % items.length;
    }
    const nextItem = items[nextIndex];
    if (nextItem && typeof nextItem.focus === "function") nextItem.focus();
  });
  window.addEventListener("phx:page-loading-stop", () => injectLabChrome());
}
window.initRfLabs = initRfLabs;

// --- Inspector rail tabs ---------------------------------------------------

const RAIL_TABS = ["controls", "scene", "share"];
const RAIL_STORAGE_KEY = "chronos.railTab";
let railTabsWired = false;

// selectRailTab is exported on window so the Command Palette can jump
// straight to a rail page.
function selectRailTab(name) {
  const hasTab = RAIL_TABS.includes(name) && document.querySelector('#inspector-rail [data-rail-tab="' + name + '"]');
  const tab = hasTab ? name : "controls";
  document.documentElement.dataset.railTab = tab;
  try {
    window.localStorage.setItem(RAIL_STORAGE_KEY, tab);
  } catch (_error) {
    // Storage unavailable (private mode, quota); tabs still switch in-page.
  }
  const rail = document.getElementById("inspector-rail");
  const tabScope = rail || document;
  tabScope.querySelectorAll("button[data-rail-tab]").forEach((btn) => {
    const active = btn.getAttribute("data-rail-tab") === tab;
    btn.classList.toggle("is-active", active);
    btn.setAttribute("aria-selected", active ? "true" : "false");
    btn.tabIndex = active ? 0 : -1;
  });
  const pageScope = rail && rail.querySelector("[data-rail-page]") ? rail : document;
  pageScope.querySelectorAll("[data-rail-page]").forEach((page) => {
    page.hidden = page.getAttribute("data-rail-page") !== tab;
  });
}
window.selectRailTab = selectRailTab;

function initRailTabs() {
  let saved = "controls";
  try {
    const stored = window.localStorage.getItem(RAIL_STORAGE_KEY);
    if (stored) saved = stored;
  } catch (_error) {
    saved = "controls";
  }
  selectRailTab(saved);
  if (!railTabsWired) {
    railTabsWired = true;
    document.addEventListener("click", (event) => {
      const btn = closestFrom(event.target, "button[data-rail-tab]");
      if (!btn) return;
      const rail = document.getElementById("inspector-rail");
      if (rail && !rail.contains(btn)) return;
      selectRailTab(btn.getAttribute("data-rail-tab"));
    });
    document.addEventListener("keydown", (event) => {
      const btn = closestFrom(event.target, "#inspector-rail [data-rail-tab]");
      if (!btn || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
      const tabs = Array.from(btn.closest("[role=tablist]").querySelectorAll("[data-rail-tab]"));
      const at = tabs.indexOf(btn);
      const next = event.key === "Home" ? 0 : event.key === "End" ? tabs.length - 1 :
        (at + (event.key === "ArrowLeft" ? -1 : 1) + tabs.length) % tabs.length;
      event.preventDefault();
      selectRailTab(tabs[next].dataset.railTab);
      tabs[next].focus();
    });
  }
}
window.initRailTabs = initRailTabs;

// --- Bidirectional wall selection sync (v2.8.0, Wave 22 Track A) ----------
// One persistent selection bus shared by the 3D/2D viewports and the Scene &
// Walls rail. `chronos:select-wall` carries { id, source } reports from any
// surface; applyWallSelection is the single writer of the rail highlight, the
// <html> dataset marker, and (via scrollIntoView) the rail scroll position.

let selectedWallId = null;

function applyWallSelection(id, { scroll = false } = {}) {
  selectedWallId = id ? String(id) : null;
  document.documentElement.dataset.chronosSelectedWall = selectedWallId || "";
  const cards = document.querySelectorAll('[id^="wall-card-"]');
  let selectedCard = null;
  cards.forEach((el) => {
    if (!el.classList) return;
    const match = selectedWallId !== null && el.id === "wall-card-" + selectedWallId;
    el.classList.toggle("is-selected", match);
    if (match) selectedCard = el;
  });
  document.querySelectorAll("[data-select-wall]").forEach((btn) => {
    btn.setAttribute(
      "aria-pressed",
      selectedWallId !== null && btn.getAttribute("data-select-wall") === selectedWallId
        ? "true"
        : "false"
    );
  });
  if (scroll && selectedCard) {
    // Only scroll when the card is on screen (the Scene rail may be hidden
    // behind another tab); scrollIntoView on a hidden element is a no-op in
    // most browsers but can still jitter layout in some.
    const visible =
      !selectedCard.hidden &&
      !(selectedCard.classList && selectedCard.classList.contains("hidden")) &&
      (typeof window.getComputedStyle !== "function" ||
        (window.getComputedStyle(selectedCard).display !== "none" &&
          window.getComputedStyle(selectedCard).visibility !== "hidden"));
    if (visible && typeof selectedCard.scrollIntoView === "function") {
      selectedCard.scrollIntoView({ block: "nearest", behavior: "smooth" });
    }
  }
}

let wallSelectionWired = false;

function initWallSelectionSync() {
  if (!window || wallSelectionWired) return;
  wallSelectionWired = true;
  window.addEventListener("chronos:select-wall", (event) => {
    const detail = event.detail || {};
    if (detail.id && detail.source !== "rail") {
      selectRailTab("scene");
      setBenchInspector(true);
    }
    applyWallSelection(detail.id || null, { scroll: detail.source !== "rail" });
  });
  // Backward compat: pre-v2.8 surfaces dispatched "chronos:wall-select"
  // { id } on click in 3D/2D. Bridge it onto the new bus (source "3d"; the
  // rail cards are only a fallback surface for legacy picks).
  window.addEventListener("chronos:wall-select", (event) => {
    const detail = event.detail || {};
    if (detail.id === undefined || detail.id === null || detail.id === "") return;
    window.dispatchEvent(
      new CustomEvent("chronos:select-wall", { detail: { id: detail.id, source: detail.source || "3d" } })
    );
  });
  document.addEventListener("click", (event) => {
    const card = closestFrom(event.target, '[id^="wall-card-"]');
    if (!card) return;
    // The Remove button (and lines inside it) must keep its own phx action;
    // otherwise removing a wall would also select-then-prune it.
    if (closestFrom(event.target, 'button[phx-click="remove_wall"]')) return;
    const id = card.id.slice("wall-card-".length);
    if (!id) return;
    window.dispatchEvent(new CustomEvent("chronos:select-wall", { detail: { id, source: "rail" } }));
  });
  window.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    if (selectedWallId === null) return;
    window.dispatchEvent(new CustomEvent("chronos:select-wall", { detail: { id: null, source: "key" } }));
  });
  window.addEventListener("chronos:frame", (event) => {
    if (selectedWallId === null) return;
    const frame = event.detail || {};
    const walls = frame.walls || [];
    const stillExists = walls.some((w) => String(w.id) === selectedWallId);
    if (!stillExists) {
      window.dispatchEvent(new CustomEvent("chronos:select-wall", { detail: { id: null, source: "prune" } }));
      return;
    }
    // LiveView may have patched the wall list DOM since the selection was
    // applied (morph drops client-only classes); re-sync the highlight.
    applyWallSelection(selectedWallId, { scroll: false });
  });
}
window.initWallSelectionSync = initWallSelectionSync;

// --- Command palette -------------------------------------------------------

function applyModulation(value, label) {
  const disclosure = document.querySelector(".advanced-rf, .rf-disclosure");
  if (disclosure && !disclosure.open) disclosure.open = true;
  const sel = document.getElementById("modulation-select");
  if (!sel) return false;
  sel.value = value;
  sel.dispatchEvent(new Event("change", { bubbles: true }));
  toast("Modulation · " + label);
  return true;
}

function applyBandwidth(value, label) {
  const disclosure = document.querySelector(".advanced-rf, .rf-disclosure");
  if (disclosure && !disclosure.open) disclosure.open = true;
  const sel = document.getElementById("bandwidth-select");
  if (!sel) return false;
  sel.value = value;
  sel.dispatchEvent(new Event("change", { bubbles: true }));
  toast("Bandwidth · " + label);
  return true;
}

const COMMANDS = [
  // Transport
  { id: "play-pause", title: "Play / Pause", hint: "Space", keywords: "transport play pause toggle run", run: () => togglePlayPause() },
  { id: "step", title: "Step", hint: "S", keywords: "transport step advance frame", run: () => stepSimulation() },
  { id: "reset", title: "Reset", hint: "R", keywords: "transport reset restart", run: () => resetSimulation() },
  { id: "undo", title: "Undo", hint: "⌘Z", keywords: "transport undo history", run: () => undoLast() },
  { id: "revert", title: "Revert", keywords: "transport revert undo restore", run: () => revertSimulation() },
  { id: "pin-baseline", title: "Pin baseline", keywords: "transport baseline pin snapshot", run: () => clickPhx("pin_baseline") || clickByText(["pin baseline", "pin"]) },
  { id: "clear-baseline", title: "Clear baseline", keywords: "transport baseline clear snapshot", run: () => clickPhx("clear_baseline") || clickByText(["clear baseline"]) },
  { id: "copy-share-url", title: "Copy share URL", keywords: "transport share copy url link", run: () => clickPhx("copy_share_url") || clickByText(["copy share url", "copy share", "share url"]) },
  { id: "export-report", title: "Export RF Engineering Report (.md)", keywords: "export report markdown link budget summary download", run: () => exportRfReport() },
  // Scenarios
  { id: "scenario-orbit", title: "Orbit + corner walls", keywords: "scenario orbit corner walls", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "orbit", ["set_scenario", "scenario"], ["orbit + corner walls", "orbit"]) },
  { id: "scenario-open-field", title: "Open field", keywords: "scenario open field empty", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "open_field", ["set_scenario", "scenario"], ["open field"]) },
  { id: "scenario-statistical-tdl", title: "Statistical TDL", keywords: "scenario statistical tdl fading", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "statistical_tdl", ["set_scenario", "scenario"], ["statistical tdl", "statistical"]) },
  { id: "scenario-corridor", title: "L-corridor", keywords: "scenario corridor l corridor", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "corridor", ["set_scenario", "scenario"], ["l-corridor", "l corridor", "corridor"]) },
  { id: "scenario-office-glass", title: "Glass partition", keywords: "scenario glass partition office glass", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "office_glass", ["set_scenario", "scenario"], ["glass partition", "office glass", "glass"]) },
  { id: "scenario-urban-canyon", title: "Urban canyon", keywords: "scenario urban canyon street facades", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "urban_canyon", ["set_scenario", "scenario"], ["urban canyon", "urban"]) },
  { id: "scenario-warehouse", title: "Metal warehouse", keywords: "scenario metal warehouse racking aisles", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "warehouse", ["set_scenario", "scenario"], ["metal warehouse", "warehouse", "metal"]) },
  // View and camera
  { id: "view-3d", title: "3D View", keywords: "view camera 3d three_d scene", run: () => ensureThreeDView() },
  { id: "view-2d", title: "Top-down 2D View", keywords: "view camera 2d top down two_d plan", run: () => activate(["phx-value-view", "data-view", "phx-value-mode"], ["top_down", "two_d", "2d"], ["set_view", "view", "view_mode"], ["top-down 2d view", "top-down", "2d view"]) },
  { id: "camera-iso", title: "Iso", hint: "1", keywords: "camera iso isometric perspective preset view", run: () => dispatchCamera("iso") },
  { id: "camera-top", title: "Top", hint: "2", keywords: "camera top preset view overhead", run: () => dispatchCamera("top") },
  { id: "camera-side", title: "Side", hint: "3", keywords: "camera side preset view", run: () => dispatchCamera("side") },
  { id: "camera-los", title: "LOS", hint: "4", keywords: "camera los line of sight preset view", run: () => dispatchCamera("los") },
  { id: "camera-fit", title: "Fit", hint: "0", keywords: "camera fit preset frame view", run: () => dispatchCamera("fit") },
  { id: "focus-tx1", title: "Focus TX1 in 3D", keywords: "focus tx1 tx 3d camera transmitter node", run: () => dispatchFocusNode("tx1") },
  { id: "focus-rx1", title: "Focus RX1 in 3D", keywords: "focus rx1 rx 3d camera receiver node", run: () => dispatchFocusNode("rx1") },
  // 3D layers
  { id: "layer-heatmap", title: "Toggle RF Heatmap", hint: "H", keywords: "layer rf heatmap toggle overlay", run: () => dispatchLayerToggle("heatmap", "RF Heatmap toggled") },
  { id: "layer-wavefront", title: "Toggle Wavefront Pulses", keywords: "layer wavefront pulses toggle overlay", run: () => dispatchLayerToggle("wavefront", "Wavefront Pulses toggled") },
  { id: "walk-test-toggle", title: "Toggle Walk-Test Recording", hint: "W", keywords: "walk-test walk test recording rssi snr record telemetry", run: () => toggleWalkTestRecording() },
  { id: "layer-fresnel", title: "Toggle Fresnel Zones", hint: "F", keywords: "layer fresnel zones toggle overlay", run: () => dispatchLayerToggle("fresnel", "Fresnel zones toggled") },
  { id: "toggle-antenna", title: "Toggle Antenna Radiation Patterns", hint: "A", keywords: "3d layer antenna pattern dipole lobe toggle", run: () => dispatchLayerToggle("antenna", "Antenna patterns toggled") },
  { id: "layer-measure", title: "Measure RF Distance (3D Tape)", hint: "M", keywords: "measure tape distance fspl fresnel ruler", run: () => dispatchLayerToggle("measure", "RF tape measure toggled") },
  { id: "color-kind", title: "Color by Kind", keywords: "layer color by kind category", run: () => activate(["phx-value-color_by", "phx-value-color-by", "data-color-by", "phx-value-color"], "kind", ["set_color_by", "color_by", "set_color_mode", "color_mode"], ["color by kind", "kind"]) },
  { id: "color-gain", title: "Color by Gain", keywords: "layer color by gain power", run: () => activate(["phx-value-color_by", "phx-value-color-by", "data-color-by", "phx-value-color"], "gain", ["set_color_by", "color_by", "set_color_mode", "color_mode"], ["color by gain", "gain"]) },
  { id: "color-delay", title: "Color by Delay", keywords: "layer color by delay time", run: () => activate(["phx-value-color_by", "phx-value-color-by", "data-color-by", "phx-value-color"], "delay", ["set_color_by", "color_by", "set_color_mode", "color_mode"], ["color by delay", "delay"]) },
  { id: "color-doppler", title: "Color by Doppler", keywords: "layer color by doppler shift velocity", run: () => activate(["phx-value-color_by", "phx-value-color-by", "data-color-by", "phx-value-color"], "doppler", ["set_color_by", "color_by", "set_color_mode", "color_mode"], ["color by doppler", "doppler"]) },
  // Telemetry and inspector
  { id: "telemetry-overview", title: "Telemetry Overview", keywords: "telemetry overview summary", run: () => activate(["phx-value-telemetry", "data-telemetry"], ["overview"], ["telemetry_overview", "set_telemetry", "telemetry"], ["telemetry overview", "overview"]) },
  { id: "telemetry-all", title: "Telemetry All 5", keywords: "telemetry all five show all panels", run: () => activate(["phx-value-telemetry", "data-telemetry"], ["all", "all5", "all_5"], ["telemetry_all", "set_telemetry", "telemetry"], ["all 5", "all five", "show all"]) },
  { id: "telemetry-expand", title: "Telemetry Expand", keywords: "telemetry expand collapse", run: () => activate(["phx-value-telemetry", "data-telemetry"], ["expand"], ["telemetry_expand", "set_telemetry", "toggle_telemetry", "telemetry"], ["expand"]) },
  { id: "telemetry-freeze", title: "Freeze / Unfreeze telemetry trace", hint: "T", keywords: "telemetry freeze unfreeze trace ghost compare toggle", run: () => toggleTelemetryFreeze() },
  { id: "inspector-controls", title: "Inspector Controls", keywords: "inspector controls tab rail", run: () => selectRailTab("controls") },
  { id: "inspector-scene", title: "Inspector: Scene & Walls", keywords: "inspector scene walls tab rail", run: () => selectRailTab("scene") },
  { id: "inspector-config", title: "Inspector: Config", keywords: "inspector config share tab rail settings", run: () => selectRailTab("share") },
  { id: "add-wall", title: "Add Wall", keywords: "wall add create scene", run: () => clickPhx("add_wall") || clickByText(["add wall"]) },
  { id: "clear-walls", title: "Clear All Walls", keywords: "clear remove delete all walls floorplan reset", run: () => clickPhx("clear_walls") },
  { id: "add-tx", title: "Add Access Point (TX)", keywords: "add tx ap access point transmitter multi-tx coverage", run: () => clickPhx("add_tx") },
  { id: "template-room", title: "Apply Room Layout", keywords: "template floorplan room drywall layout walls", run: () => { selectRailTab("scene"); return clickElement(document.querySelector('[data-template="room"]')); } },
  { id: "template-corridor", title: "Apply Corridor Layout", keywords: "template floorplan corridor hallway layout walls", run: () => { selectRailTab("scene"); return clickElement(document.querySelector('[data-template="corridor"]')); } },
  { id: "template-office", title: "Apply Office Layout", keywords: "template floorplan office glass core layout walls", run: () => { selectRailTab("scene"); return clickElement(document.querySelector('[data-template="office"]')); } },
  { id: "lab-fspl", title: "RF Lab: Free-Space Path Loss · 2.4 GHz", keywords: "rf lab free-space path loss fspl 2.4 ghz", hint: "RF Labs", run: () => applyRfLab("fspl") },
  { id: "lab-fresnel-block", title: "RF Lab: Concrete Fresnel Blockage", keywords: "rf lab fresnel blockage concrete wall hf shadow", hint: "RF Labs", run: () => applyRfLab("fresnel-block") },
  { id: "lab-l-corridor", title: "RF Lab: L-Corridor Waveguide Multipath", keywords: "rf lab l corridor waveguide multipath hf 100 mhz", hint: "RF Labs", run: () => applyRfLab("l-corridor") },
  { id: "lab-glass-snr", title: "RF Lab: Glass Partition SNR Budget", keywords: "rf lab glass partition snr budget office", hint: "RF Labs", run: () => applyRfLab("glass-snr") },
  { id: "lab-tdl-fading", title: "RF Lab: Statistical TDL Indoor-A Fading", keywords: "rf lab statistical tdl indoor fading hf 100 mhz", hint: "RF Labs", run: () => applyRfLab("tdl-fading") },
  { id: "lab-mmwave-28", title: "RF Lab: 28 GHz mmWave Attenuation", keywords: "rf lab 28 ghz mmwave attenuation carrier fresnel shadow hf", hint: "RF Labs", run: () => applyRfLab("mmwave-28") },
  { id: "lab-urban-canyon", title: "RF Lab: Urban Canyon · Multipath Reflections", keywords: "rf lab urban canyon multipath reflections street facades pdp cir", hint: "RF Labs", run: () => applyRfLab("urban-canyon") },
  { id: "lab-warehouse-metal", title: "RF Lab: Metal Warehouse · 40 dB Shadow Cliff", keywords: "rf lab metal warehouse shadow cliff racking snr coverage", hint: "RF Labs", run: () => applyRfLab("warehouse-metal") },
  { id: "lab-amc-orbit", title: "RF Lab: Adaptive Modulation (AMC)", keywords: "rf lab guided amc auto adaptive modulation mcs orbit", hint: "RF Labs", run: () => applyRfLab("amc-orbit") },
  { id: "lab-multi-ap-survey", title: "RF Lab: Multi-AP Site-Survey · Coverage Boost", keywords: "rf lab multi-ap site survey coverage boost warehouse snr add ap tx2", hint: "RF Labs", run: () => applyRfLab("multi-ap-survey") },
  // Modulation
  { id: "mod-bpsk", title: "Modulation · BPSK", keywords: "modulation bpsk rf", run: () => applyModulation("bpsk", "BPSK") },
  { id: "mod-qpsk", title: "Modulation · QPSK", keywords: "modulation qpsk rf", run: () => applyModulation("qpsk", "QPSK") },
  { id: "mod-qam16", title: "Modulation · 16-QAM", keywords: "modulation 16-qam qam16 rf", run: () => applyModulation("qam16", "16-QAM") },
  { id: "mod-qam64", title: "Modulation · 64-QAM", keywords: "modulation 64-qam qam64 rf", run: () => applyModulation("qam64", "64-QAM") },
  { id: "mod-auto", title: "Modulation · Auto (AMC)", keywords: "modulation amc auto adaptive mcs rate bpsk qpsk qam rf", run: () => applyModulation("auto", "Auto (AMC)") },
  // Channel bandwidth
  { id: "bw-20", title: "Bandwidth · 20 MHz", keywords: "bandwidth channel 20 mhz wifi rf", run: () => applyBandwidth("20000000", "20 MHz") },
  { id: "bw-40", title: "Bandwidth · 40 MHz", keywords: "bandwidth channel 40 mhz wifi rf", run: () => applyBandwidth("40000000", "40 MHz") },
  { id: "bw-80", title: "Bandwidth · 80 MHz", keywords: "bandwidth channel 80 mhz wifi 6 rf", run: () => applyBandwidth("80000000", "80 MHz") },
  { id: "bw-160", title: "Bandwidth · 160 MHz", keywords: "bandwidth channel 160 mhz wifi 6e rf", run: () => applyBandwidth("160000000", "160 MHz") },
  { id: "bw-400", title: "Bandwidth · 400 MHz", keywords: "bandwidth channel 400 mhz 5g mmwave nr rf", run: () => applyBandwidth("400000000", "400 MHz") }
];

function scoreCommand(query, text) {
  const q = (query || "").trim().toLowerCase();
  const t = (text || "").toLowerCase();
  if (!q) return 0;
  let qi = 0;
  let score = 0;
  let prev = -2;
  for (let ti = 0; ti < t.length && qi < q.length; ti += 1) {
    if (t[ti] !== q[qi]) continue;
    score += 1;
    if (ti === 0 || " \t-_/:&()".includes(t[ti - 1])) score += 3;
    if (prev === ti - 1) score += 2;
    prev = ti;
    qi += 1;
  }
  return qi === q.length ? score : -1;
}

let cmdDialog = null;
let cmdInput = null;
let cmdList = null;
let filteredCommands = [];
let activeCommandIndex = 0;

function openDialog(dialog) {
  if (!dialog || dialog.open) return;
  if (typeof dialog.showModal === "function") {
    try {
      dialog.showModal();
      return;
    } catch (_error) {
      // Fall through to the plain open attribute.
    }
  }
  dialog.setAttribute("open", "");
}

function closeDialogEl(dialog) {
  if (!dialog) return;
  if (typeof dialog.close === "function") {
    try {
      dialog.close();
      return;
    } catch (_error) {
      // Fall through to removing the open attribute.
    }
  }
  dialog.removeAttribute("open");
}

function buildCommandPalette() {
  const existing = document.getElementById("cmdk");
  if (existing) {
    cmdDialog = existing;
    cmdInput = existing.querySelector("input");
    cmdList = existing.querySelector("ul");
    return existing;
  }
  const dialog = document.createElement("dialog");
  dialog.id = "cmdk";
  dialog.className = "cmdk";
  dialog.setAttribute("aria-label", "Command palette");

  const panel = document.createElement("div");
  panel.className = "cmdk-panel";

  const input = document.createElement("input");
  input.id = "cmdk-input";
  input.className = "cmdk-input";
  input.type = "text";
  input.placeholder = "Type a command…";
  input.setAttribute("autocomplete", "off");
  input.setAttribute("spellcheck", "false");
  input.setAttribute("role", "combobox");
  input.setAttribute("aria-expanded", "true");
  input.setAttribute("aria-controls", "cmdk-list");
  input.setAttribute("aria-autocomplete", "list");
  input.setAttribute("aria-activedescendant", "");

  const list = document.createElement("ul");
  list.id = "cmdk-list";
  list.className = "cmdk-list";
  list.setAttribute("role", "listbox");
  list.setAttribute("aria-label", "Commands");

  panel.appendChild(input);
  panel.appendChild(list);
  dialog.appendChild(panel);
  document.body.appendChild(dialog);

  cmdDialog = dialog;
  cmdInput = input;
  cmdList = list;

  input.addEventListener("input", () => {
    activeCommandIndex = 0;
    renderCommands();
  });
  input.addEventListener("keydown", onPaletteKeyDown);
  list.addEventListener("mouseover", (event) => {
    const item = closestFrom(event.target, "li[data-index]");
    if (item) setActiveCommand(Number(item.getAttribute("data-index")));
  });
  list.addEventListener("click", (event) => {
    const item = closestFrom(event.target, "li[data-index]");
    if (item) runCommandAt(Number(item.getAttribute("data-index")));
  });
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) closeCommandPalette();
  });
  return dialog;
}

function visibleCommands(query) {
  return COMMANDS.map((command) => ({
    command,
    score: scoreCommand(query, `${command.title} ${command.keywords || ""} ${command.hint || ""}`)
  }))
    .filter((entry) => entry.score >= 0)
    .sort((a, b) => b.score - a.score || a.command.title.localeCompare(b.command.title))
    .map((entry) => entry.command);
}

function renderCommands() {
  if (!cmdList || !cmdInput) return;
  filteredCommands = visibleCommands(cmdInput.value);
  if (activeCommandIndex >= filteredCommands.length) {
    activeCommandIndex = Math.max(0, filteredCommands.length - 1);
  }
  cmdList.innerHTML = "";
  if (!filteredCommands.length) {
    const empty = document.createElement("li");
    empty.className = "cmdk-empty";
    empty.textContent = "No matching commands";
    cmdList.appendChild(empty);
  } else {
    filteredCommands.forEach((command, index) => {
      const item = document.createElement("li");
      item.id = `cmdk-option-${index}`;
      item.className = "cmdk-item";
      item.setAttribute("role", "option");
      item.setAttribute("data-index", String(index));
      item.setAttribute("aria-selected", "false");
      const label = document.createElement("span");
      label.className = "cmdk-label";
      label.textContent = command.title;
      item.appendChild(label);
      if (command.hint) {
        const hint = document.createElement("span");
        hint.className = "cmdk-hint";
        hint.textContent = command.hint;
        item.appendChild(hint);
      }
      cmdList.appendChild(item);
    });
  }
  paintActiveCommand(false);
}

function paintActiveCommand(scroll) {
  if (!cmdList || !cmdInput) return;
  const items = cmdList.querySelectorAll("li[data-index]");
  items.forEach((item, index) => {
    const active = index === activeCommandIndex;
    item.classList.toggle("is-active", active);
    item.setAttribute("aria-selected", active ? "true" : "false");
    if (active && scroll && typeof item.scrollIntoView === "function") {
      try {
        item.scrollIntoView({ block: "nearest" });
      } catch (_error) {
        // Scrolling is best-effort only.
      }
    }
  });
  const activeItem = items[activeCommandIndex];
  cmdInput.setAttribute("aria-activedescendant", activeItem ? activeItem.id : "");
}

function setActiveCommand(index) {
  if (!filteredCommands.length) return;
  activeCommandIndex = Math.max(0, Math.min(index, filteredCommands.length - 1));
  paintActiveCommand(true);
}

function runCommandAt(index) {
  const command = filteredCommands[index];
  if (!command) return;
  closeCommandPalette();
  command.run();
}

function onPaletteKeyDown(event) {
  const key = event.key || "";
  if (key === "ArrowDown") {
    event.preventDefault();
    setActiveCommand(activeCommandIndex + 1);
  } else if (key === "ArrowUp") {
    event.preventDefault();
    setActiveCommand(activeCommandIndex - 1);
  } else if (key === "Enter") {
    event.preventDefault();
    runCommandAt(activeCommandIndex);
  } else if (event.key === "Escape") {
    event.preventDefault();
    closeCommandPalette();
  } else if (key === "Home") {
    event.preventDefault();
    setActiveCommand(0);
  } else if (key === "End") {
    event.preventDefault();
    setActiveCommand(filteredCommands.length - 1);
  }
}

function openCommandPalette() {
  buildCommandPalette();
  if (!cmdDialog || !cmdInput) return;
  cmdInput.value = "";
  activeCommandIndex = 0;
  renderCommands();
  openDialog(cmdDialog);
  cmdInput.focus();
}

function closeCommandPalette() {
  closeDialogEl(cmdDialog);
}

function toggleCommandPalette() {
  buildCommandPalette();
  if (cmdDialog && cmdDialog.open) {
    closeCommandPalette();
  } else {
    openCommandPalette();
  }
}

// --- Shortcut sheet --------------------------------------------------------

const SHORTCUT_ROWS = [
  ["⌘K", "Toggle command palette"],
  ["Space", "Play / Pause"],
  ["S", "Step"],
  ["R", "Reset"],
  ["⌘Z", "Undo"],
  ["H", "Toggle RF Heatmap"],
  ["W", "Toggle Walk-Test Recording"],
  ["1", "Iso camera"],
  ["2", "Top camera"],
  ["3", "Side camera"],
  ["4", "LOS camera"],
  ["0", "Fit camera"],
  ["F", "Toggle Fresnel zones"],
  ["A", "Toggle antenna patterns"],
  ["M", "3D RF Tape Measure"],
  ["T", "Freeze / Unfreeze telemetry trace"],
  ["?", "Show keyboard shortcuts"],
  ["Esc", "Close dialog"]
];

let shortcutsDialog = null;

function buildShortcutsDialog() {
  if (shortcutsDialog) return shortcutsDialog;
  const existing = document.getElementById("cmdk-shortcuts");
  if (existing) {
    shortcutsDialog = existing;
    return existing;
  }
  const dialog = document.createElement("dialog");
  dialog.id = "cmdk-shortcuts";
  dialog.className = "cmdk cmdk-shortcuts";
  dialog.setAttribute("aria-label", "Keyboard shortcuts");

  const panel = document.createElement("div");
  panel.className = "cmdk-panel cmdk-shortcuts-panel";

  const heading = document.createElement("h2");
  heading.className = "cmdk-heading";
  heading.textContent = "Keyboard shortcuts";

  const list = document.createElement("dl");
  list.className = "cmdk-shortcut-list";
  for (const [keyLabel, label] of SHORTCUT_ROWS) {
    const dt = document.createElement("dt");
    dt.textContent = keyLabel;
    const dd = document.createElement("dd");
    dd.textContent = label;
    list.appendChild(dt);
    list.appendChild(dd);
  }

  panel.appendChild(heading);
  panel.appendChild(list);
  dialog.appendChild(panel);
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) closeDialogEl(dialog);
  });
  document.body.appendChild(dialog);
  shortcutsDialog = dialog;
  return dialog;
}

function openShortcuts() {
  buildShortcutsDialog();
  openDialog(shortcutsDialog);
}

// --- Global wiring ---------------------------------------------------------

let pendingBaseline = null;
let pendingBenchCompare = null;
let benchCompareTrigger = "bench-open-compare";
const benchViews = { baseline: null, variant: null };

function focusBench(id, fallback) {
  requestAnimationFrame(() => {
    const target = [id, fallback].filter(Boolean)
      .map((key) => document.getElementById(key))
      .find((el) => el && !el.disabled && el.getClientRects().length > 0);
    target?.focus({ preventScroll: true });
  });
}

function captureBenchView(trigger) {
  if (!document.querySelector(".measurement-shell")) return null;
  const view = {
    wallId: selectedWallId,
    inspectorOpen: benchInspectorOpen(),
    railTab: document.documentElement.dataset.railTab,
    focusId: trigger.id || null
  };
  document.getElementById("sim-3d")?.dispatchEvent(new CustomEvent("chronos:bench-view-capture", { detail: view }));
  return view;
}

function restoreBenchView(view) {
  requestAnimationFrame(() => {
    if (view) {
      selectRailTab(view.railTab);
      setBenchInspector(view.inspectorOpen);
      const wallExists = window.lastFrame?.walls?.some(({ id }) => String(id) === view.wallId);
      window.dispatchEvent(new CustomEvent("chronos:select-wall", {
        detail: { id: wallExists ? view.wallId : null, source: "rail" }
      }));
      document.getElementById("sim-3d")?.dispatchEvent(new CustomEvent("chronos:bench-view-restore", { detail: view }));
    }
    focusBench(view?.focusId, "bench-open-compare");
  });
}

function currentCoverage(frame) {
  const coverage = window.__chronosCoverageState;
  return frame?.frame_revision != null && coverage?.frameRevision === frame.frame_revision ? coverage : null;
}

function publishBaselineCoverage(coverage) {
  window.__chronosBaselineCov = coverage;
  window.dispatchEvent(new CustomEvent("chronos:baseline-cov", { detail: coverage }));
}

document.addEventListener("click", (event) => {
  const focusButton = closestFrom(event.target, "[data-focus-node]");
  if (focusButton) {
    const nodeId = focusButton.getAttribute("data-focus-node");
    if (nodeId) {
      dispatchFocusNode(nodeId);
    }
  }
});

document.addEventListener("click", (event) => {
  const actionButton = closestFrom(
    event.target,
    '[data-action="command-palette"], [data-action="shortcuts"], [data-action="bench-fit"], [data-action="snapshot-png"], [data-action="copy-scene-json"], [data-action="export-report"], [data-action="download-config"], [data-action="load-config"]'
  );
  if (actionButton) {
    const action = actionButton.getAttribute("data-action");
    if (action === "shortcuts") {
      openShortcuts();
    } else if (action === "bench-fit") {
      dispatchCamera("fit");
    } else if (action === "snapshot-png") {
      snapshotStage();
    } else if (action === "copy-scene-json") {
      copySceneJson();
    } else if (action === "export-report") {
      exportRfReport();
    } else if (action === "download-config") {
      const exportEl = document.getElementById("config-export");
      const text = exportEl ? exportEl.value : "";
      if (!text) return;
      const blob = new Blob([text], { type: "text/plain;charset=utf-8" });
      const url = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = url;
      link.download = "chronos-config.txt";
      document.body.appendChild(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
      toast("Config downloaded");
    } else if (action === "load-config") {
      const fileInput = document.getElementById("config-file-input");
      if (fileInput) fileInput.click();
    } else {
      toggleCommandPalette();
    }
  }
  const phxEl = closestFrom(event.target, "[phx-click]");
  if (phxEl && !isDisabledEl(phxEl)) {
    const value = phxEl.getAttribute("phx-click");
    if (value === "pin_baseline") {
      const revision = Number(phxEl.getAttribute("phx-value-frame_revision"));
      const current = currentCoverage(window.lastFrame);
      pendingBaseline = {
        revision,
        coverage: current?.frameRevision === revision ? { ...current } : null,
        frame: window.lastFrame?.frame_revision === revision ? window.lastFrame : null,
        view: captureBenchView(phxEl)
      };
    } else if (value === "bench_compare") {
      pendingBenchCompare = { revision: window.lastFrame?.frame_revision, view: captureBenchView(phxEl) };
    } else if (value === "add_wall" && phxEl.id !== "wall-lab-add") {
      toast("Wall added");
    }
  }
});

// --- Live RF link-budget breakdown ----------------------------------------
// Client-patched summary in the Controls rail; the grid is
// phx-update="ignore", so LiveView ticks never morph it.

function lbFinite(value) {
  if (value === null || value === undefined || value === "") return null;
  const n = Number(value);
  return Number.isFinite(n) ? n : null;
}

function lbSigned(value, decimals) {
  const n = lbFinite(value);
  if (n === null) return "—";
  const text = Math.abs(n).toFixed(decimals);
  return n < 0 ? `−${text}` : `+${text}`;
}

function lbPlain(value, decimals) {
  const n = lbFinite(value);
  return n === null ? "—" : n.toFixed(decimals);
}

function lbSet(el, text, statusClass) {
  if (!el) return;
  if (el.textContent !== text) el.textContent = text;
  const next = statusClass || "";
  const current = ["is-good", "is-warn", "is-bad"].filter((c) => el.classList.contains(c)).join(" ");
  if (current !== next) {
    el.classList.remove("is-good", "is-warn", "is-bad");
    if (next) el.classList.add(next);
  }
}

// Display the model's named, like-unit quantities without deriving SNR
// from the observed (noisy) samples or relabelling relative power as dBm.
function linkBudgetBreakdownValues(metrics) {
  const m = metrics || {};
  const radio = m.radio || {};
  const isAbsolute = radio.power_unit === "dBm";
  const txDbm = isAbsolute ? lbFinite(m.tx_power_dbm) : null;
  const fsplDb = lbFinite(m.fspl_db);
  const health = linkHealth({ metrics: m });
  const cleanDbm = isAbsolute ? lbFinite(radio.expected_clean_signal_power) : null;
  let excessDb = null;
  if (
    cleanDbm !== null && txDbm !== null && fsplDb !== null &&
    [m.tx_gain_dbi, m.rx_gain_dbi, m.cable_loss_db].every((v) => lbFinite(v) !== null)
  ) {
    excessDb = txDbm + m.tx_gain_dbi + m.rx_gain_dbi - m.cable_loss_db - fsplDb - cleanDbm;
  }
  return { radio, txDbm, fsplDb, excessDb, health };
}

function rfPowerText(value, unit) {
  const power = lbFinite(value);
  if (power === null) return "—";
  return unit === "dBm" ? `${lbPlain(power, 2)} dBm` : `${Number(power.toPrecision(5))} relative linear`;
}

function rfSelectionSNR(radio) {
  if (radio.requested_modulation !== "auto") return "Fixed mode";
  const snr = lbFinite(radio.selection_snr_db);
  if (snr !== null) return `${lbPlain(snr, 2)} dB`;
  return { no_signal: "No signal", noise_free: "No noise", no_receiver: "No receiver" }[radio.snr_state] || "—";
}

function rfEstimateWindow(radio) {
  return radio.sample_count > 0
    ? `${radio.sample_count} samples · ${lbPlain(radio.interval_s * 1000, 3)} ms`
    : "—";
}

function updateLinkBudgetBreakdown(frame) {
  const grid = document.getElementById("link-budget-grid");
  if (!grid || !frame) return;
  const { radio, txDbm, fsplDb, excessDb, health } = linkBudgetBreakdownValues(frame.metrics);
  const set = (sel, text, statusClass) => lbSet(grid.querySelector(sel), text, statusClass);
  set("[data-lb-tx]", txDbm !== null ? `${lbPlain(txDbm, 1)} dBm` : "—");
  set("[data-lb-fspl]", fsplDb !== null ? `${lbPlain(fsplDb, 1)} dB` : "—");
  set("[data-lb-excess]", excessDb !== null ? `${lbSigned(excessDb, 1)} dB` : "—");
  set("[data-lb-rx]", rfPowerText(radio.observed_block_power, radio.power_unit));
  set("[data-lb-path-power]", rfPowerText(radio.path_power_sum, radio.power_unit));
  set("[data-lb-clean]", rfPowerText(radio.expected_clean_signal_power, radio.power_unit));
  set("[data-lb-noise]", rfPowerText(radio.expected_noise_power, radio.power_unit));
  set("[data-lb-snr]", health.snr_db !== null ? `${lbPlain(health.snr_db, 2)} dB` : "—");
  set("[data-lb-selection]", rfSelectionSNR(radio));
  set("[data-lb-window]", rfEstimateWindow(radio));
  const required = lbFinite(frame.metrics?.required_snr_db);
  set(
    "[data-lb-req]",
    required !== null ? `${lbPlain(required, 1)} dB (${health.modulation_label})` : "—"
  );
  const marginClass = health.margin_db === null ? "" : health.margin_db >= 10 ? "is-good" : health.margin_db >= 0 ? "is-warn" : "is-bad";
  set("[data-lb-margin]", health.margin_db !== null ? `${lbSigned(health.margin_db, 1)} dB` : "—", marginClass);
}
window.updateLinkBudgetBreakdown = updateLinkBudgetBreakdown;

// --- 1-click copy of the link-budget grid as Markdown ----------------------
// Copies the client-patched #link-budget-grid readouts as a Markdown table,
// and stashes the exact text on
// window.__chronosLastCopiedBudget for tests/automation. The capture-phase
// listener prevents the <details> toggle, so Copy never collapses the panel.

function buildLinkBudgetMarkdown() {
  const grid = document.getElementById("link-budget-grid");
  const read = (selector) => {
    const el = grid ? grid.querySelector(selector) : null;
    const text = el ? String(el.textContent || "").trim() : "";
    return text ? text.replace(/\|/g, "\\|") : "—";
  };
  const metrics = (window.lastFrame && window.lastFrame.metrics) || {};
  const gainCell = (value, unit) => {
    const n = lbFinite(value);
    return n === null ? "—" : `${lbPlain(n, 1)} ${unit}`;
  };
  const rows = [
    ["TX Power", read("[data-lb-tx]")],
    ["TX Gain", gainCell(metrics.tx_gain_dbi, "dBi")],
    ["RX Gain", gainCell(metrics.rx_gain_dbi, "dBi")],
    ["Cable Loss", gainCell(metrics.cable_loss_db, "dB")],
    ["Noise Figure", gainCell(metrics.noise_figure_db, "dB")],
    ["FSPL", read("[data-lb-fspl]")],
    ["Excess / wall loss", read("[data-lb-excess]")],
    ["Observed RX block", read("[data-lb-rx]")],
    ["Path power sum", read("[data-lb-path-power]")],
    ["Expected clean signal", read("[data-lb-clean]")],
    ["Noise Floor", read("[data-lb-noise]")],
    ["Estimated SNR", read("[data-lb-snr]")],
    ["Auto selection SNR", read("[data-lb-selection]")],
    ["Estimate window", read("[data-lb-window]")],
    ["Required SNR", read("[data-lb-req]")],
    ["Fade Margin", read("[data-lb-margin]")]
  ];
  return (
    [
      "## Link Budget",
      "",
      "| Metric | Value |",
      "| --- | --- |",
      ...rows.map(([name, value]) => `| ${name} | ${value} |`)
    ].join("\n") + "\n"
  );
}

function copyLinkBudgetMarkdown() {
  const md = buildLinkBudgetMarkdown();
  window.__chronosLastCopiedBudget = md;
  copyTextWithFallback(md, "Link budget copied");
  return md;
}
window.copyLinkBudgetMarkdown = copyLinkBudgetMarkdown;

document.addEventListener(
  "click",
  (event) => {
    const btn = closestFrom(event.target, '[data-action="copy-link-budget"]');
    if (!btn) return;
    event.preventDefault();
    event.stopPropagation();
    copyLinkBudgetMarkdown();
  },
  true
);

let configFileReadSeq = 0;

document.addEventListener("change", (event) => {
  const input = closestFrom(event.target, "#config-file-input");
  if (!input) return;
  const file = input.files && input.files[0];
  if (!file) return;
  const seq = ++configFileReadSeq;
  const done = (text) => {
    if (seq !== configFileReadSeq) return;
    const importEl = document.getElementById("config-import");
    if (importEl) importEl.value = text;
    document.getElementById("config-import-form")?.requestSubmit();
    input.value = "";
    toast("Config loaded");
  };
  if (typeof file.text === "function") {
    file.text().then(done).catch(() => {
      input.value = "";
    });
  } else {
    const reader = new FileReader();
    reader.onload = () => done(String(reader.result || ""));
    reader.onerror = () => {
      input.value = "";
    };
    reader.readAsText(file);
  }
});

window.addEventListener("keydown", (event) => {
  const key = event.key || "";
  if ((event.metaKey || event.ctrlKey) && !event.altKey && key.toLowerCase() === "k") {
    event.preventDefault();
    toggleCommandPalette();
    return;
  }
  if (isTyping(event)) return;
  if (event.metaKey || event.ctrlKey || event.altKey) return;
  const target = event.target;
  const tag = target && target.tagName ? target.tagName : "";
  if (key === "?") {
    event.preventDefault();
    openShortcuts();
    return;
  }
  if (key === " " || key === "Spacebar") {
    if (tag === "BUTTON" || tag === "A") return;
    event.preventDefault();
    togglePlayPause();
    return;
  }
  const lower = key.length === 1 ? key.toLowerCase() : key;
  if (lower === "s") {
    event.preventDefault();
    stepSimulation();
  } else if (lower === "r") {
    event.preventDefault();
    resetSimulation();
  } else if (lower === "h") {
    event.preventDefault();
    dispatchLayerToggle("heatmap", "RF Heatmap toggled");
  } else if (lower === "w") {
    if (event.repeat) return;
    event.preventDefault();
    toggleWalkTestRecording();
  } else if (lower === "t") {
    event.preventDefault();
    toggleTelemetryFreeze();
  } else if (lower === "a") {
    if (event.repeat) return;
    const stage = document.getElementById("sim-3d");
    if (stage && (target === stage || (typeof stage.contains === "function" && stage.contains(target)))) {
      return;
    }
    event.preventDefault();
    dispatchLayerToggle("antenna", "Antenna patterns toggled");
  } else if (lower === "m") {
    if (event.repeat) return;
    const stage = document.getElementById("sim-3d");
    if (stage && (target === stage || (typeof stage.contains === "function" && stage.contains(target)))) {
      return;
    }
    event.preventDefault();
    dispatchLayerToggle("measure", "RF tape measure toggled");
  } else if (key === "1" || key === "2" || key === "3" || key === "4" || key === "0" || lower === "f") {
    if (lower === "f" && event.repeat) return;
    const stage = document.getElementById("sim-3d");
    if (stage && (target === stage || (typeof stage.contains === "function" && stage.contains(target)))) {
      return;
    }
    event.preventDefault();
    if (lower === "f") {
      dispatchLayerToggle("fresnel", "Fresnel zones toggled");
    } else if (key === "1") {
      dispatchCamera("iso");
    } else if (key === "2") {
      dispatchCamera("top");
    } else if (key === "3") {
      dispatchCamera("side");
    } else if (key === "4") {
      dispatchCamera("los");
    } else if (key === "0") {
      dispatchCamera("fit");
    }
  }
});

// --- Layout splitters (telemetry dock + inspector rail) ------------------
// Drag state lives on <html> style custom properties (--chronos-dock-h /
// --chronos-rail-w), which LiveView morphs never touch, and persists to
// localStorage. Pointer drags are delegated so morphs that replace the
// splitter node do not lose the wiring.

let splittersWired = false;

function clampLayoutValue(value, min, max) {
  return Math.min(Math.max(value, min), max);
}

function applyDockHeight(heightPx, persist) {
  const max = Math.max(140, Math.round(window.innerHeight * 0.6));
  const clamped = clampLayoutValue(Math.round(heightPx), 140, max);
  document.documentElement.style.setProperty("--chronos-dock-h", `${clamped}px`);
  syncBenchDock();
  if (persist) {
    try {
      window.localStorage.setItem("chronos.dockH", `${clamped}px`);
    } catch (_error) {
      // Storage unavailable; the in-page size still applies.
    }
  }
  return clamped;
}

function applyRailWidth(widthPx, persist) {
  const clamped = clampLayoutValue(Math.round(widthPx), 260, 520);
  document.documentElement.style.setProperty("--chronos-rail-w", `${clamped}px`);
  if (persist) {
    try {
      window.localStorage.setItem("chronos.railW", `${clamped}px`);
    } catch (_error) {
      // Storage unavailable; the in-page size still applies.
    }
  }
  return clamped;
}

function currentVarPx(name, fallback) {
  const raw = getComputedStyle(document.documentElement).getPropertyValue(name).trim();
  const parsed = parseFloat(raw);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

function syncBenchDock() {
  const dock = document.querySelector(".measurement-shell #evidence-dock");
  const splitter = document.querySelector(".measurement-shell #bench-dock-splitter");
  if (!dock || !splitter) return;
  const root = document.documentElement;
  if (!matchMedia("(min-width: 1080px) and (min-height: 760px)").matches) {
    delete root.dataset.benchDockCollapsed;
  }
  const hidden = root.dataset.benchDockCollapsed === "true";
  const chosenHeight = currentVarPx("--chronos-dock-h", currentVarPx("--dock-h", 212));
  const max = Math.max(140, Math.round(innerHeight * 0.6));
  const height = hidden ? 0 : Math.min(max, root.dataset.dock === "expanded" ? Math.round(innerHeight * 0.46) : chosenHeight);
  splitter.setAttribute("aria-valuemin", "0");
  splitter.setAttribute("aria-valuemax", String(max));
  splitter.setAttribute("aria-valuenow", String(height));
  splitter.setAttribute("aria-valuetext", hidden ? "Collapsed" : height + " pixels");
  dock.inert = hidden;
  dock.setAttribute("aria-hidden", String(hidden));
}

function collapseBenchDock(collapsed) {
  if (!document.querySelector(".measurement-shell #evidence-dock")) return;
  const root = document.documentElement;
  if ((root.dataset.benchDockCollapsed === "true") === collapsed) return;
  if (collapsed) root.dataset.benchDockCollapsed = "true";
  else delete root.dataset.benchDockCollapsed;
  window.dispatchEvent(new Event("resize"));
}

function exitDockExpanded() {
  document.documentElement.removeAttribute("data-dock");
  document.querySelectorAll('[data-dock="expanded"]').forEach((el) => {
    el.removeAttribute("data-dock");
  });
  const expandBtn = document.querySelector("button[data-telemetry-expand]");
  if (expandBtn) {
    expandBtn.textContent = "Expand";
    expandBtn.setAttribute("aria-pressed", "false");
  }
}

function resetSplitterSize(kind) {
  if (kind === "dock") {
    document.documentElement.style.removeProperty("--chronos-dock-h");
    try {
      window.localStorage.removeItem("chronos.dockH");
    } catch (_error) {}
  } else {
    document.documentElement.style.removeProperty("--chronos-rail-w");
    try {
      window.localStorage.removeItem("chronos.railW");
    } catch (_error) {}
  }
  window.dispatchEvent(new Event("resize"));
}

function initLayoutSplitters() {
  try {
    const savedDock = window.localStorage.getItem("chronos.dockH");
    if (savedDock) document.documentElement.style.setProperty("--chronos-dock-h", savedDock);
  } catch (_error) {}
  try {
    const savedRail = window.localStorage.getItem("chronos.railW");
    if (savedRail) applyRailWidth(parseFloat(savedRail), false);
  } catch (_error) {}
  syncBenchDock();
  if (splittersWired) return;
  splittersWired = true;
  window.addEventListener("resize", syncBenchDock);

  let drag = null;

  const onPointerDown = (event) => {
    const splitter = closestFrom(event.target, "[data-splitter]");
    if (!splitter) return;
    const kind = splitter.getAttribute("data-splitter");
    if (kind !== "dock" && kind !== "rail") return;
    event.preventDefault();
    if (kind === "dock") {
      collapseBenchDock(false);
      exitDockExpanded();
    }
    drag = {
      kind,
      startX: event.clientX,
      startY: event.clientY,
      startDock: currentVarPx("--chronos-dock-h", currentVarPx("--dock-h", 212)),
      startRail: currentVarPx("--chronos-rail-w", currentVarPx("--rail-w", 340))
    };
    try {
      splitter.setPointerCapture(event.pointerId);
    } catch (_error) {}
    splitter.classList.add("is-dragging");
    document.body.classList.add(kind === "dock" ? "is-dock-dragging" : "is-rail-dragging");
  };

  const onPointerMove = (event) => {
    if (!drag) return;
    if (drag.kind === "dock") {
      applyDockHeight(drag.startDock - (event.clientY - drag.startY), true);
    } else {
      applyRailWidth(drag.startRail - (event.clientX - drag.startX), true);
    }
  };

  const endDrag = (event) => {
    if (!drag) return;
    const kind = drag.kind;
    drag = null;
    document
      .querySelectorAll("[data-splitter].is-dragging")
      .forEach((el) => el.classList.remove("is-dragging"));
    document.body.classList.remove("is-dock-dragging", "is-rail-dragging");
    const splitter = closestFrom(event.target, "[data-splitter]");
    if (splitter && typeof splitter.releasePointerCapture === "function" && event.pointerId != null) {
      try {
        splitter.releasePointerCapture(event.pointerId);
      } catch (_error) {}
    }
    void kind;
    window.dispatchEvent(new Event("resize"));
  };

  document.addEventListener("pointerdown", onPointerDown);
  document.addEventListener("pointermove", onPointerMove);
  document.addEventListener("pointerup", endDrag);
  document.addEventListener("pointercancel", endDrag);

  document.addEventListener("dblclick", (event) => {
    const splitter = closestFrom(event.target, "[data-splitter]");
    if (!splitter) return;
    const kind = splitter.getAttribute("data-splitter");
    if (kind === "dock" || kind === "rail") resetSplitterSize(kind);
  });

  document.addEventListener("keydown", (event) => {
    const splitter = closestFrom(event.target, "[data-splitter]");
    if (!splitter) return;
    const kind = splitter.getAttribute("data-splitter");
    if (kind !== "dock" && kind !== "rail") return;
    const step = event.shiftKey ? 32 : 8;
    let handled = true;
    if (kind === "dock") {
      const current = currentVarPx("--chronos-dock-h", currentVarPx("--dock-h", 212));
      const isBench = Boolean(splitter.closest(".measurement-shell"));
      if (isBench && (event.key === "Enter" || event.key === "Home")) {
        const collapsed = event.key === "Home" || document.documentElement.dataset.benchDockCollapsed !== "true";
        collapseBenchDock(collapsed);
      } else if (event.key === "ArrowUp") {
        collapseBenchDock(false);
        exitDockExpanded();
        applyDockHeight(current + step, true);
      } else if (event.key === "ArrowDown") {
        collapseBenchDock(false);
        exitDockExpanded();
        applyDockHeight(current - step, true);
      } else if (event.key === "Home") applyDockHeight(140, true);
      else if (event.key === "End") {
        collapseBenchDock(false);
        applyDockHeight(Math.round(window.innerHeight * 0.6), true);
      } else handled = false;
    } else {
      const current = currentVarPx("--chronos-rail-w", currentVarPx("--rail-w", 340));
      if (event.key === "ArrowLeft") applyRailWidth(current + step, true);
      else if (event.key === "ArrowRight") applyRailWidth(current - step, true);
      else if (event.key === "Home") applyRailWidth(520, true);
      else if (event.key === "End") applyRailWidth(260, true);
      else handled = false;
    }
    if (handled) {
      event.preventDefault();
      window.dispatchEvent(new Event("resize"));
    }
  });
}
window.initLayoutSplitters = initLayoutSplitters;

// --- Live RX walk-test recorder -------------------------------------------
// Record walk samples only when the selected simulation time advances.
// The UndoKeys hook relays selected frames, including replacement renders.

let lastFrame = null;
let walkRecording = false;
let walkBuffer = [];
let walkSegmentId = 0;
let walkDistance = 0;
let walkPrevRx = null;
let walkSegmentPending = false;
let walkWired = false;
let walkMetric = "rssi";
const WALK_CAPACITY = 6000;

function emitWalkTest() {
  window.__chronosWalkState = { samples: walkBuffer, metric: walkMetric, recording: walkRecording };
  window.dispatchEvent(new CustomEvent("chronos:walktest", { detail: { samples: walkBuffer, metric: walkMetric, recording: walkRecording } }));
}

function walkFinite(value) {
  const n = Number(value);
  return Number.isFinite(n) ? n : null;
}

function frameRxPos(frame) {
  const nodes = (frame && frame.nodes) || [];
  const rx = nodes.find((node) => node.type === "rx") || nodes[1] || null;
  if (!rx || !Array.isArray(rx.pos) || rx.pos.length < 3) return null;
  const x = walkFinite(rx.pos[0]);
  const y = walkFinite(rx.pos[1]);
  const z = walkFinite(rx.pos[2]);
  if (x === null || y === null || z === null) return null;
  return { x, y, z };
}

// RSSI units follow the frame's link-budget mode (mirrors the server
// readout): :absolute is calibrated dBm, :physical is a relative dB power
// (10*log10 of the linear sample power), and :normalized carries the raw
// linear power. Relative values must never be labeled dBm.
function walkRssiUnit(mode) {
  if (mode === "absolute") return "dBm";
  if (mode === "physical") return "dB";
  return "lin";
}

function walkSampleRssi(sample) {
  if (!sample) return null;
  if (sample.rssi !== null && sample.rssi !== undefined) return sample.rssi;
  return sample.rssi_dbm !== null && sample.rssi_dbm !== undefined ? sample.rssi_dbm : null;
}

function walkCurrentUnit() {
  for (let i = walkBuffer.length - 1; i >= 0; i -= 1) {
    const sample = walkBuffer[i];
    if (sample.rssi_unit) return sample.rssi_unit;
    if (sample.link_budget_mode) return walkRssiUnit(sample.link_budget_mode);
    if (sample.rssi_dbm !== null && sample.rssi_dbm !== undefined) return "dBm";
  }
  const frame = window.lastFrame || lastFrame;
  const metrics = (frame && frame.metrics) || {};
  return walkRssiUnit(metrics.link_budget_mode ? String(metrics.link_budget_mode) : "");
}

function formatWalkValue(value, unit) {
  if (value === null || value === undefined || !Number.isFinite(value)) return "—";
  return unit === "lin" ? String(parseFloat(value.toFixed(4))) : value.toFixed(1);
}

function activeScenarioId() {
  return document.querySelector('button[phx-click="scenario"].is-active')?.getAttribute("phx-value-id") || null;
}

function coherentWalkSample(frame) {
  const metrics = (frame && frame.metrics) || {};
  const received = walkFinite(metrics.received_power);
  const noiseDbm = walkFinite(metrics.noise_power_dbm);
  const mode = metrics.link_budget_mode ? String(metrics.link_budget_mode) : "normalized";
  const unit = walkRssiUnit(mode);
  let rssi = null;
  if (received !== null && received > 0) {
    if (mode === "absolute") rssi = 10 + 10 * Math.log10(received);
    else if (mode === "physical") rssi = 10 * Math.log10(received);
    else rssi = received;
  }
  let snrDb = null;
  if (unit === "dBm" && rssi !== null && noiseDbm !== null) snrDb = rssi - noiseDbm;
  else if (walkFinite(metrics.snr_db) !== null) snrDb = walkFinite(metrics.snr_db);
  const pos = frameRxPos(frame);
  return {
    tick: walkFinite(frame && frame.tick) != null ? Math.round(walkFinite(frame.tick)) : 0,
    t_s: walkFinite(frame && frame.time_s) || 0,
    rx_x: pos ? pos.x : 0,
    rx_y: pos ? pos.y : 0,
    rx_z: pos ? pos.z : 0,
    has_pos: Boolean(pos),
    segment: walkSegmentId,
    rssi,
    rssi_dbm: unit === "dBm" ? rssi : null,
    rssi_unit: unit,
    link_budget_mode: mode,
    snr_db: snrDb,
    ber: walkFinite(metrics.ber),
    path_count: walkFinite(metrics.path_count),
    carrier_freq_hz: walkFinite(metrics.carrier_freq_hz),
    scenario: activeScenarioId(),
    dist_m: 0
  };
}

function walkStats() {
  const unit = walkCurrentUnit();
  const rssis = walkBuffer
    .map((s) => walkSampleRssi(s))
    .filter((v) => v !== null && v !== undefined && Number.isFinite(v));
  const snrs = walkBuffer.map((s) => s.snr_db).filter((v) => v !== null && Number.isFinite(v));
  const outagePct = snrs.length ? (snrs.filter((v) => v < 10.0).length / snrs.length) * 100 : null;
  const avg = (arr) => (arr.length ? arr.reduce((a, b) => a + b, 0) / arr.length : null);
  return {
    count: walkBuffer.length,
    unit,
    rssiMin: rssis.length ? Math.min(...rssis) : null,
    rssiAvg: avg(rssis),
    rssiMax: rssis.length ? Math.max(...rssis) : null,
    snrAvg: avg(snrs),
    outagePct,
    distance: walkDistance
  };
}

function formatWalkDb(value) {
  return value === null || value === undefined || !Number.isFinite(value)
    ? "—"
    : value.toFixed(1);
}

function syncWalkExportButton() {
  const exportBtn = document.querySelector('#walk-test [data-walk-action="export"]');
  if (exportBtn) exportBtn.disabled = walkBuffer.length === 0;
  const exportJsonBtn = document.querySelector('#walk-test [data-walk-action="export-json"]');
  if (exportJsonBtn) exportJsonBtn.disabled = walkBuffer.length === 0;
}

function syncWalkStripLabel() {
  const root = document.getElementById("walk-test");
  if (!root) return;
  const strip = root.querySelector(".walk-strip");
  if (strip) {
    strip.setAttribute(
      "aria-label",
      walkMetric === "snr" ? "Walk-test SNR sparkline" : "Walk-test RSSI sparkline"
    );
  }
}

function updateWalkHud() {
  const hud = document.querySelector("[data-walk-hud]");
  syncWalkExportButton();
  syncWalkStripLabel();
  if (!hud) return;
  const stats = walkStats();
  if (
    walkMetric === "snr" &&
    walkBuffer.length > 0 &&
    !walkBuffer.some((s) => s.snr_db !== null && s.snr_db !== undefined && Number.isFinite(s.snr_db))
  ) {
    hud.textContent = "SNR unavailable in this link-budget mode";
    return;
  }
  const unit = stats.unit || "lin";
  hud.textContent = `RSSI ${formatWalkValue(stats.rssiMin, unit)}/${formatWalkValue(
    stats.rssiAvg,
    unit
  )}/${formatWalkValue(stats.rssiMax, unit)} ${unit} · SNR avg ${formatWalkDb(
    stats.snrAvg
  )} dB · walked ${stats.distance.toFixed(1)}m · ${stats.count} pts${
    stats.outagePct != null ? ` · Outage ${stats.outagePct.toFixed(1)}%` : ""
  }`;
}

function drawWalkSparkline() {
  const root = document.getElementById("walk-test");
  if (!root) return;
  const canvas = root.querySelector(".walk-strip");
  if (!canvas || typeof canvas.getContext !== "function") return;
  canvas.setAttribute(
    "aria-label",
    walkMetric === "snr" ? "Walk-test SNR sparkline" : "Walk-test RSSI sparkline"
  );
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const styles = getComputedStyle(document.documentElement);
  const cssVar = (name, fallback) => {
    const value = styles.getPropertyValue(name).trim();
    return value || fallback;
  };
  const lineColor = cssVar("--chronos-walk-line", cssVar("--accent-primary", cssVar("--cyan", "")));
  const gridColor = cssVar("--chronos-walk-grid", cssVar("--border-subtle", cssVar("--border-divider", "")));
  const textColor = cssVar("--chronos-walk-text", cssVar("--text-dim", cssVar("--muted", "")));
  const bgColor = cssVar("--chronos-walk-bg", cssVar("--bg-canvas", cssVar("--bg", "")));

  const width = canvas.clientWidth || canvas.width || 0;
  const height = canvas.clientHeight || canvas.height || 0;
  if (width < 8 || height < 8) return;
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const targetW = Math.round(width * dpr);
  const targetH = Math.round(height * dpr);
  if (canvas.width !== targetW || canvas.height !== targetH) {
    canvas.width = targetW;
    canvas.height = targetH;
  }
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, width, height);
  if (bgColor) {
    ctx.fillStyle = bgColor;
    ctx.fillRect(0, 0, width, height);
  }
  const metricUnit = walkMetric === "snr" ? "dB" : walkCurrentUnit();
  const values = walkBuffer
    .map((s) => (walkMetric === "snr" ? s.snr_db : s.rssi_dbm ?? walkSampleRssi(s)))
    .filter((v) => v !== null && v !== undefined && Number.isFinite(v));
  if (!values.length) return;
  const min = Math.min(...values);
  const max = Math.max(...values);
  const span = max - min || 1;
  const pad = 3;
  const plotH = Math.max(height - pad * 2, 1);
  if (gridColor) {
    ctx.strokeStyle = gridColor;
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(0, pad + 0.5);
    ctx.lineTo(width, pad + 0.5);
    ctx.moveTo(0, height - pad - 0.5);
    ctx.lineTo(width, height - pad - 0.5);
    ctx.stroke();
  }
  if (lineColor) {
    ctx.strokeStyle = lineColor;
    ctx.lineWidth = 1.5;
    ctx.lineJoin = "round";
    ctx.beginPath();
    values.forEach((value, index) => {
      const x = values.length === 1 ? 0 : (index / (values.length - 1)) * (width - 1);
      const y = pad + (1 - (value - min) / span) * plotH;
      if (index === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    });
    ctx.stroke();
  }
  if (textColor) {
    ctx.fillStyle = textColor;
    ctx.font = `11px ${cssVar("--font-mono", "monospace")}`;
    ctx.textBaseline = "top";
    ctx.fillText(`${formatWalkValue(min, metricUnit)} ${metricUnit}`, 4, pad);
  }
}

function clearWalkTest() {
  walkBuffer = [];
  walkSegmentId = 0;
  walkDistance = 0;
  walkPrevRx = null;
  walkSegmentPending = false;
  updateWalkHud();
  syncWalkExportButton();
  drawWalkSparkline();
  emitWalkTest();
}

function downloadBlob(blob, filename) {
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  document.body.appendChild(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function exportWalkCsv() {
  if (!walkBuffer.length) {
    toast("Nothing recorded yet");
    return;
  }
  const unit = walkCurrentUnit();
  const rssiHeader = unit === "dBm" ? "rssi_dbm" : unit === "dB" ? "rssi_db" : "rssi_lin";
  const header = `tick,t_s,rx_x,rx_y,rx_z,${rssiHeader},snr_db,ber,path_count,dist_m`;
  const fmt = (value) => (value === null || value === undefined || !Number.isFinite(value) ? "" : value);
  const rows = walkBuffer.map((s) =>
    [s.tick, s.t_s, s.rx_x, s.rx_y, s.rx_z, walkSampleRssi(s), s.snr_db, s.ber, s.path_count, s.dist_m]
      .map(fmt)
      .join(",")
  );
  const csv = [header, ...rows].join("\n") + "\n";
  const tickN = lastFrame && Number.isFinite(Number(lastFrame.tick)) ? Math.round(Number(lastFrame.tick)) : 0;
  downloadBlob(new Blob([csv], { type: "text/csv;charset=utf-8" }), `chronos-walk-test-tick${tickN}.csv`);
  toast("Walk-test CSV saved");
}

function exportWalkJson() {
  if (!walkBuffer.length) {
    toast("Nothing recorded yet");
    return;
  }
  const frame = window.lastFrame || lastFrame;
  const metrics = (frame && frame.metrics) || {};
  const tickN = frame && Number.isFinite(Number(frame.tick)) ? Math.round(Number(frame.tick)) : 0;
  const stats = walkStats();
  const rssiUnits = new Set(
    walkBuffer
      .filter((s) => {
        const v = walkSampleRssi(s);
        return v !== null && v !== undefined && Number.isFinite(v);
      })
      .map((s) => s.rssi_unit)
      .filter((u) => u !== null && u !== undefined && u !== "")
  );
  const mixedUnits = rssiUnits.size > 1;
  const exportStats = mixedUnits
    ? { ...stats, unit: "mixed", mixed_units: true, rssiMin: null, rssiAvg: null, rssiMax: null }
    : stats;
  const scenarios = new Set(walkBuffer.map((s) => s.scenario).filter((v) => v !== null && v !== undefined));
  const exportScenario =
    scenarios.size === 1 ? [...scenarios][0] : scenarios.size > 1 ? "mixed" : activeScenarioId();
  const payload = {
    schema_version: 1,
    exported_at: new Date().toISOString(),
    scenario: exportScenario,
    tick: tickN,
    export_frame_tick: tickN,
    export_carrier_freq_hz: walkFinite(metrics.carrier_freq_hz),
    metric: walkMetric,
    stats: exportStats,
    samples: walkBuffer
  };
  downloadBlob(
    new Blob([JSON.stringify(payload, null, 2)], { type: "application/json;charset=utf-8" }),
    `chronos-walk-test-tick${tickN}.json`
  );
  toast("Walk-test JSON saved");
}

function setWalkRecording(next) {
  const wasRecording = walkRecording;
  walkRecording = Boolean(next);
  if (walkRecording && !wasRecording) {
    walkSegmentId += 1;
    walkSegmentPending = false;
  }
  const toggle = document.querySelector('#walk-test [data-walk-action="toggle"]');
  if (toggle) {
    toggle.setAttribute("aria-pressed", walkRecording ? "true" : "false");
    toggle.textContent = walkRecording ? "Stop" : "Walk-Test";
    toggle.classList.toggle("is-active", walkRecording);
  }
  if (walkRecording) walkPrevRx = frameRxPos(lastFrame);
  emitWalkTest();
}

function initWalkTest() {
  if (walkWired) return;
  walkWired = true;
  window.addEventListener("chronos:timeline-reset", () => {
    lastFrame = null;
    if (walkRecording) walkSegmentPending = true;
  });
  window.addEventListener("chronos:frame", (event) => {
    const frame = event.detail;
    const previous = lastFrame;
    lastFrame = frame;
    window.lastFrame = frame;
    updateLinkBudgetBreakdown(frame);
    if (!walkRecording || !frame) return;
    const pos = frameRxPos(frame);
    const advanced = previous && frame.tick > previous.tick && frame.time_s > previous.time_s;
    const changedMode = previous?.metrics?.link_budget_mode !== frame.metrics?.link_budget_mode;
    if (!advanced) {
      const moved = pos?.x !== walkPrevRx?.x || pos?.y !== walkPrevRx?.y || pos?.z !== walkPrevRx?.z;
      if (!previous || frame.tick < previous.tick || frame.time_s < previous.time_s || changedMode || moved) {
        walkSegmentPending = true;
      }
      walkPrevRx = pos;
      return;
    }
    if (walkSegmentPending || changedMode) {
      walkSegmentId += 1;
      walkSegmentPending = false;
    }

    const sample = coherentWalkSample(frame);
    if (pos && walkPrevRx) {
      const dx = pos.x - walkPrevRx.x;
      const dy = pos.y - walkPrevRx.y;
      const dz = pos.z - walkPrevRx.z;
      walkDistance += Math.sqrt(dx * dx + dy * dy + dz * dz);
    }
    walkPrevRx = pos;
    sample.dist_m = walkDistance;
    walkBuffer.push(sample);
    if (walkBuffer.length > WALK_CAPACITY) {
      walkBuffer.splice(0, walkBuffer.length - WALK_CAPACITY);
    }
    syncWalkExportButton();
    updateWalkHud();
    drawWalkSparkline();
    emitWalkTest();
  });
  document.addEventListener("click", (event) => {
    const root = document.getElementById("walk-test");
    if (!root) return;
    const metricBtn = closestFrom(event.target, "[data-walk-metric]");
    if (metricBtn && root.contains(metricBtn)) {
      walkMetric = metricBtn.getAttribute("data-walk-metric") === "snr" ? "snr" : "rssi";
      const strip = root.querySelector(".walk-strip");
      if (strip) {
        strip.setAttribute(
          "aria-label",
          walkMetric === "snr" ? "Walk-test SNR sparkline" : "Walk-test RSSI sparkline"
        );
      }
      root.querySelectorAll("[data-walk-metric]").forEach((b) => {
        const active = b === metricBtn;
        b.setAttribute("aria-pressed", active ? "true" : "false");
        b.classList.toggle("is-active", active);
      });
      updateWalkHud();
      drawWalkSparkline();
      emitWalkTest();
      return;
    }
    const btn = closestFrom(event.target, "[data-walk-action]");
    if (!btn || !root.contains(btn)) return;
    const action = btn.getAttribute("data-walk-action");
    if (action === "toggle") {
      setWalkRecording(!walkRecording);
      toast(walkRecording ? "Walking… recording RX" : "Walk-test stopped");
    } else if (action === "clear") {
      clearWalkTest();
      toast("Walk-test cleared");
    } else if (action === "export") {
      exportWalkCsv();
    } else if (action === "export-json") {
      exportWalkJson();
    }
  });
  syncWalkExportButton();
  updateWalkHud();
  drawWalkSparkline();
  emitWalkTest();
}
window.initWalkTest = initWalkTest;

// --- 1-click stage PNG snapshot + copy scene JSON -------------------------

function isStageVisible(el) {
  if (!el) return false;
  if (el.hidden) return false;
  if (el.classList.contains("hidden")) return false;
  if (typeof window.getComputedStyle === "function") {
    const style = window.getComputedStyle(el);
    if (style.display === "none" || style.visibility === "hidden") return false;
  }
  return true;
}

function frameTick() {
  const frame = window.lastFrame || lastFrame;
  const tick = frame && Number.isFinite(Number(frame.tick)) ? Number(frame.tick) : 0;
  return Math.round(tick);
}

function snapshotStage() {
  const stage3d = document.getElementById("sim-3d");
  const canvasEl = document.getElementById("sim-canvas");
  if (stage3d && isStageVisible(stage3d)) {
    return new Promise((resolve) => {
      let settled = false;
      const onReady = (event) => {
        if (settled) return;
        settled = true;
        window.removeEventListener("chronos:snapshot-ready", onReady);
        const blob = event.detail && event.detail.blob;
        if (blob) {
          downloadBlob(blob, `chronos-stage-tick${frameTick()}.png`);
          toast("Stage PNG saved");
        } else {
          toast("Snapshot failed");
        }
        resolve(Boolean(blob));
      };
      window.addEventListener("chronos:snapshot-ready", onReady);
      stage3d.dispatchEvent(new CustomEvent("chronos:snapshot", { bubbles: true }));
      window.setTimeout(() => {
        if (settled) return;
        settled = true;
        window.removeEventListener("chronos:snapshot-ready", onReady);
        toast("Snapshot timed out");
        resolve(false);
      }, 2000);
    });
  }
  if (canvasEl && isStageVisible(canvasEl)) {
    const canvas = canvasEl.querySelector("canvas");
    if (canvas && typeof canvas.toBlob === "function") {
      canvas.toBlob((blob) => {
        if (blob) {
          downloadBlob(blob, `chronos-stage-tick${frameTick()}.png`);
          toast("Stage PNG saved");
        } else {
          toast("Snapshot failed");
        }
      }, "image/png");
      return Promise.resolve(true);
    }
  }
  toast("No visible stage");
  return Promise.resolve(false);
}

function readTextValue(id) {
  const el = document.getElementById(id);
  if (!el) return "";
  return "value" in el ? String(el.value || "") : String(el.textContent || "");
}

function copyTextWithFallback(text, successMessage) {
  const done = () => toast(successMessage);
  const fallback = () => {
    const textarea = document.createElement("textarea");
    textarea.value = text;
    textarea.setAttribute("readonly", "");
    textarea.style.position = "fixed";
    textarea.style.opacity = "0";
    document.body.appendChild(textarea);
    textarea.focus();
    textarea.select();
    let ok = false;
    try {
      ok = document.execCommand("copy");
    } catch (_error) {
      ok = false;
    }
    textarea.remove();
    if (ok) done();
    else toast("Copy failed — select and copy manually");
    return ok;
  };
  if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
    navigator.clipboard.writeText(text).then(done).catch(() => fallback());
  } else {
    fallback();
  }
}

function parseConfigText(text) {
  const out = {};
  String(text || "")
    .split(/\r?\n/)
    .forEach((line) => {
      const trimmed = line.trim();
      if (!trimmed || trimmed.startsWith("#")) return;
      const eq = trimmed.indexOf("=");
      if (eq === -1) return;
      const key = trimmed.slice(0, eq).trim();
      const value = trimmed.slice(eq + 1).trim();
      if (key) out[key] = value;
    });
  return out;
}

function copySceneJson() {
  const frame = window.lastFrame || lastFrame;
  const payload = {
    share_url: readTextValue("share-url") || window.location.href,
    config: parseConfigText(readTextValue("config-export")),
    scenario: frame && frame.scenario != null ? frame.scenario : readTextValue("scenario") || null,
    tick: frameTick()
  };
  copyTextWithFallback(JSON.stringify(payload, null, 2), "Scene JSON copied");
}

function rfReportFinite(value) {
  if (value === null || value === undefined || value === "") return null;
  const n = Number(value);
  return Number.isFinite(n) ? n : null;
}

function rfReportFmt(value, decimals) {
  const n = rfReportFinite(value);
  return n === null ? "—" : n.toFixed(decimals);
}

function rfReportSelectLabel(id) {
  const el = document.getElementById(id);
  if (!el) return null;
  if (el.selectedIndex >= 0 && el.options && el.options[el.selectedIndex]) {
    const text = el.options[el.selectedIndex].textContent;
    if (text && text.trim()) return text.trim();
  }
  return readTextValue(id) || null;
}

function rfReportCell(value) {
  return String(value == null ? "—" : value).replace(/\|/g, "\\|").replace(/\r?\n/g, " ");
}

function rfRayBounces(path) {
  const direct = ["bounces", "bounce_count", "num_bounces", "reflection_count", "bounceCount"]
    .map((key) => rfReportFinite(path && path[key]))
    .find((v) => v !== null);
  if (direct !== undefined && direct !== null) return Math.round(direct);
  const points = path && Array.isArray(path.points) ? path.points : null;
  return points ? Math.max(points.length - 2, 0) : null;
}

function buildRfReportMarkdown() {
  const frame = window.lastFrame || lastFrame;
  const metrics = (frame && frame.metrics) || {};
  const config = parseConfigText(readTextValue("config-export"));
  const shareUrl = new URL(readTextValue("share-url") || window.location.href, window.location.origin).href;
  const scenario =
    frame && frame.scenario != null
      ? String(frame.scenario)
      : config.scenario || readTextValue("scenario") || "—";
  const tick = frameTick();
  const timeS = rfReportFinite(frame && frame.time_s);
  const carrierLabel = rfReportSelectLabel("carrier-freq");
  const carrierHz =
    rfReportFinite(metrics.carrier_freq_hz) ??
    rfReportFinite(config.carrier_freq_hz) ??
    rfReportFinite(readTextValue("carrier-freq"));
  const carrierBand =
    carrierHz !== null
      ? `${carrierLabel || "—"} (${carrierHz >= 1e9 ? `${(carrierHz / 1e9).toFixed(2)} GHz` : `${(carrierHz / 1e6).toFixed(1)} MHz`}, ${Math.round(carrierHz)} Hz)`
      : carrierLabel || "—";
  const sampleRateLabel = rfReportSelectLabel("sample-rate");
  const sampleRate =
    rfReportFinite(metrics.sample_rate) ??
    rfReportFinite(config.sample_rate) ??
    rfReportFinite(readTextValue("sample-rate"));
  const sampleRateText =
    sampleRate !== null
      ? `${sampleRateLabel || "—"} (${Math.round(sampleRate)} Hz)`
      : sampleRateLabel || "—";
  const linkBudgetMode =
    metrics.link_budget_mode != null
      ? String(metrics.link_budget_mode)
      : config.link_budget || "—";

  const { radio, excessDb, health } = linkBudgetBreakdownValues(metrics);
  const bandwidthHz = rfReportFinite(metrics.bandwidth_hz);
  const requiredSnrDb = metrics.required_snr_db ?? 10;
  const modulationLabel = health.modulation_label;
  const ber = rfReportFinite(metrics.ber);

  const paths = (frame && frame.paths) || [];
  let totalPower = 0;
  let firstMoment = 0;
  let secondMoment = 0;
  for (const path of paths) {
    const gainAbs = Math.abs(Number(path && path.gain) || 0);
    const power = gainAbs * gainAbs;
    if (power <= 0) continue;
    const tau = Number(path && path.delay_s) || 0;
    totalPower += power;
    firstMoment += power * tau;
    secondMoment += power * tau * tau;
  }
  // Multipath statistics are only defined when there is at least one path
  // with positive power. With no paths (totalPower <= 0) they are
  // unavailable — never report them as a zero/flat channel.
  const multipath = { available: false, rmsDelayNs: null, coherenceBwHz: null };
  let sigmaTauS = 0;
  if (totalPower > 0) {
    const meanTau = firstMoment / totalPower;
    const meanTau2 = secondMoment / totalPower;
    const variance = meanTau2 - meanTau * meanTau;
    // Preserve nonzero spreads below 1 ps: only a (numerically) zero
    // variance at/below 1e-18 s counts as floating-point zero.
    sigmaTauS = variance > 0 ? Math.sqrt(Math.max(0, variance)) : 0;
    if (sigmaTauS <= 1e-18) sigmaTauS = 0;
    const sigmaTauNs = sigmaTauS * 1e9;
    // Bc = 0.2 / στ (see docs/design/physics-depth.md, "|H(f)|" note).
    const coherenceBwHz = sigmaTauS > 1e-18 ? 0.2 / sigmaTauS : null;
    multipath.available = true;
    multipath.rmsDelayNs = sigmaTauNs;
    multipath.coherenceBwHz = coherenceBwHz;
  }
  const sigmaTauNs = multipath.rmsDelayNs;
  const sigmaTauLabel =
    sigmaTauNs === null
      ? "N/A (no paths)"
      : sigmaTauNs > 0 && sigmaTauNs < 0.01
        ? `${(sigmaTauNs * 1000).toFixed(2)} ps (${sigmaTauNs.toFixed(5)} ns)`
        : `${sigmaTauNs.toFixed(2)} ns`;
  const coherenceBwHz = multipath.coherenceBwHz;
  const bcLabel =
    coherenceBwHz === null
      ? sigmaTauNs === null
        ? "N/A (no paths)"
        : "Flat (zero delay spread)"
      : coherenceBwHz >= 1e9
        ? `${(coherenceBwHz / 1e9).toFixed(2)} GHz`
        : coherenceBwHz >= 1e6
          ? `${(coherenceBwHz / 1e6).toFixed(2)} MHz`
          : coherenceBwHz >= 1e3
            ? `${(coherenceBwHz / 1e3).toFixed(2)} kHz`
            : `${coherenceBwHz.toFixed(2)} Hz`;
  const rays = paths
    .map((path, index) => ({
      index,
      kind: (path && path.kind) || "los",
      bounces: rfRayBounces(path),
      delayNs: rayPathDelayNs(path),
      powerDb: rayPathPowerDb(path),
      dopplerHz: rayPathDopplerHz(path)
    }))
    .sort((a, b) => {
      const pa = a.powerDb === null ? -Infinity : a.powerDb;
      const pb = b.powerDb === null ? -Infinity : b.powerDb;
      return pb - pa;
    })
    .slice(0, 12);

  const walkCount = walkBuffer.length;
  const walk = walkCount > 0 ? walkStats() : null;
  const walkUnit = walk && walk.unit ? walk.unit : "—";

  const lines = [
    "# Chronos-DSP RF Link Report",
    "",
    ...(bandwidthHz !== null && Number.isFinite(bandwidthHz)
      ? [
          `- **Channel Bandwidth:** ${
            bandwidthHz >= 1e6
              ? `${parseFloat((bandwidthHz / 1e6).toFixed(3))} MHz`
              : bandwidthHz >= 1e3
                ? `${parseFloat((bandwidthHz / 1e3).toFixed(3))} kHz`
                : `${parseFloat(bandwidthHz.toFixed(3))} Hz`
          }`,
          ""
        ]
      : []),
    "## Session Summary",
    "",
    "| Field | Value |",
    "| --- | --- |",
    `| Scenario | ${rfReportCell(scenario)} |`,
    `| Tick | ${tick} |`,
    `| Time | ${rfReportFmt(timeS, 2)} s |`,
    `| Carrier Band | ${rfReportCell(carrierBand)} |`,
    `| Sample Rate | ${rfReportCell(sampleRateText)} |`,
    `| Link Budget Mode | ${rfReportCell(linkBudgetMode)} |`,
    `| Modulation | ${rfReportCell(modulationLabel)} |`,
    `| Receiver | ${rfReportCell(metrics.rx_id || "—")} |`,
    `| DSP paths used | ${rfReportFmt(metrics.path_count, 0)} |`,
    `| DSP engine | ${rfReportCell(radio.engine || "—")} |`,
    `| Effective noise seed | ${rfReportFmt(radio.noise_seed, 0)} |`,
    `| Signal estimate method | ${rfReportCell(radio.estimator || "—")} |`,
    `| Required SNR (dB) | ${rfReportFmt(requiredSnrDb, 2)} |`,
    `| Share URL | ${rfReportCell(shareUrl)} |`,
    "",
    "## Link Budget",
    "",
    "| Metric | Value |",
    "| --- | --- |",
    `| TX Power (dBm) | ${rfReportFmt(rfReportFinite(metrics.tx_power_dbm) ?? rfReportFinite(config.tx_power), 1)} |`,
    `| Cable Loss (dB) | ${rfReportFmt(rfReportFinite(metrics.cable_loss_db) ?? rfReportFinite(config.cable_loss_db), 2)} |`,
    `| Noise Figure (dB) | ${rfReportFmt(rfReportFinite(metrics.noise_figure_db) ?? rfReportFinite(config.noise_figure_db), 2)} |`,
    `| TX Gain (dBi) | ${rfReportFmt(rfReportFinite(metrics.tx_gain_dbi) ?? rfReportFinite(config.tx_gain_dbi), 1)} |`,
    `| RX Gain (dBi) | ${rfReportFmt(rfReportFinite(metrics.rx_gain_dbi) ?? rfReportFinite(config.rx_gain_dbi), 1)} |`,
    `| FSPL (dB) | ${rfReportFmt(metrics.fspl_db, 2)} |`,
    `| Shadow Loss (dB) | ${rfReportFmt(metrics.shadow_loss_db, 2)} |`,
    ...(excessDb !== null
      ? [`| Excess / Multipath Loss (dB) | ${excessDb >= 0 ? "+" : ""}${excessDb.toFixed(2)} |`]
      : []),
    `| Observed RX block | ${rfPowerText(radio.observed_block_power, radio.power_unit)} |`,
    `| Path power sum | ${rfPowerText(radio.path_power_sum, radio.power_unit)} |`,
    `| Expected clean signal | ${rfPowerText(radio.expected_clean_signal_power, radio.power_unit)} |`,
    `| Expected noise | ${rfPowerText(radio.expected_noise_power, radio.power_unit)} |`,
    `| Estimated SNR (dB) | ${rfReportFmt(health.snr_db, 2)} |`,
    `| Auto selection SNR | ${rfSelectionSNR(radio)} |`,
    `| Estimate window | ${rfEstimateWindow(radio)} |`,
    `| Link Margin (dB) | ${rfReportFmt(health.margin_db, 2)} |`,
    `| Shannon Capacity (Mbps) | ${rfReportFmt(health.capacity_mbps, 2)} |`,
    `| BER | ${ber !== null ? ber.toFixed(4) : "—"} |`,
    `| RMS Delay Spread (στ) | ${sigmaTauLabel} |`,
    `| Coherence Bandwidth (Bc) | ${bcLabel} |`,
    "",
    ...(() => {
      const base = window.__chronosBaselineCov;
      const cur = currentCoverage(frame);
      if (
        !base ||
        !cur ||
        !Number.isFinite(base.pct) ||
        !Number.isFinite(cur.pct) ||
        base.metric !== cur.metric ||
        base.tier !== cur.tier ||
        base.boundsKey !== cur.boundsKey ||
        cur.metric === "shadow"
      ) {
        return [];
      }
      const delta = cur.pct - base.pct;
      const deltaStr = delta > 0 ? `+${delta.toFixed(1)}%` : `${delta.toFixed(1)}%`;
      const thresholdLabel = cur.thresholdLabel || "";
      return [
        `- **Spatial Coverage vs Baseline (${thresholdLabel}):** ${cur.pct.toFixed(1)}% (${deltaStr} vs ${base.pct.toFixed(1)}%)`,
        ""
      ];
    })(),
    "## Multipath Propagation Rays",
    ""
  ];

  if (rays.length) {
    lines.push(
      "| # | Kind | Bounces | Delay (ns) | Power (dB) | Doppler (Hz) |",
      "| --- | --- | ---: | ---: | ---: | ---: |"
    );
    rays.forEach((ray) => {
      lines.push(
        `| ${ray.index} | ${rfReportCell(ray.kind)} | ${ray.bounces === null ? "—" : ray.bounces} | ${rfReportFmt(ray.delayNs, 1)} | ${rfReportFmt(ray.powerDb, 1)} | ${rfReportFmt(ray.dopplerHz, 1)} |`
      );
    });
  } else {
    lines.push("_No propagation paths in the current frame._");
  }

  if (walk) {
    lines.push(
      "",
      "## Walk-Test Summary",
      "",
      "| Metric | Value |",
      "| --- | --- |",
      `| Samples | ${walk.count} |`,
      `| Distance Walked (m) | ${rfReportFmt(walk.distance, 1)} |`,
      `| Min RSSI (${walkUnit}) | ${walkUnit === "lin" ? (walk.rssiMin === null ? "—" : String(parseFloat(Number(walk.rssiMin).toFixed(4)))) : rfReportFmt(walk.rssiMin, 1)} |`,
      `| Avg RSSI (${walkUnit}) | ${walkUnit === "lin" ? (walk.rssiAvg === null ? "—" : String(parseFloat(Number(walk.rssiAvg).toFixed(4)))) : rfReportFmt(walk.rssiAvg, 1)} |`,
      `| Max RSSI (${walkUnit}) | ${walkUnit === "lin" ? (walk.rssiMax === null ? "—" : String(parseFloat(Number(walk.rssiMax).toFixed(4)))) : rfReportFmt(walk.rssiMax, 1)} |`,
      `| Avg SNR (dB) | ${rfReportFmt(walk.snrAvg, 1)} |`,
      `| Outage (%) | ${rfReportFmt(walk.outagePct, 1)} |`
    );
  }

  return lines.join("\n") + "\n";
}

function exportRfReport() {
  const markdown = buildRfReportMarkdown();
  downloadBlob(
    new Blob([markdown], { type: "text/markdown;charset=utf-8" }),
    `chronos-rf-report-tick${frameTick()}.md`
  );
  toast("RF report saved");
}

window.snapshotStage = snapshotStage;
window.copySceneJson = copySceneJson;
window.exportRfReport = exportRfReport;

// --- Interactive multipath ray inspector -----------------------------------
// Renders the top paths (by power) into the Scene & Walls rail table and
// bridges row hover/focus to the 3D scene + PDP chart via the existing
// chronos:pdp-hover / chronos:path-hover events. Key format matches the
// three_scene.js path map ("${index}:${kind}").

let rayInspectorWired = false;
let rayInspectorSignature = null;
let lockedRayIdx = null;
let lockedRayKey = null;
let lastRayPaths = [];
let hoveredRayIdx = null;
let rayHighlightWired = false;

function emitRayHighlight() {
  const active = hoveredRayIdx !== null ? hoveredRayIdx : lockedRayIdx;
  document.documentElement.dataset.chronosHighlightedRay = active === null ? "" : String(active);
  const rowsEl = document.querySelector("[data-ray-rows]");
  rowsEl?.querySelectorAll("tr[data-ray-idx]").forEach((tr) => {
    const selected = Number(tr.dataset.rayIdx) === lockedRayIdx;
    tr.classList.toggle("is-selected", selected);
    tr.setAttribute("aria-selected", selected ? "true" : "false");
  });
  window.dispatchEvent(new CustomEvent("chronos:highlight-ray", { detail: { index: active } }));
}

function rayIdentityBase(path) {
  return `${(path && path.tx_id) || ""}|${(path && path.kind) || ""}|${path && path.bounces != null ? path.bounces : 0}`;
}

function rayIdentityKey(path, sameSigRank) {
  return `${rayIdentityBase(path)}|${sameSigRank}`;
}

function rayIdentityKeysFor(paths) {
  const counts = new Map();
  const ordered = (paths || []).map((path, idx) => ({ path, idx }));
  ordered.sort((a, b) => {
    const da = rayPathDelayNs(a.path);
    const db = rayPathDelayNs(b.path);
    const av = da === null ? Infinity : da;
    const bv = db === null ? Infinity : db;
    if (av !== bv) return av - bv;
    return a.idx - b.idx;
  });
  const keys = new Array((paths || []).length).fill(null);
  for (const { path, idx } of ordered) {
    const base = rayIdentityBase(path);
    const rank = counts.get(base) || 0;
    counts.set(base, rank + 1);
    keys[idx] = rayIdentityKey(path, rank);
  }
  return keys;
}

function initRayHighlight() {
  if (rayHighlightWired) return;
  const rowsEl = document.querySelector("[data-ray-rows]");
  if (!rowsEl) return;
  rayHighlightWired = true;
  const rowIdx = (event) => {
    const tr = closestFrom(event.target, "tr[data-ray-idx]");
    return tr ? Number(tr.dataset.rayIdx) : null;
  };
  rowsEl.addEventListener("pointerover", (event) => {
    const idx = rowIdx(event);
    if (idx === null || !Number.isFinite(idx)) return;
    hoveredRayIdx = idx;
    emitRayHighlight();
  });
  rowsEl.addEventListener("pointerleave", () => {
    hoveredRayIdx = null;
    emitRayHighlight();
  });
  rowsEl.addEventListener("focusin", (event) => {
    const idx = rowIdx(event);
    if (idx === null || !Number.isFinite(idx)) return;
    hoveredRayIdx = idx;
    emitRayHighlight();
  });
  rowsEl.addEventListener("focusout", (event) => {
    if (event.relatedTarget && rowsEl.contains(event.relatedTarget)) return;
    hoveredRayIdx = null;
    emitRayHighlight();
  });
  const toggleLocked = (event) => {
    const idx = rowIdx(event);
    if (idx === null || !Number.isFinite(idx)) return;
    if (lockedRayIdx === idx) {
      lockedRayIdx = null;
      lockedRayKey = null;
      hoveredRayIdx = null;
    } else {
      lockedRayIdx = idx;
      const keys = rayIdentityKeysFor(lastRayPaths);
      lockedRayKey = idx >= 0 && idx < keys.length ? keys[idx] : null;
    }
    emitRayHighlight();
  };
  rowsEl.addEventListener("click", toggleLocked);
  rowsEl.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" && event.key !== " " && event.key !== "Spacebar") return;
    event.preventDefault();
    event.stopPropagation();
    toggleLocked(event);
  });
  window.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || lockedRayIdx === null) return;
    lockedRayIdx = null;
    lockedRayKey = null;
    hoveredRayIdx = null;
    emitRayHighlight();
  });
}

function rayFinite(value) {
  const n = Number(value);
  return Number.isFinite(n) ? n : null;
}

function rayPathPowerDb(path) {
  if (!path) return null;
  const direct = ["power_db", "powerDb", "gain_db", "gainDb", "gain_dB", "path_gain_db", "gain_dbm"]
    .map((key) => rayFinite(path[key]))
    .find((v) => v !== null);
  if (direct !== undefined && direct !== null) return direct;
  const gain = rayFinite(path.gain);
  if (gain !== null && gain !== 0) return 20 * Math.log10(Math.max(Math.abs(gain), 1e-12));
  return null;
}

function rayPathDelayNs(path) {
  if (!path) return null;
  const delayS = rayFinite(path.delay_s);
  if (delayS !== null) return delayS * 1e9;
  const keys = ["excess_delay_ns", "excessDelayNs", "delay_ns", "delayNs", "tau_ns", "excess_delay", "delay"];
  for (const key of keys) {
    const v = rayFinite(path[key]);
    if (v !== null) {
      if (key.includes("ns") || key.includes("Ns")) return v;
      return Math.abs(v) < 0.01 && v !== 0 ? v * 1e9 : v;
    }
  }
  return null;
}

function rayPathDopplerHz(path) {
  if (!path) return null;
  const keys = ["doppler_hz", "dopplerHz", "doppler_shift_hz", "doppler", "fd_hz", "frequency_shift_hz"];
  for (const key of keys) {
    const v = rayFinite(path[key]);
    if (v !== null) return v;
  }
  return null;
}

function rayFmt(value, decimals) {
  if (value === null || value === undefined || !Number.isFinite(Number(value))) return "—";
  return Number(value).toFixed(decimals);
}

function initRayInspector() {
  if (rayInspectorWired) return;
  rayInspectorWired = true;
  initRayHighlight();

  // Multi-AP serving summary (Wave 17): one chip per transmitter showing its
  // path count, with the strongest AP starred. `frame.paths` carries tx_id
  // (see `Chronos.SimFrame.encode_path/1`), which is preferred when it names
  // an active TX; only otherwise is a path attributed to the transmitter
  // nearest its first polyline point — i.e. the TX it originates from. Only
  // shown with >1 transmitters.
  let apSummarySignature = null;

  const syncApServingSummary = (frame) => {
    const summaryEl = document.querySelector("[data-ap-summary]");
    if (!summaryEl) return;
    const txNodes = ((frame && frame.nodes) || []).filter((n) => n && n.type === "tx");
    if (txNodes.length <= 1) {
      summaryEl.hidden = true;
      summaryEl.innerHTML = "";
      apSummarySignature = null;
      return;
    }

    const paths = (frame && frame.paths) || [];
    const stats = new Map();
    txNodes.forEach((tx) => {
      stats.set(String(tx.id), { id: String(tx.id), tx, pathCount: 0, power: -Infinity });
    });

    const txIdOf = (path) => {
      if (!path) return null;
      const direct = path.tx_id ?? path.txId ?? path.source ?? path.source_id ?? path.src ?? null;
      if (direct !== null && direct !== undefined && direct !== "" && stats.has(String(direct))) {
        return String(direct);
      }
      const first = Array.isArray(path.points) ? path.points[0] : null;
      if (!Array.isArray(first)) return null;
      let bestId = null;
      let bestD2 = Infinity;
      txNodes.forEach((tx) => {
        if (!Array.isArray(tx.pos)) return;
        const dx = (Number(first[0]) || 0) - (Number(tx.pos[0]) || 0);
        const dy = (Number(first[1]) || 0) - (Number(tx.pos[1]) || 0);
        const dz = (Number(first[2]) || 0) - (Number(tx.pos[2]) || 0);
        const d2 = dx * dx + dy * dy + dz * dz;
        if (d2 < bestD2) {
          bestD2 = d2;
          bestId = String(tx.id);
        }
      });
      return bestId;
    };

    paths.forEach((path) => {
      const txId = txIdOf(path);
      if (!txId || !stats.has(txId)) return;
      const entry = stats.get(txId);
      entry.pathCount += 1;
      const powerDb = rayPathPowerDb(path);
      if (powerDb !== null) entry.power = Math.max(entry.power, powerDb);
    });

    let servingTxId = null;
    let servingPower = -Infinity;
    stats.forEach((entry, id) => {
      if (entry.power > servingPower) {
        servingPower = entry.power;
        servingTxId = id;
      }
    });

    const rows = Array.from(stats.values()).map((entry) => ({ id: entry.id, count: entry.pathCount }));
    const signature = `${servingTxId ?? ""}|${rows.map((r) => `${r.id}:${r.count}`).join(",")}`;
    if (signature === apSummarySignature) return;
    apSummarySignature = signature;

    summaryEl.innerHTML = "";
    stats.forEach((entry, id) => {
      const chip = document.createElement("span");
      const isServing = servingTxId !== null && id === servingTxId;
      chip.className = isServing ? "ap-chip is-serving" : "ap-chip";
      chip.textContent = `${isServing ? "★ " : ""}${id} · ${entry.pathCount}p`;
      summaryEl.appendChild(chip);
    });
    summaryEl.hidden = false;
  };

  const syncFromFrame = (frame) => {
    const paths = (frame && frame.paths) || [];
    lastRayPaths = paths;
    if (lockedRayKey !== null) {
      const keys = rayIdentityKeysFor(paths);
      const matchIdx = keys.indexOf(lockedRayKey);
      if (matchIdx === -1) {
        lockedRayIdx = null;
        lockedRayKey = null;
        // hovered index is positional too; drop it if it is now out of range
        if (hoveredRayIdx !== null && hoveredRayIdx >= paths.length) hoveredRayIdx = null;
        emitRayHighlight();
      } else if (lockedRayIdx !== matchIdx) {
        lockedRayIdx = matchIdx;
        emitRayHighlight();
      }
    } else if (lockedRayIdx !== null && lockedRayIdx >= paths.length) {
      lockedRayIdx = null;
      emitRayHighlight();
    }
    const rowsEl = document.querySelector("[data-ray-rows]");
    const countEl = document.querySelector("[data-ray-count]");
    if (!countEl) return;

    // Always keep the count accurate: LiveView morphs must never reset it,
    // and a full tick behind the current one must still update the count
    // even when the top-24 signature below is unchanged.
    const countText = `${paths.length} paths`;
    if (countEl.textContent !== countText) countEl.textContent = countText;
    syncApServingSummary(frame);
    if (!rowsEl) return;

    const decorated = paths.map((path, index) => ({
      path,
      index,
      kind: (path && path.kind) || "los",
      powerDb: rayPathPowerDb(path),
      delayNs: rayPathDelayNs(path),
      dopplerHz: rayPathDopplerHz(path)
    }));

    const sorted = decorated.slice().sort((a, b) => {
      const pa = a.powerDb === null ? -Infinity : a.powerDb;
      const pb = b.powerDb === null ? -Infinity : b.powerDb;
      return pb - pa;
    });
    const top = sorted.slice(0, 24);

    const fmtSig = (v) => (v === null || v === undefined || !Number.isFinite(v) ? "—" : v.toFixed(2));
    const signature = top
      .map((r) => `${r.index}:${r.kind}:${fmtSig(r.powerDb)}:${fmtSig(r.delayNs)}:${fmtSig(r.dopplerHz)}`)
      .join("|");
    if (signature === rayInspectorSignature) return;
    rayInspectorSignature = signature;

    // Reuse existing <tr> elements in place so keyboard focus is never
    // destroyed by a live 100ms tick: rebuild rows via key match, move
    // (never recreate) surviving rows, remove only stale rows and create
    // only genuinely new ones. Cell textContent is updated only when it
    // actually changes, so an unchanged focused row is a DOM no-op.
    const rowKey = (row) => `${row.index}:${row.kind}`;
    const cellsFor = (row) => [
      String(row.index),
      row.kind,
      row.delayNs === null ? "—" : `${rayFmt(row.delayNs, 1)} ns`,
      row.powerDb === null ? "—" : `${rayFmt(row.powerDb, 1)} dB`,
      row.dopplerHz === null ? "—" : `${rayFmt(row.dopplerHz, 1)} Hz`
    ];

    const existingByKey = new Map();
    for (const tr of rowsEl.querySelectorAll("tr[data-ray-index]")) {
      const key = `${tr.getAttribute("data-ray-index")}:${tr.getAttribute("data-ray-kind") || "los"}`;
      if (!existingByKey.has(key)) existingByKey.set(key, tr);
    }

    const nextByKey = new Map();
    top.forEach((row) => {
      const key = rowKey(row);
      let tr = existingByKey.get(key);
      if (!tr) {
        tr = document.createElement("tr");
        tr.tabIndex = 0;
        tr.dataset.rayIdx = String(row.index);
        tr.classList.add("ray-row");
        tr.setAttribute("data-ray-index", String(row.index));
        tr.setAttribute("data-ray-kind", row.kind);
        tr.setAttribute("data-ray-key", key);
        cellsFor(row).forEach((text) => {
          const td = document.createElement("td");
          td.textContent = text;
          tr.appendChild(td);
        });
      } else {
        tr.dataset.rayIdx = String(row.index);
        tr.classList.add("ray-row");
        tr.tabIndex = 0;
        tr.setAttribute("data-ray-index", String(row.index));
        tr.setAttribute("data-ray-kind", row.kind);
        if (!tr.getAttribute("data-ray-key")) tr.setAttribute("data-ray-key", key);
        const cells = cellsFor(row);
        const tds = tr.querySelectorAll("td");
        cells.forEach((text, i) => {
          if (tds[i]) {
            if (tds[i].textContent !== text) tds[i].textContent = text;
          } else {
            const td = document.createElement("td");
            td.textContent = text;
            tr.appendChild(td);
          }
        });
        // Drop any surplus cells beyond the five columns.
        for (let i = cells.length; i < tds.length; i++) tds[i].remove();
      }
      if (!nextByKey.has(key)) nextByKey.set(key, tr);
    });

    // Remove stale rows (keys no longer in the top-24) without touching
    // surviving rows; if the removed row held focus, hand focus to the
    // closest surviving row so the keyboard user is not dropped to body.
    const hasFocus = rowsEl.contains(document.activeElement);
    const focusedKey = hasFocus && document.activeElement
      ? `${document.activeElement.getAttribute("data-ray-index") || document.activeElement.getAttribute("data-ray-key") || ""}`
      : null;
    let focusedRemoved = false;
    for (const tr of Array.from(rowsEl.querySelectorAll("tr[data-ray-index]"))) {
      const key = `${tr.getAttribute("data-ray-index")}:${tr.getAttribute("data-ray-kind") || "los"}`;
      const finalKey = tr.getAttribute("data-ray-key") || key;
      if (!nextByKey.has(finalKey) && !nextByKey.has(key)) {
        if (document.activeElement === tr) focusedRemoved = true;
        tr.remove();
      }
    }

    // Order rows by insertBefore moves only — a focused <tr> that stays in
    // place (same relative order) is never detached; a moved row keeps
    // focus because insertBefore re-inserts the same DOM node.
    top.forEach((row, i) => {
      const tr = nextByKey.get(rowKey(row));
      if (!tr) return;
      const current = rowsEl.children[i] || null;
      if (current !== tr) rowsEl.insertBefore(tr, current);
    });

    // Remove any trailing overflow (defensive; rows are matched 1:1 above).
    while (rowsEl.children.length > top.length) {
      rowsEl.lastElementChild.remove();
    }

    if (focusedRemoved && nextByKey.size > 0) {
      const first = rowsEl.querySelector("tr[data-ray-index]");
      if (first) first.focus();
    }
    rowsEl.querySelectorAll("tr[data-ray-idx]").forEach((tr) => {
      const selected = Number(tr.dataset.rayIdx) === lockedRayIdx;
      tr.classList.toggle("is-selected", selected);
      tr.setAttribute("aria-selected", selected ? "true" : "false");
    });
    void focusedKey;
  };

  window.addEventListener("chronos:frame", (event) => {
    updateLinkBudgetBreakdown(event.detail);
    syncFromFrame(event.detail);
  });

  const dispatchHover = (tr) => {
    if (!tr) return;
    const indexAttr = tr.getAttribute("data-ray-index");
    const index = indexAttr !== null ? Number(indexAttr) : null;
    const kind = tr.getAttribute("data-ray-kind") || "los";
    if (index === null || !Number.isFinite(index)) return;
    const frame = window.lastFrame || lastFrame;
    const paths = (frame && frame.paths) || [];
    const path = paths[index] || null;
    const key = `${index}:${kind}`;
    window.dispatchEvent(
      new CustomEvent("chronos:pdp-hover", {
        detail: { origin: "ray-inspector", key, index, kind, path }
      })
    );
    window.dispatchEvent(
      new CustomEvent("chronos:path-hover", { detail: { index, key } })
    );
  };

  const clearHover = () => {
    window.dispatchEvent(
      new CustomEvent("chronos:pdp-hover", { detail: { origin: "ray-inspector", key: null } })
    );
    window.dispatchEvent(
      new CustomEvent("chronos:path-hover", { detail: { index: null, key: null } })
    );
  };

  const inspectorEl = document.getElementById("ray-inspector");
  if (inspectorEl) {
    inspectorEl.addEventListener("mouseover", (event) => {
      const tr = closestFrom(event.target, "tr[data-ray-index]");
      if (tr) dispatchHover(tr);
    });
    inspectorEl.addEventListener("mouseout", (event) => {
      const tr = closestFrom(event.target, "tr[data-ray-index]");
      if (tr && !tr.contains(event.relatedTarget)) clearHover();
    });
    inspectorEl.addEventListener("focusin", (event) => {
      const tr = closestFrom(event.target, "tr[data-ray-index]");
      if (tr) dispatchHover(tr);
    });
    inspectorEl.addEventListener("focusout", (event) => {
      const tr = closestFrom(event.target, "tr[data-ray-index]");
      if (tr && !tr.contains(event.relatedTarget)) clearHover();
    });
    // Direct per-row handlers (mouseenter/focus do not bubble); rows are
    // re-created per frame, so attach via delegation to the stable root.
    inspectorEl.addEventListener("mouseenter", (event) => {
      const tr = closestFrom(event.target, "tr[data-ray-index]");
      if (tr) dispatchHover(tr);
    }, true);
    inspectorEl.addEventListener("mouseleave", clearHover, true);
  }

  // Also bind row-level mouse handlers on the live rows so hover works
  // even if delegation timing differs; rows are rebuilt, so re-bind is
  // unnecessary when delegation above covers it.
}
window.initRayInspector = initRayInspector;

function benchInspectorOpen() {
  const setting = document.documentElement.dataset.benchInspector;
  if (setting) return setting === "open";
  return matchMedia("(min-width: 1391px)").matches;
}

function syncBenchInspector() {
  const button = document.getElementById("bench-inspector-toggle");
  button?.setAttribute("aria-expanded", String(benchInspectorOpen()));
}

function setBenchInspector(open) {
  if (!document.querySelector(".measurement-shell")) return;
  document.documentElement.dataset.benchInspector = open ? "open" : "closed";
  syncBenchInspector();
  window.dispatchEvent(new Event("resize"));
}

function initBenchInspector() {
  if (!document.querySelector(".measurement-shell")) return;
  syncBenchInspector();
  window.addEventListener("resize", syncBenchInspector);
  document.addEventListener("click", (event) => {
    const toggle = closestFrom(event.target, "#bench-inspector-toggle");
    const close = closestFrom(event.target, "#bench-inspector-close");
    const exportAction = closestFrom(event.target, ".bench-exports [data-action]");
    if (exportAction) exportAction.closest("details").open = false;
    if (!toggle && !close) return;
    const open = Boolean(toggle && !benchInspectorOpen());
    setBenchInspector(open);
    focusBench(open ? "bench-inspector-close" : "bench-inspector-toggle");
  });
  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || !benchInspectorOpen() || !closestFrom(event.target, "#inspector-rail")) return;
    event.preventDefault();
    setBenchInspector(false);
    focusBench("bench-inspector-toggle");
  });
}

function initStudioChrome() {
  initBenchInspector();
  initRailTabs();
  initLayoutSplitters();
  initWalkTest();
  initWallSelectionSync();
  initRayHighlight();
  initRayInspector();
  initRfLabs();
  buildCommandPalette();
  buildShortcutsDialog();
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", initStudioChrome, { once: true });
} else {
  initStudioChrome();
}

const Hooks = { SimCanvas, ThreeScene, DspCharts, UndoKeys };
window.liveHooks = Hooks;

window.addEventListener("phx:copy_share_url", (e) => {
  const abs = new URL(e.detail?.url || window.location.href, window.location.origin).href;
  const fallback = () => {
    const el = document.getElementById("share-url");
    if (!el) return false;
    el.value = abs;
    el.focus();
    el.select();
    try {
      document.execCommand("copy");
      return true;
    } catch (_error) {
      return false;
    }
  };
  if (navigator.clipboard?.writeText) {
    navigator.clipboard
      .writeText(abs)
      .then(() => {
        toast("Share URL copied");
      })
      .catch(() => {
        if (fallback()) {
          toast("Share URL copied");
        } else {
          toast("Copy failed — URL selected");
        }
      });
  } else if (fallback()) {
    toast("Share URL copied");
  } else {
    toast("Copy failed — URL selected");
  }
});

window.addEventListener("chronos:toast", (e) => {
  const msg = e && e.detail && e.detail.message;
  if (msg) toast(msg);
});

window.addEventListener("phx:chronos_toast", (e) => { const msg = e && e.detail && e.detail.message; if (msg) toast(msg); });

const csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");

if (window.LiveView && window.Phoenix) {
  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    params: { _csrf_token: csrfToken },
    hooks: Hooks,
    dom: {
      onBeforeElUpdated(from, to) {
        if (to.id === "bench-inspector-toggle") to.setAttribute("aria-expanded", String(benchInspectorOpen()));
        if (to.id === "bench-dock-splitter" || to.id === "evidence-dock") {
          for (const name of ["aria-valuemin", "aria-valuemax", "aria-valuenow", "aria-valuetext", "aria-hidden", "inert"]) {
            if (from.hasAttribute(name)) to.setAttribute(name, from.getAttribute(name));
          }
        }
        if (to.matches("[data-rail-tab]")) {
          const active = to.dataset.railTab === document.documentElement.dataset.railTab;
          to.classList.toggle("is-active", active);
          to.setAttribute("aria-selected", String(active));
          to.tabIndex = active ? 0 : -1;
        }
        if (to.matches("[data-rail-page]")) {
          to.hidden = to.dataset.railPage !== document.documentElement.dataset.railTab;
        }
        if (from.tagName === "DETAILS" && from.hasAttribute("data-link-budget-panel")) {
          if (from.open) to.setAttribute("open", "");
          else to.removeAttribute("open");
        } else if (from.tagName === "DETAILS" && from.open) {
          to.setAttribute("open", "");
        }
        if (selectedWallId !== null && to.id === "wall-card-" + selectedWallId) {
          to.classList.add("is-selected");
        }
        if (to.matches && to.matches("[data-select-wall]")) {
          to.setAttribute(
            "aria-pressed",
            selectedWallId !== null && to.getAttribute("data-select-wall") === selectedWallId
              ? "true"
              : "false"
          );
        }
      }
    }
  });

  liveSocket.connect();
  window.liveSocket = liveSocket;
} else {
  console.error("Phoenix LiveView assets failed to load.");
}
