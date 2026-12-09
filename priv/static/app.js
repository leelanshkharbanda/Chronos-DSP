"use strict";

import { SimCanvas } from "./js/sim_canvas.js";
import { ThreeScene } from "./js/three_scene.js";
import { DspCharts } from "./js/dsp_charts.js";

// Undo shortcut (#37): Ctrl/Cmd+Z pushes the same "undo" event as the Undo
// button. Text inputs keep their native undo.
const UndoKeys = {
  mounted() {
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

// --- Inspector rail tabs ---------------------------------------------------

const RAIL_TABS = ["controls", "scene", "share"];
const RAIL_STORAGE_KEY = "chronos.railTab";
let railTabsWired = false;

// selectRailTab is exported on window so the Command Palette can jump
// straight to a rail page.
function selectRailTab(name) {
  const tab = RAIL_TABS.includes(name) ? name : "controls";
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
  }
}
window.initRailTabs = initRailTabs;

// --- 3D wall selection -> inspector sync -------------------------------------

let wallSelectTimer = null;

window.addEventListener("chronos:wall-select", (e) => {
  const id = e.detail && e.detail.id;
  if (id === undefined || id === null || id === "") return;
  selectRailTab("scene");
  document.querySelectorAll(".wall-card.is-selected").forEach((card) => {
    card.classList.remove("is-selected");
  });
  if (wallSelectTimer) {
    clearTimeout(wallSelectTimer);
    wallSelectTimer = null;
  }
  const card = document.getElementById("wall-card-" + id);
  if (!card) return;
  card.classList.add("is-selected");
  card.scrollIntoView({ behavior: "smooth", block: "nearest" });
  toast("Selected " + id);
  wallSelectTimer = setTimeout(() => {
    card.classList.remove("is-selected");
    wallSelectTimer = null;
  }, 3500);
});

// --- Command palette -------------------------------------------------------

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
  // Scenarios
  { id: "scenario-orbit", title: "Orbit + corner walls", keywords: "scenario orbit corner walls", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "orbit", ["set_scenario", "scenario"], ["orbit + corner walls", "orbit"]) },
  { id: "scenario-open-field", title: "Open field", keywords: "scenario open field empty", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "open_field", ["set_scenario", "scenario"], ["open field"]) },
  { id: "scenario-statistical-tdl", title: "Statistical TDL", keywords: "scenario statistical tdl fading", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "statistical_tdl", ["set_scenario", "scenario"], ["statistical tdl", "statistical"]) },
  { id: "scenario-corridor", title: "L-corridor", keywords: "scenario corridor l corridor", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "corridor", ["set_scenario", "scenario"], ["l-corridor", "l corridor", "corridor"]) },
  { id: "scenario-office-glass", title: "Glass partition", keywords: "scenario glass partition office glass", run: () => activate(["phx-value-scenario", "phx-value-id", "data-scenario"], "office_glass", ["set_scenario", "scenario"], ["glass partition", "office glass", "glass"]) },
  // View and camera
  { id: "view-3d", title: "3D View", keywords: "view camera 3d three_d scene", run: () => ensureThreeDView() },
  { id: "view-2d", title: "Top-down 2D View", keywords: "view camera 2d top down two_d plan", run: () => activate(["phx-value-view", "data-view", "phx-value-mode"], ["top_down", "two_d", "2d"], ["set_view", "view", "view_mode"], ["top-down 2d view", "top-down", "2d view"]) },
  { id: "camera-perspective", title: "Perspective", hint: "1", keywords: "camera perspective preset view", run: () => dispatchCamera("perspective") },
  { id: "camera-top", title: "Top", hint: "2", keywords: "camera top preset view overhead", run: () => dispatchCamera("top") },
  { id: "camera-isometric", title: "Isometric", hint: "3", keywords: "camera isometric preset view", run: () => dispatchCamera("isometric") },
  { id: "camera-fit", title: "Fit", hint: "F", keywords: "camera fit preset frame view", run: () => dispatchCamera("fit") },
  // 3D layers
  { id: "layer-heatmap", title: "Toggle RF Heatmap", hint: "H", keywords: "layer rf heatmap toggle overlay", run: () => dispatchLayerToggle("heatmap", "RF Heatmap toggled") },
  { id: "layer-wavefront", title: "Toggle Wavefront Pulses", hint: "W", keywords: "layer wavefront pulses toggle overlay", run: () => dispatchLayerToggle("wavefront", "Wavefront Pulses toggled") },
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
  { id: "add-wall", title: "Add Wall", keywords: "wall add create scene", run: () => clickPhx("add_wall") || clickByText(["add wall"]) }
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
  ["W", "Toggle Wavefront Pulses"],
  ["1", "Perspective camera"],
  ["2", "Top camera"],
  ["3", "Isometric camera"],
  ["F", "Fit camera"],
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

document.addEventListener("click", (event) => {
  const actionButton = closestFrom(
    event.target,
    '[data-action="command-palette"], [data-action="shortcuts"]'
  );
  if (actionButton) {
    if (actionButton.getAttribute("data-action") === "shortcuts") {
      openShortcuts();
    } else {
      toggleCommandPalette();
    }
  }
  const phxEl = closestFrom(event.target, "[phx-click]");
  if (phxEl && !isDisabledEl(phxEl)) {
    const value = phxEl.getAttribute("phx-click");
    if (value === "pin_baseline") toast("Baseline pinned");
    else if (value === "clear_baseline") toast("Baseline cleared");
    else if (value === "add_wall") toast("Wall added");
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
    event.preventDefault();
    dispatchLayerToggle("wavefront", "Wavefront Pulses toggled");
  } else if (lower === "t") {
    event.preventDefault();
    toggleTelemetryFreeze();
  } else if (key === "1" || key === "2" || key === "3" || lower === "f") {
    const stage = document.getElementById("sim-3d");
    if (stage && (target === stage || (typeof stage.contains === "function" && stage.contains(target)))) {
      return;
    }
    event.preventDefault();
    dispatchCamera(key === "1" ? "perspective" : key === "2" ? "top" : key === "3" ? "isometric" : "fit");
  }
});

function initStudioChrome() {
  initRailTabs();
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

const csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");

if (window.LiveView && window.Phoenix) {
  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    params: { _csrf_token: csrfToken },
    hooks: Hooks
  });

  liveSocket.connect();
  window.liveSocket = liveSocket;
} else {
  console.error("Phoenix LiveView assets failed to load.");
}
