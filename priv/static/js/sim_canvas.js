"use strict";

import { measurementVolume, stageOptions } from "./bench_stage.js";
import { lightBenchPalette } from "./bench_theme.js";
import {
  COLORS,
  clamp,
  covThresholds,
  formatNumber,
  heatMetricValue,
  niceStep,
  normalizeCovTier,
  normalizeHeatMetric,
  pathHexColor,
  readChronosUiState,
  writeChronosUiState
} from "./shared.js";

// Drag editing constants matching Chronos.SceneEdit server-side.
const HIT_RADIUS_PX = 12;
const DRAG_BOUNDS_MARGIN = 0.25;
const MIN_WALL_EDGE = 0.1;
const Z_VISUAL_RANGE = 5;

// Live walk-test breadcrumb trail tiers on the 2D floorplan. Colors reuse the
// shared canvas palette (cyan good / amber warn / rose bad) so no raw color
// literals appear outside the generated tokens block.
const WALK_TRAIL_COLORS = {
  good: COLORS.statistical,
  warn: COLORS.rx,
  bad: COLORS.transmission,
  neutral: COLORS.muted
};

const WALK_TRAIL_MAX_POINTS = 300;

export const DRAW_WALL_MATERIALS = [["concrete", "Concrete"], ["brick", "Brick"], ["drywall", "Drywall"], ["glass", "Glass"], ["metal", "Metal"], ["plaster", "Plaster"], ["plywood", "Plywood"], ["reinforced_concrete", "Reinforced Concrete"], ["soil", "Soil"], ["water", "Water"], ["wood", "Wood"]];

const finiteOr = (v, fallback) => {
  const n = Number(v);
  return v != null && Number.isFinite(n) ? n : fallback;
};

function fmtDb(v) {
  return Number(Number(v).toFixed(1));
}

export function dist2(ax, ay, bx, by) {
  const dx = ax - bx;
  const dy = ay - by;
  return dx * dx + dy * dy;
}

export function pointSegmentDistance(px, py, ax, ay, bx, by) {
  const abx = bx - ax;
  const aby = by - ay;
  const len2 = abx * abx + aby * aby;
  const t = len2 > 0 ? clamp(((px - ax) * abx + (py - ay) * aby) / len2, 0, 1) : 0;
  return Math.sqrt(dist2(px, py, ax + abx * t, ay + aby * t));
}

export function snapValue(value, step) {
  return Math.round(value / step) * step;
}

// --- Path hover inspection (v05/B7) -----------------------------------
// Path hover is inspection-only: it never becomes a drag target. Node and
// wall hits are tested first (see hitTest), so dragging keeps priority.

export function finiteField(path, key) {
  const value = path ? Number(path[key]) : NaN;
  return Number.isFinite(value) ? value : null;
}

export function formatDopplerHz(path) {
  const value = finiteField(path, "doppler_hz");
  if (value === null) return "Doppler —";
  const sign = value > 0 ? "+" : "";
  return `Doppler ${sign}${formatNumber(value)} Hz`;
}

export function formatGainDb(path) {
  const gain = finiteField(path, "gain");
  if (gain === null || gain === 0) return "Gain —";
  const db = 20 * Math.log10(Math.abs(gain));
  if (!Number.isFinite(db)) return "Gain —";
  return `Gain ${formatNumber(db)} dB`;
}

export function formatDelayNs(path) {
  const delayS = finiteField(path, "delay_s");
  if (delayS === null) return "Delay —";
  return `Delay ${formatNumber(delayS * 1e9)} ns`;
}

export function formatBounceCount(path) {
  const bounces = finiteField(path, "bounces");
  if (bounces === null) return "Bounces —";
  return `Bounces ${Math.round(bounces)}`;
}

export function pathHoverLines(path) {
  const kind = path && path.kind ? String(path.kind) : "—";
  return [
    `Path · ${kind}`,
    formatBounceCount(path),
    formatDelayNs(path),
    formatGainDb(path),
    formatDopplerHz(path)
  ];
}

// Closest point (in screen px) on a path's polyline to (px, py). Statistical
// TDL paths are drawn fanned as a quadratic curve, so they are hit-tested
// against that same curve rather than the straight TX->RX chord.
export function closestPointOnPath(px, py, screenPoints, path, statIndex = -1, statTotal = 0) {
  if (!screenPoints || screenPoints.length < 2) return null;

  if (path && path.kind === "statistical" && statTotal > 1 && screenPoints.length >= 2) {
    const [ax, ay] = screenPoints[0];
    const [bx, by] = screenPoints[screenPoints.length - 1];
    const dx = bx - ax;
    const dy = by - ay;
    const len = Math.max(Math.hypot(dx, dy), 1);
    const nx = -dy / len;
    const ny = dx / len;
    const spread = (statIndex - (statTotal - 1) / 2) * Math.min(24, Math.max(10, len * 0.08));
    const cx = (ax + bx) / 2 + nx * spread;
    const cy = (ay + by) / 2 + ny * spread;
    let best = null;
    let bestD2 = Infinity;
    for (let step = 0; step <= 24; step += 1) {
      const t = step / 24;
      const mt = 1 - t;
      const x = mt * mt * ax + 2 * mt * t * cx + t * t * bx;
      const y = mt * mt * ay + 2 * mt * t * cy + t * t * by;
      const d2 = dist2(px, py, x, y);
      if (d2 < bestD2) {
        bestD2 = d2;
        best = [x, y];
      }
    }
    return best ? { point: best, distance: Math.sqrt(bestD2) } : null;
  }

  let best = null;
  let bestDistance = Infinity;
  for (let i = 0; i + 1 < screenPoints.length; i += 1) {
    const a = screenPoints[i];
    const b = screenPoints[i + 1];
    const distance = pointSegmentDistance(px, py, a[0], a[1], b[0], b[1]);
    if (distance < bestDistance) {
      bestDistance = distance;
      const abx = b[0] - a[0];
      const aby = b[1] - a[1];
      const len2 = abx * abx + aby * aby;
      const t = len2 > 0 ? clamp(((px - a[0]) * abx + (py - a[1]) * aby) / len2, 0, 1) : 0;
      best = [a[0] + abx * t, a[1] + aby * t];
    }
  }
  return best ? { point: best, distance: bestDistance } : null;
}

function mixHex(hexA, hexB, t) {
  const a = parseInt(hexA.slice(1), 16);
  const b = parseInt(hexB.slice(1), 16);
  const channel = (shift) => {
    const from = (a >> shift) & 0xff;
    const to = (b >> shift) & 0xff;
    return Math.round(from + (to - from) * t);
  };
  const byte = (shift) => channel(shift).toString(16).padStart(2, "0");
  return `#${byte(16)}${byte(8)}${byte(0)}`;
}

export function heightColor(base, z) {
  const t = clamp(z / Z_VISUAL_RANGE, -1, 1);
  return t >= 0 ? mixHex(base, COLORS.white, t * 0.55) : mixHex(base, COLORS.background, -t * 0.55);
}

export function nodeRadius(z) {
  return clamp(6 + z * 0.8, 3, 10);
}

export function meanZ(vertices) {
  const list = vertices || [];
  if (!list.length) return 0;
  return list.reduce((sum, v) => sum + (Number(v[2]) || 0), 0) / list.length;
}

export function zRange(frame) {
  let minZ = 0;
  let maxZ = 0;
  if (!frame) return { minZ, maxZ };
  (frame.nodes || []).forEach((node) => {
    if (!node.pos) return;
    const z = Number(node.pos[2]) || 0;
    if (z < minZ) minZ = z;
    if (z > maxZ) maxZ = z;
  });
  (frame.walls || []).forEach((wall) => {
    (wall.vertices || []).forEach((v) => {
      const z = Number(v[2]) || 0;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
    });
  });
  return { minZ, maxZ };
}

// Isometric view (#71): a standard 2:1 isometric projection of the floor
// plane with the z axis as a vertical screen offset. Exact algebraic inverse
// on the z = 0 floor plane:
//   u = x - y, v = x + y, x = (u + v) / 2, y = (v - u) / 2
export function isoProject(x, y, z, cx, cy, scale) {
  return [cx + (x - y) * scale, cy + ((x + y) * scale) / 2 - z * scale];
}

export function isoUnproject(px, py, cx, cy, scale) {
  const u = (px - cx) / scale;
  const v = (2 * (py - cy)) / scale;
  return [(u + v) / 2, (v - u) / 2];
}

export function centroidDepth(points) {
  const list = points || [];
  if (!list.length) return 0;
  const sum = list.reduce(
    (total, point) =>
      total + (Number(point[0]) || 0) + (Number(point[1]) || 0) + (Number(point[2]) || 0),
    0
  );
  return sum / list.length;
}

const ISO_KIND_ORDER = { wall: 0, path: 1, node: 2 };

export function compareIsoItems(a, b) {
  if (a.depth !== b.depth) return a.depth - b.depth;
  if (a.kind !== b.kind) return ISO_KIND_ORDER[a.kind] - ISO_KIND_ORDER[b.kind];
  if (a.id !== b.id) return a.id < b.id ? -1 : 1;
  return a.index - b.index;
}

function clampAxis(value, lo, hi) {
  return lo > hi ? 0 : clamp(value, lo, hi);
}

function guardWallVertex(x, y, vertices, index) {
  const count = vertices.length;
  if (count < 2) return [x, y];
  const neighbours = [(index - 1 + count) % count, (index + 1) % count];
  neighbours.forEach((neighbour) => {
    const ax = vertices[neighbour][0];
    const ay = vertices[neighbour][1];
    let dx = x - ax;
    let dy = y - ay;
    let distance = Math.hypot(dx, dy);
    if (distance < MIN_WALL_EDGE) {
      if (distance < 1e-9) {
        dx = 1;
        dy = 0;
        distance = 1;
      }
      x = ax + (dx / distance) * MIN_WALL_EDGE;
      y = ay + (dy / distance) * MIN_WALL_EDGE;
    }
  });
  return [x, y];
}

// Nudges stacked wall labels vertically so touching corners stay readable.
function placeLabelCoords(placed, x, y, width, height) {
  let candidateY = y;
  for (let step = 0; step < 6; step += 1) {
    const box = { left: x - 2, right: x + width + 2, top: candidateY - height, bottom: candidateY + 2 };
    const overlaps = placed.some(
      (other) =>
        !(box.right < other.left || box.left > other.right || box.bottom < other.top || box.top > other.bottom)
    );
    if (!overlaps) {
      placed.push(box);
      return [x, candidateY];
    }
    candidateY -= height + 2;
  }
  const fallback = { left: x - 2, right: x + width + 2, top: candidateY - height, bottom: candidateY + 2 };
  placed.push(fallback);
  return [x, candidateY];
}

// RF coverage tint for the top-down floor. The grid is cached and only
// rebuilt when the transmitter, walls, bounds, or radio metrics change.
const HEATMAP_GRID = 64;
const HEATMAP_MAX_ALPHA = 95;

function parseColorBytes(color) {
  const value = parseInt(String(color || "").slice(1), 16);
  if (!Number.isFinite(value)) return [0, 0, 0];
  return [(value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff];
}

function cross2(ax, ay, bx, by) {
  return ax * by - ay * bx;
}

function segmentsCross(ax, ay, bx, by, cx, cy, dx, dy) {
  const rx = bx - ax;
  const ry = by - ay;
  const sx = dx - cx;
  const sy = dy - cy;
  const denom = cross2(rx, ry, sx, sy);
  if (Math.abs(denom) < 1e-12) return false;
  const qx = cx - ax;
  const qy = cy - ay;
  const t = cross2(qx, qy, sx, sy) / denom;
  const u = cross2(qx, qy, rx, ry) / denom;
  return t >= 0 && t <= 1 && u >= 0 && u <= 1;
}

function wallLossBetween(txX, txY, px, py, walls) {
  let total = 0;
  (walls || []).forEach((wall) => {
    const vertices = wall.vertices || [];
    if (vertices.length < 2) return;
    const lossDb = wall.transmission_loss_db ?? wall.loss_db ?? 10;
    for (let i = 0; i < vertices.length; i += 1) {
      const a = vertices[i];
      const b = vertices[(i + 1) % vertices.length];
      if (
        segmentsCross(
          txX,
          txY,
          px,
          py,
          Number(a[0]),
          Number(a[1]),
          Number(b[0]),
          Number(b[1])
        )
      ) {
        total += Number(lossDb) || 0;
        break;
      }
    }
  });
  return total;
}

function wallLossAndCountBetween(txX, txY, px, py, walls) {
  let loss = 0;
  let count = 0;
  (walls || []).forEach((wall) => {
    const vertices = wall.vertices || [];
    if (vertices.length < 2) return;
    const lossDb = wall.transmission_loss_db ?? wall.loss_db ?? 10;
    for (let i = 0; i < vertices.length; i += 1) {
      const a = vertices[i];
      const b = vertices[(i + 1) % vertices.length];
      if (
        segmentsCross(
          txX,
          txY,
          px,
          py,
          Number(a[0]),
          Number(a[1]),
          Number(b[0]),
          Number(b[1])
        )
      ) {
        loss += Number(lossDb) || 0;
        count += 1;
        break;
      }
    }
  });
  return { loss, count };
}

// Best-server floor evaluation (Wave 17): mirrors the 3D floor probe in
// three_heatmap.js — the strongest transmitter serving a floor point under
// the active heatmap metric, with its distance and wall-crossing count.
export function bestServerAt(x, y, txNodes, walls, opts) {
  const list = txNodes || [];
  if (list.length === 0) return null;
  const o = opts || {};
  const metric = normalizeHeatMetric(o.metric);
  const noiseDbm = finiteOr(o.noiseDbm, -101);
  const txPowerDbm = finiteOr(o.txPowerDbm, 10);
  const carrierHz = finiteOr(o.carrierHz, 2.4e9);
  const txGainDbi = finiteOr(o.txGainDbi, 0);
  const rxGainDbi = finiteOr(o.rxGainDbi, 0);
  const cableLossDb = finiteOr(o.cableLossDb, 2.0);
  const c = 299792458;
  let best = metric === "shadow" ? Infinity : -Infinity;
  let bestTxId = null;
  let bestDistance = 0;
  let bestWalls = 0;
  for (const tx of list) {
    if (!tx || !tx.pos) continue;
    const txX = Number(tx.pos[0]);
    const txY = Number(tx.pos[1]);
    const txZ = finiteOr(tx.pos[2], 0);
    const distance = Math.max(Math.hypot(x - txX, y - txY, -txZ), 0.05);
    const fsplDb = 20 * Math.log10(4 * Math.PI * distance * carrierHz / c);
    const { loss: wallLossDb, count: wallCount } = wallLossAndCountBetween(txX, txY, x, y, walls);
    const rssiDbm = txPowerDbm + txGainDbi + rxGainDbi - cableLossDb - fsplDb - wallLossDb;
    const value = heatMetricValue({ rssiDbm, noiseDbm, fsplDb, wallLossDb }, metric);
    const better = metric === "shadow" ? value < best : value > best;
    if (better) {
      best = value;
      bestTxId = tx.id != null ? String(tx.id) : null;
      bestDistance = distance;
      bestWalls = wallCount;
    }
  }
  return { value: best, txId: bestTxId, distance: bestDistance, walls: bestWalls };
}

function annotateStatisticalPaths(paths) {
  const statistical = paths.filter((p) => p.kind === "statistical");
  const total = statistical.length;
  if (total === 0) return paths.map((path) => ({ path, statIndex: -1, statTotal: 0 }));
  let seen = 0;
  return paths.map((path) => {
    if (path.kind !== "statistical") return { path, statIndex: -1, statTotal: 0 };
    const statIndex = seen;
    seen += 1;
    return { path, statIndex, statTotal: total };
  });
}

export const SimCanvas = {
  mounted() {
    this.canvas = this.el.querySelector("canvas");
    this.ctx = this.canvas ? this.canvas.getContext("2d") : null;
    this.frame = null;
    this.lastFrame = null;
    this.raf = null;
    this.width = 1;
    this.height = 1;
    this.dpr = 1;
    this.view = null;
    this.drag = null;
    this.hover = null;
    this.hoverKey = "";
    this.dragPointer = null;
    this.placedLabels = [];
    this.heatmapCanvas = null;
    this.heatmapKey = "";
    this.heatCoveragePct = null;
    this.heatBoundsKey = null;
    this.heatMetric = normalizeHeatMetric(readChronosUiState().heatMetric);
    this.covTier = normalizeCovTier(readChronosUiState().covTier);
    this.onCovTierEvent = null;
    this.onBaselineCovEvent = null;
    this.heatMetricSelect = null;
    this.onHeatMetricChange = null;
    this.floorProbeEl = null;
    this.floorProbePointer = null;
    this.onHeatMetricEvent = null;
    this.drawWallMode = false;
    this.drawWallPreview = null;
    this.drawWallBtn = null;
    this.onDrawWallToggle = null;
    this.drawWallPointerId = null;
    this.drawWallMaterial = "concrete";
    this.drawWallMaterialSelect = null;
    this.onDrawWallMaterialChange = null;
    this.snap = this.el.dataset.snap === "true";
    this.isometric = this.el.dataset.view === "isometric";
    this.reducedMotion =
      typeof window.matchMedia === "function" &&
      window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    this.motionQuery = null;
    this.onMotionChange = null;
    this.walkSamples = [];
    this.walkMetric = "rssi";
    this._onWalkTest = null;
    this.highlightedRayIdx = null;
    this.onChronosHighlightRay = null;
    this.selectedWallId = null;
    this.onChronosSelectWall = null;

    this.scheduleDraw = this.scheduleDraw.bind(this);
    this.onResize = this.onResize.bind(this);
    this.onPointerDown = this.onPointerDown.bind(this);
    this.onPointerMove = this.onPointerMove.bind(this);
    this.onPointerUp = this.onPointerUp.bind(this);
    this.onPointerCancel = this.onPointerCancel.bind(this);
    this.onPointerLeave = this.onPointerLeave.bind(this);
    this.onLostPointerCapture = this.onLostPointerCapture.bind(this);
    this.onWindowBlur = this.onWindowBlur.bind(this);
    this.onKeyDown = this.onKeyDown.bind(this);
    this.onKeyUp = this.onKeyUp.bind(this);
    this.observer = new ResizeObserver(this.onResize);
    this.observer.observe(this.el);

    this.benchMode = Boolean(this.el.closest?.(".measurement-shell"));
    const palette = lightBenchPalette(this.el);
    if (palette) {
      Object.assign(COLORS, {
        background: palette.background, deep: palette.background, grid: palette.grid,
        gridStrong: palette.border + "77", wallFill: palette.neutral + "38",
        wallStroke: palette.muted, shadow: palette.muted + "55", los: palette.signal,
        reflection: palette.warm, diffraction: palette.edge, transmission: palette.through,
        statistical: palette.signal, tx: palette.signal, rx: palette.warm, text: palette.ink,
        muted: palette.muted, panel: palette.raised, overlayBackdrop: palette.surface + "ee",
        backdrop: palette.background + "cc", backdropMid: palette.background + "dd",
        backdropStrong: palette.background + "ee", hoverStroke: palette.signal,
        dragStroke: palette.ink, badgeStroke: palette.signal + "88", badgeText: palette.ink
      });
    }
    this.coverageShown = !this.benchMode;
    if (this.benchMode) {
      if (this.canvas) this.canvas.tabIndex = 0;
      this.benchOptions = stageOptions("Plan options");
      this.benchControls = document.createElement("div");
      this.benchControls.className = "bench-plan-options-controls";
      this.benchOptions.appendChild(this.benchControls);
      this.el.appendChild(this.benchOptions);
      const toggle = document.createElement("button");
      toggle.type = "button";
      toggle.textContent = "Coverage";
      toggle.className = "scene-3d-craft-btn";
      toggle.setAttribute("aria-pressed", "false");
      toggle.addEventListener("click", () => {
        this.coverageShown = !this.coverageShown;
        toggle.setAttribute("aria-pressed", String(this.coverageShown));
        if (!this.coverageShown) {
          this.clearFloorProbe();
          if (this.el.offsetParent !== null) window.__chronosCoverageState = null;
        }
        this.scheduleDraw();
      });
      this.benchControls.appendChild(toggle);
    }
    this.mountHeatMetricSelect();
    this.mountDrawWallButton();
    this.mountFloorProbe();
    this.onHeatMetricEvent = (event) => {
      const detail = (event && event.detail) || {};
      const raw =
        typeof detail === "string"
          ? detail
          : detail.heatMetric !== undefined
            ? detail.heatMetric
            : detail.metric !== undefined
              ? detail.metric
              : detail.value !== undefined
                ? detail.value
                : null;
      if (raw === null) return;
      const metric = normalizeHeatMetric(raw);
      if (this.heatMetricSelect) this.heatMetricSelect.value = metric;
      this.setHeatMetric(metric, false);
    };
    if (typeof window !== "undefined" && window.addEventListener) {
      window.addEventListener("chronos:heat-metric", this.onHeatMetricEvent);
    }
    this.onCovTierEvent = (event) => {
      const detail = (event && event.detail) || {};
      const next = normalizeCovTier(detail.covTier ?? detail.chronosCovTier ?? detail);
      this.covTier = next;
      this.heatmapCanvas = null;
      this.heatmapKey = "";
      this.scheduleDraw();
    };
    if (typeof window !== "undefined" && window.addEventListener) {
      window.addEventListener("chronos:cov-tier", this.onCovTierEvent);
    }
    this.onBaselineCovEvent = () => {
      if (this.lastFrame) this.scheduleDraw();
    };
    if (typeof window !== "undefined" && window.addEventListener) {
      window.addEventListener("chronos:baseline-cov", this.onBaselineCovEvent);
    }

    this.walkSamples = [];
    this.walkMetric = "rssi";
    if (typeof window !== "undefined" && window.__chronosWalkState) {
      this.walkSamples = window.__chronosWalkState.samples || [];
      this.walkMetric = window.__chronosWalkState.metric || "rssi";
    }
    this._onWalkTest = (e) => { const d = e.detail || {}; this.walkSamples = Array.isArray(d.samples) ? d.samples : []; this.walkMetric = d.metric === "snr" ? "snr" : "rssi"; if (this.lastFrame) this.scheduleDraw(); };
    if (typeof window !== "undefined" && window.addEventListener) {
      window.addEventListener("chronos:walktest", this._onWalkTest);
    }
    this.onChronosHighlightRay = (e) => {
      this.highlightedRayIdx = e.detail?.index ?? null;
      if (this.lastFrame) this.scheduleDraw();
    };
    if (typeof window !== "undefined" && window.addEventListener) {
      window.addEventListener("chronos:highlight-ray", this.onChronosHighlightRay);
    }
    this.onChronosSelectWall = (e) => {
      this.selectedWallId = e.detail?.id || null;
      if (typeof document !== "undefined" && document.documentElement) document.documentElement.dataset.chronos2dSelectedWall = this.selectedWallId || "";
      if (this.lastFrame) this.scheduleDraw();
    };
    if (typeof window !== "undefined" && window.addEventListener) {
      window.addEventListener("chronos:select-wall", this.onChronosSelectWall);
    }

    this.handleEvent("sim_frame", (frame) => {
      this.frame = frame;
      this.lastFrame = frame;
      this.scheduleDraw();
    });

    this.handleEvent("snap_state", ({ enabled }) => {
      this.snap = Boolean(enabled);
    });

    this.handleEvent("view_mode", ({ mode }) => {
      this.isometric = mode === "isometric";
      this.drag = null;
      this.hover = null;
      this.floorProbePointer = null;
      this.clearFloorProbe();
      this.drawWallPreview = null;
      this.drawWallPointerId = null;
      this.updateCanvasLabel();
      this.scheduleDraw();
    });

    if (this.canvas) {
      this.canvas.addEventListener("pointerdown", this.onPointerDown);
      this.canvas.addEventListener("pointermove", this.onPointerMove);
      this.canvas.addEventListener("pointerup", this.onPointerUp);
      this.canvas.addEventListener("pointercancel", this.onPointerCancel);
      this.canvas.addEventListener("pointerleave", this.onPointerLeave);
      this.canvas.addEventListener("lostpointercapture", this.onLostPointerCapture);
    }
    window.addEventListener("blur", this.onWindowBlur);
    window.addEventListener("keydown", this.onKeyDown);
    window.addEventListener("keyup", this.onKeyUp);
    if (typeof window.matchMedia === "function") {
      this.motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
      this.reducedMotion = this.motionQuery.matches;
      this.onMotionChange = (event) => {
        this.reducedMotion = event.matches;
        this.scheduleDraw();
      };
      if (this.motionQuery.addEventListener) {
        this.motionQuery.addEventListener("change", this.onMotionChange);
      } else if (this.motionQuery.addListener) {
        this.motionQuery.addListener(this.onMotionChange);
      }
    }

    this.onResize();
  },

  mountFloorProbe() {
    if (!this.el || typeof document === "undefined" || typeof document.createElement !== "function") return;
    if (this.floorProbeEl) return;
    const probe = document.createElement("span");
    probe.className = "scene-canvas-probe";
    probe.setAttribute("role", "status");
    probe.setAttribute("aria-label", "Best serving access point at pointer");
    probe.textContent = "";
    probe.hidden = true;
    this.el.appendChild(probe);
    this.floorProbeEl = probe;
  },

  clearFloorProbe() {
    const el = this.floorProbeEl;
    if (!el) return;
    el.textContent = "";
    el.hidden = true;
  },

  updateFloorProbe(px, py) {
    const el = this.floorProbeEl;
    if (!el) return;
    if (this.isometric || !this.coverageShown || !this.frame || !this.view) {
      this.clearFloorProbe();
      return;
    }
    const txNodes = (this.frame.nodes || []).filter((node) => node.type === "tx" && node.pos);
    if (txNodes.length <= 1) {
      this.clearFloorProbe();
      return;
    }
    const [x, y] = this.view.unproject(px, py);
    const b = this.view.bounds;
    if (
      !Number.isFinite(x) ||
      !Number.isFinite(y) ||
      !b ||
      x < b.min[0] ||
      x > b.max[0] ||
      y < b.min[1] ||
      y > b.max[1]
    ) {
      this.clearFloorProbe();
      return;
    }
    const metrics = this.frame.metrics || {};
    const result = bestServerAt(x, y, txNodes, this.frame.walls || [], {
      metric: this.heatmapMetric(),
      noiseDbm: this.heatmapNoiseDbm(metrics),
      txPowerDbm: metrics.tx_power_dbm,
      carrierHz: metrics.carrier_freq_hz,
      txGainDbi: metrics.tx_gain_dbi,
      rxGainDbi: metrics.rx_gain_dbi,
      cableLossDb: metrics.cable_loss_db
    });
    if (!result || !Number.isFinite(result.value) || !result.txId) {
      this.clearFloorProbe();
      return;
    }
    const metric = this.heatmapMetric();
    const label = metric === "snr" ? "SNR" : metric === "shadow" ? "Loss" : "RSSI";
    const unit = metric === "rssi" ? "dBm" : "dB";
    const text =
      "Probe " +
      label +
      " " +
      result.value.toFixed(1) +
      " " +
      unit +
      " \u00b7 " +
      result.txId +
      " \u00b7 " +
      result.distance.toFixed(1) +
      " m \u00b7 " +
      result.walls +
      "w";
    if (el.textContent !== text) el.textContent = text;
    el.hidden = false;
  },

  mountHeatMetricSelect() {
    if (!this.el || typeof document === "undefined" || typeof document.createElement !== "function") return;
    if (this.heatMetricSelect) return;
    const select = document.createElement("select");
    select.className = "scene-3d-craft-select heat-metric-select";
    select.setAttribute("aria-label", "Heatmap metric");
    if (!this.benchControls) select.style.cssText = "position:absolute;top:12px;right:12px;z-index:6;";
    [
      ["rssi", "RSSI dBm"],
      ["snr", "SNR dB"],
      ["shadow", "Loss dB"]
    ].forEach(([value, label]) => {
      const option = document.createElement("option");
      option.value = value;
      option.textContent = label;
      select.appendChild(option);
    });
    select.value = this.heatMetric;
    this.onHeatMetricChange = () => {
      const metric = normalizeHeatMetric(select.value);
      this.setHeatMetric(metric, true);
      try {
        select.blur();
      } catch (_error) {}
    };
    select.addEventListener("change", this.onHeatMetricChange);
    (this.benchControls || this.el).appendChild(select);
    this.heatMetricSelect = select;
  },

  mountDrawWallButton() {
    if (!this.el || typeof document === "undefined" || typeof document.createElement !== "function") return;
    if (this.drawWallBtn) return;
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "scene-3d-craft-btn draw-wall-btn";
    btn.setAttribute("aria-pressed", "false");
    btn.title = "Draw a new wall by dragging on the floorplan";
    btn.textContent = "Draw Wall";
    if (!this.benchControls) btn.style.cssText = "position:absolute;top:12px;right:calc(12px + 128px);z-index:6;";
    this.onDrawWallToggle = () => {
      this.setDrawWallMode(!this.drawWallMode);
    };
    btn.addEventListener("click", this.onDrawWallToggle);
    (this.benchControls || this.el).appendChild(btn);
    this.drawWallBtn = btn;

    if (!this.drawWallMaterialSelect) {
      const matSelect = document.createElement("select");
      matSelect.className = "scene-3d-craft-select draw-wall-material";
      matSelect.setAttribute("aria-label", "Wall material brush");
      matSelect.title = "Material for drawn walls";
      matSelect.hidden = true;
      if (!this.benchControls) matSelect.style.cssText = "position:absolute;top:12px;right:calc(12px + 226px);z-index:6;max-width:120px;";
      DRAW_WALL_MATERIALS.forEach(([value, label]) => {
        const option = document.createElement("option");
        option.value = value;
        option.textContent = label;
        matSelect.appendChild(option);
      });
      matSelect.value = "concrete";
      this.onDrawWallMaterialChange = () => {
        this.drawWallMaterial = matSelect.value;
        try {
          matSelect.blur();
        } catch (_error) {}
        this.scheduleDraw();
      };
      matSelect.addEventListener("change", this.onDrawWallMaterialChange);
      (this.benchControls || this.el).appendChild(matSelect);
      this.drawWallMaterialSelect = matSelect;
    }

    this.positionDrawWallButton();
  },

  positionDrawWallButton() {
    if (!this.el || this.benchControls) return;
    if (!this.drawWallBtn && !this.drawWallMaterialSelect) return;
    const width = this.el.clientWidth;
    if (width > 0 && width < 560) {
      if (this.drawWallBtn) {
        this.drawWallBtn.style.top = "44px";
        this.drawWallBtn.style.right = "12px";
      }
      if (this.drawWallMaterialSelect) {
        this.drawWallMaterialSelect.style.top = "76px";
        this.drawWallMaterialSelect.style.right = "12px";
      }
    } else {
      if (this.drawWallBtn) {
        this.drawWallBtn.style.top = "12px";
        this.drawWallBtn.style.right = "calc(12px + 128px)";
      }
      if (this.drawWallMaterialSelect) {
        this.drawWallMaterialSelect.style.top = "12px";
        this.drawWallMaterialSelect.style.right = "calc(12px + 226px)";
      }
    }
  },

  setDrawWallMode(on) {
    this.drawWallMode = Boolean(on);
    if (!this.drawWallMode) {
      this.drawWallPreview = null;
      this.drawWallPointerId = null;
    }
    if (this.drawWallBtn) {
      this.drawWallBtn.setAttribute("aria-pressed", this.drawWallMode ? "true" : "false");
      this.drawWallBtn.classList.toggle("is-active", this.drawWallMode);
    }
    if (this.drawWallMaterialSelect) this.drawWallMaterialSelect.hidden = !this.drawWallMode;
    if (this.canvas) {
      this.canvas.style.cursor = this.drawWallMode ? "crosshair" : "";
      this.canvas.style.touchAction = this.drawWallMode ? "none" : "";
    }
    this.scheduleDraw();
  },

  exitDrawWallMode() {
    this.drawWallMode = false;
    this.drawWallPreview = null;
    this.drawWallPointerId = null;
    if (this.drawWallBtn) {
      this.drawWallBtn.setAttribute("aria-pressed", "false");
      this.drawWallBtn.classList.remove("is-active");
    }
    if (this.drawWallMaterialSelect) this.drawWallMaterialSelect.hidden = !this.drawWallMode;
    if (this.canvas) {
      this.canvas.style.cursor = "";
      this.canvas.style.touchAction = "";
    }
    this.scheduleDraw();
  },

  setHeatMetric(metric, dispatchEvent) {
    const normalized = normalizeHeatMetric(metric);
    this.heatMetric = normalized;
    if (this.heatMetricSelect && this.heatMetricSelect.value !== normalized) {
      this.heatMetricSelect.value = normalized;
    }
    this.heatmapCanvas = null;
    this.heatmapKey = "";
    if (dispatchEvent) {
      writeChronosUiState({ heatMetric: normalized });
      if (typeof window !== "undefined" && window.dispatchEvent) {
        window.dispatchEvent(
          new CustomEvent("chronos:heat-metric", { detail: { heatMetric: normalized, metric: normalized } })
        );
      }
    }
    this.scheduleDraw();
  },

  updateCanvasLabel() {
    if (!this.canvas) return;
    this.canvas.setAttribute(
      "aria-label",
      this.isometric
        ? "Isometric view of the simulated scene"
        : "Top-down view of the simulated scene"
    );
  },

  onResize() {
    if (!this.canvas) return;
    const dpr = clamp(window.devicePixelRatio || 1, 1, 2.5);
    const width = Math.max(1, Math.round(this.el.clientWidth));
    const height = Math.max(1, Math.round(this.el.clientHeight));
    if (width === this.width && height === this.height && dpr === this.dpr) {
      this.positionDrawWallButton();
      this.scheduleDraw();
      return;
    }
    this.width = width;
    this.height = height;
    this.dpr = dpr;
    this.canvas.width = Math.round(width * dpr);
    this.canvas.height = Math.round(height * dpr);
    this.positionDrawWallButton();
    this.scheduleDraw();
  },

  scheduleDraw() {
    // Reduced-motion (D4): render strictly on demand. Canvas 2D already
    // draws only on frame/interaction demand, but under reduced motion we
    // paint synchronously so there are zero idle rAF callbacks at all.
    if (this.reducedMotion) {
      if (this.raf) {
        cancelAnimationFrame(this.raf);
        this.raf = null;
      }
      this.draw();
      return;
    }
    if (this.raf) return;
    this.raf = requestAnimationFrame(() => {
      this.raf = null;
      this.draw();
    });
  },

  draw() {
    const ctx = this.ctx;
    if (!ctx || !this.canvas || this.canvas.offsetParent === null) return;

    const { width: w, height: h, dpr } = this;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);
    ctx.fillStyle = COLORS.background;
    ctx.fillRect(0, 0, w, h);

    const frame = this.frame;
    if (!frame) {
      this.view = null;
      this.drawPlaceholder(ctx, w, h, "Waiting for the first simulation frame…");
      return;
    }

    this.placedLabels = [];
    const view = this.computeView(frame, w, h);
    this.view = view;

    let nodes = frame.nodes || [];
    let walls = frame.walls || [];
    const preview = this.drag && this.drag.preview;
    if (preview) {
      if (preview.kind === "node") {
        nodes = nodes.map((node) =>
          node.id === preview.id ? { ...node, pos: [preview.pos[0], preview.pos[1], node.pos[2]] } : node
        );
      } else {
        walls = walls.map((wall) =>
          wall.id === preview.id ? { ...wall, vertices: preview.vertices } : wall
        );
      }
    }

    const rawPaths = frame.paths || [];
    if (!view.isometric && this.coverageShown) this.drawHeatmap(ctx, { nodes, walls, view });
    this.drawGrid(ctx, { w, h, ...view });
    if (view.isometric) {
      this.drawIsoScene(ctx, { nodes, walls, paths: rawPaths }, view.project);
    } else {
      this.drawWalls(ctx, walls, view.project);
      this.drawPaths(ctx, rawPaths, view.project);
      this.drawWalkTrail(ctx, view);
      this.drawNodes(ctx, nodes, view.project);
    }

    const statCount = rawPaths.filter((p) => p.kind === "statistical").length;
    if (statCount > 0) this.drawTdlBadge(ctx, statCount);

    if (this.hover) this.drawHover(ctx, view);
    if (this.drawWallPreview) this.drawDrawWallPreview(ctx, view);
    if (this.drag && this.drag.preview) this.drawDragCue(ctx);
    // The scene may have changed under a stationary pointer (undo, TX add/
    // remove, drag commit): refresh the 2D probe against the latest frame,
    // and hide it outright when a single TX can no longer be "serving".
    if (!view.isometric) {
      if (this.floorProbePointer) {
        this.updateFloorProbe(this.floorProbePointer[0], this.floorProbePointer[1]);
      } else {
        const probeTxCount = (frame.nodes || []).filter((node) => node.type === "tx").length;
        if (probeTxCount <= 1) this.clearFloorProbe();
      }
    }
    if (!view.isometric && this.coverageShown) this.drawHeatLegend(ctx, w, h);
    this.drawScaleBar(ctx, { w, h, ...view });
  },

  drawTdlBadge(ctx, tapCount) {
    const label = `Statistical TDL · ${tapCount} taps (fanned)`;
    ctx.save();
    ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
    const width = ctx.measureText(label).width;
    ctx.fillStyle = COLORS.overlayBackdrop;
    ctx.strokeStyle = COLORS.badgeStroke;
    ctx.lineWidth = 1;
    ctx.fillRect(14, 12, width + 14, 22);
    ctx.strokeRect(14, 12, width + 14, 22);
    ctx.fillStyle = COLORS.badgeText;
    ctx.textAlign = "left";
    ctx.textBaseline = "middle";
    ctx.fillText(label, 21, 23);
    ctx.restore();
  },

  computeView(frame, w, h) {
    const bounds = frame.bounds || { min: [-5, -5], max: [5, 5] };
    const minX = Number(bounds.min[0]);
    const minY = Number(bounds.min[1]);
    const maxX = Number(bounds.max[0]);
    const maxY = Number(bounds.max[1]);
    const spanX = Math.max(maxX - minX, 1e-6);
    const spanY = Math.max(maxY - minY, 1e-6);
    const pad = Math.min(32, Math.max(16, Math.min(w, h) * 0.05));
    const midX = (minX + maxX) / 2;
    const midY = (minY + maxY) / 2;

    if (this.isometric) {
      const { minZ, maxZ } = zRange(frame);
      const span = Math.max(spanX + spanY, 1e-6);
      const isoHeight = Math.max(span / 2 + (maxZ - minZ), 1e-6);
      const scale = Math.max(Math.min((w - pad * 2) / span, (h - pad * 2) / isoHeight), 1e-6);
      const cx = w / 2;
      const cy = h / 2 + ((maxZ + minZ) * scale) / 2;

      const project = ([x, y, z]) =>
        isoProject(Number(x) - midX, Number(y) - midY, Number(z) || 0, cx, cy, scale);
      const unproject = (px, py) => {
        const [dx, dy] = isoUnproject(px, py, cx, cy, scale);
        return [midX + dx, midY + dy];
      };
      const gridStep = niceStep(Math.max(spanX, spanY), scale, 56);

      return { bounds, minX, minY, maxX, maxY, scale, project, unproject, gridStep, isometric: true };
    }

    const volume = this.benchMode ? measurementVolume(frame) : null;
    const scale = volume
      ? Math.max(1e-6, Math.min((w - 4 * pad) / Math.max(1.2, volume.span[0] + 0.7),
        (h - 3 * pad) / Math.max(1.7, volume.span[1] + 0.7)))
      : Math.min((w - pad * 2) / spanX, (h - pad * 2) / spanY);
    const originX = volume ? w / 2 - (volume.center[0] - minX) * scale : (w - spanX * scale) / 2;
    const originY = volume ? h / 2 - (volume.center[1] - minY) * scale : (h - spanY * scale) / 2;

    const project = ([x, y]) => [
      originX + (Number(x) - minX) * scale,
      h - originY - (Number(y) - minY) * scale
    ];
    const unproject = (px, py) => [
      minX + (px - originX) / scale,
      minY + (h - originY - py) / scale
    ];
    const gridStep = niceStep(Math.max(spanX, spanY), scale, 56);

    return { bounds, minX, minY, maxX, maxY, scale, project, unproject, gridStep, isometric: false };
  },

  drawPlaceholder(ctx, w, h, message) {
    ctx.fillStyle = COLORS.muted;
    ctx.font = "500 13px ui-sans-serif, system-ui, sans-serif";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText(message, w / 2, h / 2);
  },

  drawGrid(ctx, { w, h, minX, minY, maxX, maxY, scale, project, gridStep, isometric }) {
    const step = gridStep > 0 ? gridStep : niceStep(Math.max(maxX - minX, maxY - minY), scale, 56);
    const startX = Math.ceil(minX / step) * step;
    const startY = Math.ceil(minY / step) * step;

    const strokeVertical = (x) => {
      const [ax, ay] = isometric ? project([x, minY]) : [project([x, minY])[0], 0];
      const [bx, by] = isometric ? project([x, maxY]) : [project([x, maxY])[0], h];
      ctx.beginPath();
      ctx.moveTo(ax, ay);
      ctx.lineTo(bx, by);
      ctx.stroke();
    };
    const strokeHorizontal = (y) => {
      const [ax, ay] = isometric ? project([minX, y]) : [0, project([minX, y])[1]];
      const [bx, by] = isometric ? project([maxX, y]) : [w, project([maxX, y])[1]];
      ctx.beginPath();
      ctx.moveTo(ax, ay);
      ctx.lineTo(bx, by);
      ctx.stroke();
    };

    ctx.save();
    ctx.lineWidth = 1;
    ctx.strokeStyle = COLORS.grid;
    for (let x = startX; x <= maxX + step * 0.001; x += step) strokeVertical(x);
    for (let y = startY; y <= maxY + step * 0.001; y += step) strokeHorizontal(y);

    ctx.strokeStyle = COLORS.gridStrong;
    if (minX <= 0 && maxX >= 0) strokeVertical(0);
    if (minY <= 0 && maxY >= 0) strokeHorizontal(0);
    ctx.restore();
  },

  heatmapNoiseDbm(metrics) {
    const source = metrics || {};
    if (source.noise_power_dbm != null && Number.isFinite(Number(source.noise_power_dbm))) {
      return Number(source.noise_power_dbm);
    }
    const bw = finiteOr(source.bandwidth_hz, 20e6);
    return -174 + 10 * Math.log10(Math.max(bw, 1)) + 7;
  },

  heatmapMetric() {
    return normalizeHeatMetric(this.heatMetric);
  },

  heatmapCacheKey(frame, nodes, walls, view) {
    const metrics = (frame && frame.metrics) || {};
    const txNodes = (nodes || []).filter((node) => node.type === "tx" && node.pos);
    const txKey = txNodes.map((tx) => `${tx.pos[0]},${tx.pos[1]},${finiteOr(tx.pos[2], 0)}`).join(";");
    const wallKey = (walls || [])
      .map(
        (wall) =>
          `${wall.transmission_loss_db ?? wall.loss_db ?? 10}:${(wall.vertices || [])
            .map((vertex) => `${vertex[0]},${vertex[1]},${vertex[2] ?? 0}`)
            .join(";")}`
      )
      .join("|");
    const metric = this.heatmapMetric();
    const noiseDbm = this.heatmapNoiseDbm(metrics);
    const metricKey = [
      metrics.tx_power_dbm ?? 10,
      metrics.carrier_freq_hz ?? 2.4e9,
      metrics.tx_gain_dbi ?? 0,
      metrics.rx_gain_dbi ?? 0,
      metrics.cable_loss_db ?? 2.0,
      metric,
      noiseDbm,
      this.covTier
    ].join(":");
    return [txKey, metricKey, wallKey, view.minX, view.minY, view.maxX, view.maxY].join("|");
  },

  buildHeatmap(frame, nodes, walls, view) {
    const isCanvasVisible =
      Boolean(this.el) &&
      !this.el.hidden &&
      !(this.el.classList && this.el.classList.contains("hidden")) &&
      this.active !== false &&
      (!this.el.offsetParent || this.el.offsetParent !== null) &&
      (!this.canvas || this.canvas.offsetParent !== null);
    const setContourCells = (count) => {
      try {
        if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
          document.documentElement.dataset.chronosHeatContourCells = String(count);
          document.documentElement.dataset.chronosHeatContourCells2d = String(count);
        }
      } catch (_error) {}
    };
    const setHandoffCells = (count) => {
      if (!isCanvasVisible) return;
      try {
        if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
          document.documentElement.dataset.chronosHandoffCells = String(count);
        }
      } catch (_error) {}
    };
    const txNodes = (nodes || []).filter((node) => node.type === "tx" && node.pos);
    if (txNodes.length === 0) {
      this.heatCoveragePct = null;
      this.heatBoundsKey = null;
      this.heatHandoffCells = 0;
      setContourCells(0);
      setHandoffCells(0);
      return null;
    }
    if (typeof document === "undefined" || typeof document.createElement !== "function") {
      this.heatCoveragePct = null;
      this.heatBoundsKey = null;
      this.heatHandoffCells = 0;
      setContourCells(0);
      setHandoffCells(0);
      return null;
    }

    const metrics = (frame && frame.metrics) || {};
    const txPowerDbm = finiteOr(metrics.tx_power_dbm, 10);
    const carrierHz = finiteOr(metrics.carrier_freq_hz, 2.4e9);
    const txGainDbi = finiteOr(metrics.tx_gain_dbi, 0);
    const rxGainDbi = finiteOr(metrics.rx_gain_dbi, 0);
    const cableLossDb = finiteOr(metrics.cable_loss_db, 2.0);
    const metric = this.heatmapMetric();
    const noiseDbm = this.heatmapNoiseDbm(metrics);

    const warm = parseColorBytes(COLORS.tx);
    const cool = parseColorBytes(COLORS.rx);
    const background = parseColorBytes(COLORS.bg ?? COLORS.background);

    const canvas = document.createElement("canvas");
    canvas.width = HEATMAP_GRID;
    canvas.height = HEATMAP_GRID;
    const hctx = canvas.getContext("2d");
    if (!hctx) {
      this.heatCoveragePct = null;
      this.heatBoundsKey = null;
      this.heatHandoffCells = 0;
      setContourCells(0);
      setHandoffCells(0);
      return null;
    }
    const image = hctx.createImageData(HEATMAP_GRID, HEATMAP_GRID);
    const data = image.data;
    const c = 299792458;
    let covered = 0;
    const thresholdsCov = covThresholds(this.covTier);
    const contourThreshold2d = metric === "snr" ? thresholdsCov.snrDb : thresholdsCov.rssiDbm;
    const contourActive2d = metric !== "shadow" && txNodes.length > 0 && Number.isFinite(contourThreshold2d);
    const aboveMask = contourActive2d ? new Uint8Array(HEATMAP_GRID * HEATMAP_GRID) : null;
    const handoffActive2d = txNodes.length > 1;
    const bestTxIdx = handoffActive2d ? new Uint8Array(HEATMAP_GRID * HEATMAP_GRID) : null;

    const N = 64;
    for (let row = 0; row < N; row += 1) {
      const y = view.minY + (row / (N - 1)) * (view.maxY - view.minY);
      for (let col = 0; col < N; col += 1) {
        const x = view.minX + (col / (N - 1)) * (view.maxX - view.minX);
        let best = metric === "shadow" ? Infinity : -Infinity;
        let bestRssi = -Infinity;
        let bestWall = 0;
        let winIdx = 0;
        for (let txIdx = 0; txIdx < txNodes.length; txIdx += 1) {
          const tx = txNodes[txIdx];
          const txX = Number(tx.pos[0]);
          const txY = Number(tx.pos[1]);
          const txZ = finiteOr(tx.pos[2], 0);
          const distance = Math.max(Math.hypot(x - txX, y - txY, -txZ), 0.05);
          const fsplDb =
            20 * Math.log10(4 * Math.PI * distance * carrierHz / c);
          const wallLossDb = wallLossBetween(txX, txY, x, y, walls);
          const rssiDbm =
            txPowerDbm + txGainDbi + rxGainDbi - cableLossDb - fsplDb - wallLossDb;
          const v = heatMetricValue({ rssiDbm, noiseDbm, fsplDb, wallLossDb }, metric);
          const better = metric === "shadow" ? v < best : v > best;
          if (better) {
            best = v;
            bestRssi = rssiDbm;
            bestWall = wallLossDb;
            winIdx = txIdx;
          }
        }
        if (bestTxIdx) bestTxIdx[row * N + col] = winIdx;
        const value = best;
        const thresholds = covThresholds(this.covTier);
        if (metric === "shadow" ? bestWall > 0 : metric === "snr" ? value >= thresholds.snrDb : bestRssi >= thresholds.rssiDbm) covered += 1;
        if (aboveMask) {
          const thr = metric === "snr" ? thresholds.snrDb : thresholds.rssiDbm;
          const val = metric === "snr" ? value : bestRssi;
          aboveMask[(N - 1 - row) * N + col] = val >= thr ? 1 : 0;
        }
        const normalized =
          metric === "snr"
            ? clamp((value + 10) / 90, 0, 1)
            : metric === "shadow"
              ? clamp(value / 100, 0, 1)
              : clamp((value + 110) / 80, 0, 1);
        const offset = ((N - 1 - row) * N + col) * 4;
        data[offset] = Math.round(background[0] + (warm[0] - background[0]) * normalized);
        data[offset + 1] = Math.round(background[1] + (cool[1] - background[1]) * normalized * 0.75 + (warm[1] - background[1]) * normalized * 0.25);
        data[offset + 2] = Math.round(background[2] + (cool[2] - background[2]) * normalized);
        data[offset + 3] = Math.round(normalized * HEATMAP_MAX_ALPHA);
      }
    }
    this.heatCoveragePct = (covered / (N * N)) * 100;
    this.heatBoundsKey = `${view.minX.toFixed(2)},${view.minY.toFixed(2)},${view.maxX.toFixed(2)},${view.maxY.toFixed(2)}`;
    let contourCells = 0;
    if (contourActive2d && aboveMask) {
      const W2 = N;
      const H2 = N;
      for (let gy = 0; gy < H2; gy += 1) {
        for (let gx = 0; gx < W2; gx += 1) {
          const idx = gy * W2 + gx;
          if (aboveMask[idx] !== 1) continue;
          const isBoundary =
            (gx > 0 && aboveMask[idx - 1] === 0) ||
            (gx + 1 < W2 && aboveMask[idx + 1] === 0) ||
            (gy > 0 && aboveMask[idx - W2] === 0) ||
            (gy + 1 < H2 && aboveMask[idx + W2] === 0);
          if (!isBoundary) continue;
          const o = idx * 4;
          data[o] = Math.min(255, Math.round(data[o] * 0.22 + 240 * 0.78));
          data[o + 1] = Math.min(255, Math.round(data[o + 1] * 0.22 + 248 * 0.78));
          data[o + 2] = Math.min(255, Math.round(data[o + 2] * 0.22 + 255 * 0.78));
          data[o + 3] = Math.max(data[o + 3], 235);
          contourCells += 1;
        }
      }
    }
    this.heatContourCells = contourCells;
    setContourCells(contourCells);
    let handoffCells = 0;
    if (bestTxIdx) {
      const handoffHex = String(COLORS.rx || COLORS.reflection || "").slice(1);
      const hr = parseInt(handoffHex.slice(0, 2), 16) || 0;
      const hg = parseInt(handoffHex.slice(2, 4), 16) || 0;
      const hb = parseInt(handoffHex.slice(4, 6), 16) || 0;
      for (let row = 0; row < N; row += 1) {
        for (let col = 0; col < N; col += 1) {
          const idx = row * N + col;
          if (!((col + 1 < N && bestTxIdx[idx] !== bestTxIdx[idx + 1]) || (row + 1 < N && bestTxIdx[idx] !== bestTxIdx[idx + N]))) continue;
          const p = ((N - 1 - row) * N + col) * 4;
          data[p] = Math.round(data[p] * 0.25 + hr * 0.75);
          data[p + 1] = Math.round(data[p + 1] * 0.25 + hg * 0.75);
          data[p + 2] = Math.round(data[p + 2] * 0.25 + hb * 0.75);
          data[p + 3] = Math.max(data[p + 3], 240);
          handoffCells += 1;
        }
      }
    }
    this.heatHandoffCells = handoffCells;
    setHandoffCells(handoffCells);
    hctx.putImageData(image, 0, 0);
    return canvas;
  },

  drawHeatmap(ctx, { nodes, walls, view }) {
    const frame = this.frame;
    this.heatCoverageRevision = null;
    const txNodes = (nodes || []).filter((node) => node.type === "tx" && node.pos);
    if (!frame || txNodes.length === 0) {
      this.heatCoveragePct = null;
      this.heatBoundsKey = null;
      this.heatHandoffCells = 0;
      try {
        if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
          document.documentElement.dataset.chronosHeatContourCells = "0";
          document.documentElement.dataset.chronosHeatContourCells2d = "0";
        }
        const canvasVisible =
          Boolean(this.el) &&
          !this.el.hidden &&
          !(this.el.classList && this.el.classList.contains("hidden")) &&
          this.active !== false &&
          (!this.el.offsetParent || this.el.offsetParent !== null) &&
          (!this.canvas || this.canvas.offsetParent !== null);
        if (canvasVisible && typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
          document.documentElement.dataset.chronosHandoffCells = "0";
        }
      } catch (_error) {}
      return;
    }
    const key = this.heatmapCacheKey(frame, nodes, walls, view);
    if (!this.heatmapCanvas || key !== this.heatmapKey) {
      const canvas = this.buildHeatmap(frame, nodes, walls, view);
      if (!canvas) return;
      this.heatmapCanvas = canvas;
      this.heatmapKey = key;
    } else {
      const canvasVisible =
        Boolean(this.el) &&
        !this.el.hidden &&
        !(this.el.classList && this.el.classList.contains("hidden")) &&
        this.active !== false &&
        (!this.el.offsetParent || this.el.offsetParent !== null) &&
        (!this.canvas || this.canvas.offsetParent !== null);
      if (canvasVisible && Number.isFinite(this.heatHandoffCells) && typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
        document.documentElement.dataset.chronosHandoffCells = String(this.heatHandoffCells);
      }
    }
    if (!this.drag?.preview) this.heatCoverageRevision = frame.frame_revision;
    const [x0, y0] = view.project([view.minX, view.maxY]);
    const [x1, y1] = view.project([view.maxX, view.minY]);
    ctx.save();
    ctx.globalAlpha = 1;
    ctx.imageSmoothingEnabled = true;
    ctx.drawImage(this.heatmapCanvas, x0, y0, Math.max(1, x1 - x0), Math.max(1, y1 - y0));
    ctx.restore();
  },

  drawHeatLegend(ctx, w, h) {
    const metric = this.heatmapMetric();
    const label = metric === "snr" ? "SNR dB" : metric === "shadow" ? "Loss dB" : "RSSI dBm";
    const range =
      metric === "snr"
        ? "-10 to 80 dB"
        : metric === "shadow"
          ? "0 to 100 dB"
          : "-110 to -30 dBm";
    const thresholds = covThresholds(this.covTier);
    let covText =
      this.heatCoveragePct != null && Number.isFinite(this.heatCoveragePct)
        ? metric === "shadow"
          ? `Shadowed ${this.heatCoveragePct.toFixed(1)}%`
          : metric === "snr"
            ? `Cov ${this.heatCoveragePct.toFixed(1)}% ≥ ${thresholds.snrDb} dB`
            : `Cov ${this.heatCoveragePct.toFixed(1)}% ≥ ${thresholds.rssiDbm} dBm`
        : "";
    const visible2d =
      Boolean(
        this.el &&
          !this.el.hidden &&
          !(this.el.classList && this.el.classList.contains("hidden")) &&
          this.active !== false &&
          this.el.offsetParent !== null &&
          this.canvas &&
          this.canvas.offsetParent !== null
      );
    if (visible2d && typeof window !== "undefined") {
      const frameNodes = (this.frame && this.frame.nodes) || [];
      const txNodes = frameNodes.filter((node) => node && node.type === "tx" && node.pos);
      const hasTx = this.frame ? txNodes.length > 0 : Number.isFinite(this.heatCoveragePct);
      const boundsKey = this.heatBoundsKey || null;
      const covPct = this.heatCoveragePct;
      const threshold = metric === "snr" ? thresholds.snrDb : thresholds.rssiDbm;
      const coverageState =
        metric !== "shadow" && hasTx && Number.isFinite(covPct)
          ? {
              pct: covPct,
              metric,
              tier: normalizeCovTier(this.covTier),
              boundsKey,
              frameRevision: this.heatCoverageRevision,
              frameTick:
                this.frame && Number.isFinite(Number(this.frame.tick))
                  ? Math.round(Number(this.frame.tick))
                  : null,
              thresholdLabel: metric === "snr" ? `SNR ≥ ${threshold} dB` : `RSSI ≥ ${threshold} dBm`
            }
          : null;
      window.__chronosCoverageState = coverageState;
      let delta = null;
      const base = window.__chronosBaselineCov;
      if (
        coverageState &&
        base &&
        Number.isFinite(base.pct) &&
        base.metric === coverageState.metric &&
        base.tier === coverageState.tier &&
        base.boundsKey === coverageState.boundsKey
      ) {
        delta = covPct - base.pct;
      }
      try {
        if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
          document.documentElement.dataset.chronosCovDelta = delta === null ? "" : delta.toFixed(1);
        }
      } catch (_error) {}
      if (covText && delta !== null) {
        covText +=
          delta > 0.05 ? ` (+${delta.toFixed(1)}%)` : delta < -0.05 ? ` (−${Math.abs(delta).toFixed(1)}%)` : " (0.0%)";
      }
    }
    const barW = 96;
    const barH = 8;
    const x = 18;
    const hasCov = covText.length > 0;
    const barY = hasCov ? h - 90 : h - 72;
    const boxH = hasCov ? 70 : 36;
    const labelW = (() => {
      ctx.save();
      ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
      const measured = ctx.measureText(label).width;
      const rangeMeasured = ctx.measureText(range).width;
      ctx.restore();
      ctx.save();
      ctx.font = "500 11px ui-monospace, SFMono-Regular, monospace";
      const covMeasured = covText ? ctx.measureText(covText).width : 0;
      ctx.restore();
      return Math.max(measured, rangeMeasured, covMeasured);
    })();
    const legendW = Math.max(barW, labelW) + 16;

    ctx.save();
    ctx.fillStyle = COLORS.overlayBackdrop;
    ctx.strokeStyle = COLORS.badgeStroke;
    ctx.lineWidth = 1;
    ctx.fillRect(x - 4, barY - 30, legendW, boxH);
    ctx.strokeRect(x - 4, barY - 30, legendW, boxH);

    for (let i = 0; i < barW; i += 1) {
      const t = barW > 1 ? i / (barW - 1) : 0;
      const alpha = Math.round(t * HEATMAP_MAX_ALPHA);
      if (alpha <= 0) continue;
      ctx.globalAlpha = alpha / 255;
      ctx.fillStyle = heightColor(COLORS.tx, t * Z_VISUAL_RANGE);
      ctx.fillRect(x + i, barY, 1, barH);
    }
    ctx.globalAlpha = 1;

    ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
    ctx.fillStyle = COLORS.text;
    ctx.textAlign = "left";
    ctx.textBaseline = "middle";
    ctx.fillText(label, x, barY - 16);
    ctx.fillStyle = COLORS.muted;
    ctx.font = "500 11px ui-monospace, SFMono-Regular, monospace";
    ctx.fillText(range, x, barY + barH + 8);
    if (covText) {
      ctx.fillStyle = COLORS.muted;
      ctx.font = "500 11px ui-monospace, SFMono-Regular, monospace";
      ctx.fillText(covText, x, barY + barH + 22);
    }
    ctx.restore();
  },

  drawWalls(ctx, walls, project) {
    walls.forEach((wall) => this.drawWall(ctx, wall, project));
  },

  drawWall(ctx, wall, project) {
    const vertices = (wall.vertices || []).map(project);
    if (vertices.length < 2) return;

    ctx.save();
    ctx.shadowColor = COLORS.shadow;
    ctx.shadowBlur = 8;

    ctx.beginPath();
    ctx.moveTo(vertices[0][0], vertices[0][1]);
    vertices.slice(1).forEach(([x, y]) => ctx.lineTo(x, y));
    ctx.closePath();
    ctx.fillStyle = COLORS.wallFill;
    ctx.fill();
    const wallStyle = {
      concrete: { width: 4.5, dash: [] },
      brick: { width: 3.5, dash: [] },
      metal: { width: 3.5, dash: [] },
      wood: { width: 2.5, dash: [] },
      drywall: { width: 2.5, dash: [] },
      glass: { width: 2, dash: [5, 4] }
    }[wall.material] || { width: 3, dash: [] };
    // v2.8.0 selected-wall glow: a crisp wider stroke behind the wall
    // segment (base width + 4 at 0.55 alpha) in the palette accent, drawn
    // before the normal stroke so the fill/edge stay on top.
    if (this.selectedWallId && String(wall.id) === String(this.selectedWallId)) {
      ctx.save();
      ctx.globalAlpha = 0.55;
      ctx.lineWidth = wallStyle.width + 4;
      ctx.strokeStyle = COLORS.rx || COLORS.los;
      ctx.stroke();
      ctx.restore();
      ctx.globalAlpha = 1.0;
    }
    ctx.lineWidth = wallStyle.width;
    ctx.setLineDash(wallStyle.dash);
    ctx.strokeStyle = COLORS.wallStroke;
    ctx.stroke();
    ctx.setLineDash([]);

    const txLoss = Number(wall.transmission_loss_db);
    const reflLoss = Number(wall.reflection_loss_db ?? wall.loss_db ?? wall.attenuation_db);
    const material = wall.material ? `${wall.material} ` : "";
    let lossText = "";
    if (Number.isFinite(txLoss) && txLoss > 0) {
      lossText = Number.isFinite(reflLoss)
        ? `${fmtDb(txLoss)} dB tx / ${fmtDb(reflLoss)} dB refl · `
        : `${fmtDb(txLoss)} dB tx · `;
    } else if (Number.isFinite(reflLoss)) {
      lossText = `${fmtDb(reflLoss)} dB refl · `;
    }
    const zText = `z ${formatNumber(meanZ(wall.vertices))} m`;
    const labelText = this.benchMode ? `Wall · ${wall.material || wall.id} · ${zText}` : `${material}${lossText}${zText}`;

    ctx.font = "500 11px ui-monospace, SFMono-Regular, monospace";
    const textWidth = ctx.measureText(labelText).width;
    const [anchorX, anchorY] = vertices[0];
    // Keep the badge inside the canvas: clamp its left edge so
    // [x, x + textW] stays within [pad, canvasW - pad]. If the single-line
    // label is wider than the canvas, split it into two lines (material +
    // tx/refl losses, then height) so neither part is cut off — e.g. on a
    // 360px-wide canvas a long "concrete 45.2 dB tx / …" badge would
    // otherwise overflow past the right edge.
    const pad = 6;
    const canvasW = this.cssWidth || this.width || (this.canvas && (this.canvas.clientWidth || this.canvas.width / (window.devicePixelRatio || 1))) || 0;
    const line1 = `${material}${lossText}`.trimEnd();
    const line2 = zText;
    const twoLine = canvasW > 0 && textWidth > Math.max(0, canvasW - pad * 2);
    let badgeWidth = textWidth;
    let badgeHeight = 12;
    if (twoLine) {
      badgeWidth = Math.max(ctx.measureText(line1).width, ctx.measureText(line2).width);
      badgeHeight = 24;
    }
    const rawX = anchorX + 4;
    const clampedX = canvasW > 0 ? Math.max(pad, Math.min(rawX, Math.max(pad, canvasW - badgeWidth - pad))) : rawX;
    const [lx, ly] = placeLabelCoords(this.placedLabels || [], clampedX, anchorY - 6, badgeWidth, badgeHeight);

    ctx.shadowBlur = 0;
    ctx.fillStyle = COLORS.backdrop;
    ctx.fillRect(lx - 3, ly - 10, badgeWidth + 6, twoLine ? 25 : 13);
    ctx.fillStyle = COLORS.text;
    ctx.textAlign = "left";
    if (twoLine) {
      ctx.fillText(line1, lx, ly);
      ctx.fillStyle = COLORS.muted;
      ctx.fillText(line2, lx, ly + 12);
    } else {
      ctx.fillText(labelText, lx, ly);
    }
    ctx.restore();
  },

  drawPaths(ctx, paths, project) {
    annotateStatisticalPaths(paths).forEach(({ path, statIndex, statTotal }, index) =>
      this.drawPath(ctx, path, project, statIndex, statTotal, index)
    );
  },

  drawPath(ctx, path, project, statIndex = -1, statTotal = 0, pathIndex = -1) {
    const points = (path.points || []).map(project);
    if (points.length < 2) return;

    const isReflection = path.kind === "reflection";
    const isDiffraction = path.kind === "diffraction";
    const isTransmission = path.kind === "transmission";
    const isStatistical = path.kind === "statistical";

    ctx.save();
    ctx.lineCap = "round";
    ctx.lineJoin = "round";
    ctx.beginPath();

    if (isStatistical && statTotal > 1) {
      const [ax, ay] = points[0];
      const [bx, by] = points[points.length - 1];
      const dx = bx - ax;
      const dy = by - ay;
      const len = Math.max(Math.hypot(dx, dy), 1);
      const nx = -dy / len;
      const ny = dx / len;
      const spread = (statIndex - (statTotal - 1) / 2) * Math.min(24, Math.max(10, len * 0.08));
      ctx.moveTo(ax, ay);
      ctx.quadraticCurveTo((ax + bx) / 2 + nx * spread, (ay + by) / 2 + ny * spread, bx, by);
    } else {
      ctx.moveTo(points[0][0], points[0][1]);
      points.slice(1).forEach(([x, y]) => ctx.lineTo(x, y));
    }

    if (isReflection) {
      ctx.setLineDash([5, 4]);
      ctx.strokeStyle = COLORS.reflection;
      ctx.lineWidth = 1.4;
      ctx.globalAlpha = 0.85;
    } else if (isDiffraction) {
      ctx.setLineDash([8, 3]);
      ctx.strokeStyle = COLORS.diffraction;
      ctx.lineWidth = 1.4;
      ctx.globalAlpha = 0.85;
    } else if (isTransmission) {
      ctx.setLineDash([2, 3]);
      ctx.strokeStyle = COLORS.transmission;
      ctx.lineWidth = 1.6;
      ctx.globalAlpha = 0.9;
    } else if (isStatistical) {
      ctx.setLineDash([4, 3]);
      ctx.strokeStyle = COLORS.statistical;
      ctx.lineWidth = statIndex === 0 ? 2.0 : 1.3;
      ctx.globalAlpha = statIndex === 0 ? 0.95 : 0.65;
    } else {
      ctx.setLineDash([]);
      ctx.strokeStyle = COLORS.los;
      ctx.lineWidth = 1.8;
      ctx.globalAlpha = 0.95;
    }

    if (this.highlightedRayIdx !== null && this.highlightedRayIdx !== undefined) {
      if (pathIndex === this.highlightedRayIdx) {
        ctx.globalAlpha = 1.0;
        ctx.lineWidth += 1.5;
      } else {
        ctx.globalAlpha = 0.18;
      }
    }

    ctx.stroke();
    ctx.globalAlpha = 1.0;
    ctx.restore();
  },

  drawWalkTrail(ctx, transform) {
    const setWalkTrail2dCount = (count) => {
      try {
        if (
          typeof document !== "undefined" &&
          document.documentElement &&
          document.documentElement.dataset
        ) {
          document.documentElement.dataset.chronosWalkTrail2dCount = String(count);
        }
      } catch (_error) {}
    };

    const view = transform || this.view;
    const project = (view && view.project) || (transform && typeof transform === "function" ? transform : null);
    if (!project) {
      setWalkTrail2dCount(0);
      return;
    }

    const finiteNumber = (value) => {
      if (value == null) return null;
      const number = Number(value);
      return Number.isFinite(number) ? number : null;
    };

    const pointFor = (sample) => {
      if (!sample) return null;
      if (Array.isArray(sample.pos) && sample.pos.length >= 2) return sample.pos;
      if (sample.rx_x != null || sample.rx_y != null) return [sample.rx_x, sample.rx_y];
      if (sample.x != null || sample.y != null) return [sample.x, sample.y];
      return null;
    };

    const samples = Array.isArray(this.walkSamples) ? this.walkSamples : [];
    const validSamples = [];
    samples.forEach((sample) => {
      if (!sample || sample.has_pos === false) return;
      const world = pointFor(sample);
      if (!world) return;
      const x = finiteNumber(world[0]);
      const y = finiteNumber(world[1]);
      if (x === null || y === null) return;
      validSamples.push({ sample, x, y });
    });
    if (validSamples.length === 0) {
      setWalkTrail2dCount(0);
      return;
    }

    // Unit-aware range over finite sample.rssi in validSamples,
    // used to normalize physical (dB) and normalized (lin) RSSI.
    let rssiMin = null;
    let rssiMax = null;
    validSamples.forEach(({ sample }) => {
      if (!Number.isFinite(sample.rssi)) return;
      const value = sample.rssi;
      if (rssiMin === null || value < rssiMin) rssiMin = value;
      if (rssiMax === null || value > rssiMax) rssiMax = value;
    });

    const qualityFor = (sample) => {
      if (!sample) return { tier: "neutral", score: 0.5 };
      if (this.walkMetric === "snr") {
        if (!Number.isFinite(sample.snr_db)) return { tier: "neutral", score: 0.5 };
        const tier = sample.snr_db >= 20 ? "good" : sample.snr_db >= 10 ? "warn" : "bad";
        return { tier, score: clamp((sample.snr_db - 3) / 19, 0, 1) };
      }
      const raw = Number.isFinite(sample.rssi) ? sample.rssi : Number.isFinite(sample.rssi_dbm) ? sample.rssi_dbm : null;
      if (raw === null) return { tier: "neutral", score: 0.5 };
      if (sample.rssi_unit === "dBm") {
        const tier = raw >= -65 ? "good" : raw >= -78 ? "warn" : "bad";
        return { tier, score: clamp((raw + 85) / 25, 0, 1) };
      }
      if (sample.rssi_unit === "dB") {
        let score;
        if (rssiMin !== null && rssiMax !== null && rssiMax - rssiMin >= 1e-6) {
          const span = Math.max(6, rssiMax - rssiMin);
          const mid = (rssiMin + rssiMax) / 2;
          score = clamp((raw - (mid - span / 2)) / span, 0, 1);
        } else {
          score = clamp((raw + 40) / 40, 0, 1);
        }
        const tier = score >= 0.66 ? "good" : score >= 0.33 ? "warn" : "bad";
        return { tier, score };
      }
      // "lin" / normalized fallback for any other unit.
      let score;
      if (rssiMin !== null && rssiMax !== null && rssiMax - rssiMin >= 1e-9) {
        score = clamp((raw - rssiMin) / (rssiMax - rssiMin), 0, 1);
      } else {
        score = 0.5;
      }
      const tier = score >= 0.66 ? "good" : score >= 0.33 ? "warn" : "bad";
      return { tier, score };
    };

    // Group consecutive samples by recording segment so thinning never
    // merges across a pause/resume and no connecting line is drawn.
    const segmentGroups = [];
    validSamples.forEach((entry) => {
      const segment = entry.sample.segment === undefined ? 0 : entry.sample.segment;
      const last = segmentGroups[segmentGroups.length - 1];
      if (last && last.segment === segment) last.entries.push(entry);
      else segmentGroups.push({ segment, entries: [entry] });
    });

    // Thinning: if total valid points exceed the budget, keep each
    // segment's first/last points and, for the interior, bucket points
    // proportionally and keep the worst-quality (lowest score) sample
    // in each bucket so brief fades/outages survive.
    const pickedBySegment = [];
    const totalValid = validSamples.length;
    if (totalValid <= WALK_TRAIL_MAX_POINTS) {
      segmentGroups.forEach(({ entries }) => pickedBySegment.push(entries.slice()));
    } else {
      const budget = WALK_TRAIL_MAX_POINTS;
      // Proportional allocation: floor(budget * len / total), clamped to
      // [min(2, len), len] so endpoints are preserved.
      const perSegment = segmentGroups.map(({ entries }) => {
        const len = entries.length;
        if (len <= 2) return len;
        return Math.min(len, Math.max(2, Math.floor((budget * len) / totalValid)));
      });
      const idealSegment = segmentGroups.map(({ entries }) => {
        const len = entries.length;
        if (len <= 2) return len;
        return (budget * len) / totalValid;
      });
      const totalKeptTarget = () =>
        perSegment.reduce((sum, n, i) => sum + Math.min(n, segmentGroups[i].entries.length), 0);
      // Adjust down if proportional rounding overshoots budget: trim from
      // the segment most over its proportional share that still has >2.
      let guard = 0;
      while (totalKeptTarget() > budget && guard < 10000) {
        guard += 1;
        let largest = -1;
        let largestExcess = -Infinity;
        for (let i = 0; i < perSegment.length; i += 1) {
          if (perSegment[i] > 2) {
            const excess = perSegment[i] - idealSegment[i];
            if (largest < 0 || excess > largestExcess) {
              largest = i;
              largestExcess = excess;
            }
          }
        }
        if (largest < 0) break;
        perSegment[largest] -= 1;
      }
      // Adjust up while under budget: give to segment with largest deficit
      // relative to its proportional share that still has room.
      guard = 0;
      while (totalKeptTarget() < budget && guard < 10000) {
        guard += 1;
        let best = -1;
        let bestDeficit = -Infinity;
        for (let i = 0; i < perSegment.length; i += 1) {
          if (perSegment[i] < segmentGroups[i].entries.length) {
            const deficit = idealSegment[i] - perSegment[i];
            if (best < 0 || deficit > bestDeficit) {
              best = i;
              bestDeficit = deficit;
            }
          }
        }
        if (best < 0) break;
        perSegment[best] += 1;
      }
      segmentGroups.forEach(({ entries }, segmentIndex) => {
        if (entries.length === 0) {
          pickedBySegment.push([]);
          return;
        }
        if (entries.length === 1) {
          pickedBySegment.push([entries[0]]);
          return;
        }
        if (entries.length === 2) {
          pickedBySegment.push([entries[0], entries[1]]);
          return;
        }
        const keep = Math.min(perSegment[segmentIndex] || 2, entries.length);
        if (keep <= 2) {
          pickedBySegment.push([entries[0], entries[entries.length - 1]]);
          return;
        }
        const interior = entries.slice(1, -1);
        const bucketCount = keep - 2;
        const segmentPicked = [entries[0]];
        // Bucket interior into bucketCount contiguous buckets using
        // floor boundaries so every interior point is covered once.
        for (let b = 0; b < bucketCount; b += 1) {
          const start = Math.floor((b * interior.length) / bucketCount);
          const end = Math.floor(((b + 1) * interior.length) / bucketCount);
          if (end <= start) continue;
          let worst = interior[start];
          let worstScore = qualityFor(worst.sample).score;
          for (let j = start + 1; j < end; j += 1) {
            const score = qualityFor(interior[j].sample).score;
            if (score < worstScore) {
              worst = interior[j];
              worstScore = score;
            }
          }
          segmentPicked.push(worst);
        }
        segmentPicked.push(entries[entries.length - 1]);
        pickedBySegment.push(segmentPicked);
      });
    }

    const pointsBySegment = pickedBySegment.map((entries) =>
      entries.map((entry) => {
        const [px, py] = project([entry.x, entry.y]);
        const segment = entry.sample.segment === undefined ? 0 : entry.sample.segment;
        const { tier } = qualityFor(entry.sample);
        return { px, py, segment, tier, x: entry.x, y: entry.y };
      })
    );
    let totalDrawnPoints = 0;
    pointsBySegment.forEach((points) => {
      totalDrawnPoints += points.length;
    });
    if (totalDrawnPoints === 0) {
      setWalkTrail2dCount(0);
      return;
    }

    ctx.save();
    ctx.lineCap = "round";
    ctx.lineJoin = "round";
    ctx.lineWidth = 2;

    // Draw connecting line segments within each segment only.
    pointsBySegment.forEach((points) => {
      for (let i = 1; i < points.length; i += 1) {
        const a = points[i - 1];
        const b = points[i];
        ctx.strokeStyle = WALK_TRAIL_COLORS[b.tier] || COLORS.muted;
        ctx.beginPath();
        ctx.moveTo(a.px, a.py);
        ctx.lineTo(b.px, b.py);
        ctx.stroke();
      }
    });

    pointsBySegment.forEach((points) => {
      points.forEach((point) => {
        ctx.beginPath();
        ctx.arc(point.px, point.py, 3, 0, Math.PI * 2);
        ctx.fillStyle = WALK_TRAIL_COLORS[point.tier] || COLORS.muted;
        ctx.fill();
        ctx.lineWidth = 1;
        ctx.strokeStyle = COLORS.background;
        ctx.stroke();
      });
    });

    ctx.restore();
    try {
      document.documentElement.dataset.chronosWalkTrail2dCount = String(totalDrawnPoints);
    } catch (_error) {}
  },

  drawNodes(ctx, nodes, project) {
    nodes.forEach((node) => this.drawNode(ctx, node, project));
  },

  drawNode(ctx, node, project) {
    if (!node.pos) return;
    const [x, y] = project(node.pos);
    const z = Number(node.pos[2]) || 0;
    const base = node.type === "tx" ? COLORS.tx : node.type === "rx" ? COLORS.rx : COLORS.text;
    const color = heightColor(base, z);
    const radius = nodeRadius(z);

    ctx.save();
    ctx.beginPath();
    ctx.arc(x, y, radius + 3, 0, Math.PI * 2);
    ctx.fillStyle = `${base}22`;
    ctx.fill();

    ctx.beginPath();
    ctx.arc(x, y, radius, 0, Math.PI * 2);
    ctx.fillStyle = color;
    ctx.fill();
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = COLORS.background;
    ctx.stroke();

    ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
    ctx.textAlign = "left";
    ctx.textBaseline = "middle";
    const zLabel = `z ${formatNumber(z)} m`;
    const caption = this.benchMode ? `${node.type.toUpperCase()} · ${node.id}` : node.id;
    if (this.benchMode) ctx.font = "650 13px ui-monospace, SFMono-Regular, monospace";
    const labelWidth = Math.max(ctx.measureText(caption).width, ctx.measureText(zLabel).width);
    const [lx, ly] = placeLabelCoords(
      this.placedLabels || [],
      x + radius + 7,
      y + 6,
      labelWidth,
      24
    );
    if (this.benchMode) {
      ctx.fillStyle = COLORS.overlayBackdrop;
      ctx.fillRect(lx - 4, ly - 14, labelWidth + 8, 27);
    }
    ctx.fillStyle = COLORS.text;
    ctx.fillText(caption, lx, ly - 6);
    ctx.fillStyle = COLORS.muted;
    ctx.font = "500 11px ui-monospace, SFMono-Regular, monospace";
    ctx.fillText(zLabel, lx, ly + 6);
    ctx.restore();
  },

  drawIsoScene(ctx, { nodes, walls, paths }, project) {
    const items = [];

    walls.forEach((wall, index) => {
      items.push({
        kind: "wall",
        id: String(wall.id ?? ""),
        index,
        depth: centroidDepth(wall.vertices),
        element: wall
      });
    });

    annotateStatisticalPaths(paths).forEach(({ path, statIndex, statTotal }, index) => {
      items.push({
        kind: "path",
        id: String(path.kind ?? "path"),
        index,
        pathIndex: index,
        depth: centroidDepth(path.points),
        element: path,
        statIndex,
        statTotal
      });
    });

    nodes.forEach((node, index) => {
      if (!node.pos) return;
      items.push({
        kind: "node",
        id: String(node.id ?? ""),
        index,
        depth: centroidDepth([node.pos]),
        element: node
      });
    });

    items.sort(compareIsoItems);

    items.forEach((item) => {
      if (item.kind === "wall") this.drawWall(ctx, item.element, project);
      else if (item.kind === "path")
        this.drawPath(ctx, item.element, project, item.statIndex, item.statTotal, item.pathIndex);
      else this.drawNode(ctx, item.element, project);
    });
  },

  drawHover(ctx, view) {
    const hit = this.hover;
    const frame = this.frame;
    if (!hit || !frame) return;

    ctx.save();
    ctx.strokeStyle = COLORS.hoverStroke;
    ctx.lineWidth = 1.5;
    ctx.setLineDash([4, 3]);

    if (hit.kind === "node") {
      const node = (frame.nodes || []).find((item) => item.id === hit.id);
      if (node && node.pos) {
        const [x, y] = view.project(node.pos);
        ctx.beginPath();
        ctx.arc(x, y, nodeRadius(Number(node.pos[2]) || 0) + 6, 0, Math.PI * 2);
        ctx.stroke();
      }
    } else if (hit.kind === "wall_vertex") {
      const wall = (frame.walls || []).find((item) => item.id === hit.id);
      const vertex = wall && wall.vertices ? wall.vertices[hit.index] : null;
      if (vertex) {
        const [x, y] = view.project(vertex);
        ctx.beginPath();
        ctx.arc(x, y, 9, 0, Math.PI * 2);
        ctx.stroke();
      }
    } else if (hit.kind === "wall") {
      const wall = (frame.walls || []).find((item) => item.id === hit.id);
      const points = wall ? (wall.vertices || []).map(view.project) : [];
      if (points.length > 1) {
        ctx.beginPath();
        ctx.moveTo(points[0][0], points[0][1]);
        points.slice(1).forEach(([x, y]) => ctx.lineTo(x, y));
        ctx.closePath();
        ctx.stroke();
      }
    } else if (hit.kind === "path") {
      this.drawPathHover(ctx, view, hit);
    }

    ctx.restore();
  },

  drawPathHover(ctx, view, hit) {
    const frame = this.frame;
    const path = (frame.paths || [])[hit.index];
    if (!path || !Array.isArray(path.points) || path.points.length < 2) return;

    const points = path.points.map(view.project);

    // Rebuild the fanned curve for statistical TDL paths so the highlight
    // follows the drawn line, matching hitTest's closest-point search.
    const annotated = annotateStatisticalPaths(frame.paths || []);
    const { statIndex, statTotal } = annotated[hit.index] || { statIndex: -1, statTotal: 0 };

    ctx.save();
    ctx.lineCap = "round";
    ctx.lineJoin = "round";
    ctx.beginPath();
    if (path.kind === "statistical" && statTotal > 1) {
      const [ax, ay] = points[0];
      const [bx, by] = points[points.length - 1];
      const dx = bx - ax;
      const dy = by - ay;
      const len = Math.max(Math.hypot(dx, dy), 1);
      const nx = -dy / len;
      const ny = dx / len;
      const spread = (statIndex - (statTotal - 1) / 2) * Math.min(24, Math.max(10, len * 0.08));
      ctx.moveTo(ax, ay);
      ctx.quadraticCurveTo((ax + bx) / 2 + nx * spread, (ay + by) / 2 + ny * spread, bx, by);
    } else {
      ctx.moveTo(points[0][0], points[0][1]);
      points.slice(1).forEach(([x, y]) => ctx.lineTo(x, y));
    }
    ctx.setLineDash([]);
    ctx.strokeStyle = pathHexColor(path.kind);
    ctx.lineWidth = 4.5;
    ctx.globalAlpha = 0.95;
    ctx.stroke();
    ctx.setLineDash([5, 4]);
    ctx.strokeStyle = COLORS.white;
    ctx.lineWidth = 1.6;
    ctx.globalAlpha = 0.95;
    ctx.stroke();
    ctx.restore();

    // Readout anchored at the closest path point to the pointer (falling back
    // to the first midpoint), offset into free space and clamped on-canvas.
    const anchor =
      hit.point ||
      closestPointOnPath(
        points[0][0],
        points[0][1],
        points,
        path,
        statIndex,
        statTotal
      );
    const [ax, ay] = anchor ? anchor.point || anchor : points[0];
    const lines = pathHoverLines(path);
    const canvasW = this.width || this.canvas.clientWidth || 0;
    const canvasH = this.height || this.canvas.clientHeight || 0;

    ctx.save();
    ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
    const textW = Math.max(...lines.map((line) => ctx.measureText(line).width));
    const lineH = 15;
    const padX = 8;
    const padY = 6;
    const boxW = textW + padX * 2;
    const boxH = lines.length * lineH + padY * 2 - 4;

    let bx = ax + 14;
    let by = ay - boxH - 10;
    if (bx + boxW > canvasW - 4) bx = ax - boxW - 14;
    if (by < 4) by = ay + 14;
    bx = clamp(bx, 4, Math.max(4, canvasW - boxW - 4));
    by = clamp(by, 4, Math.max(4, canvasH - boxH - 4));

    ctx.fillStyle = COLORS.backdropStrong;
    ctx.strokeStyle = pathHexColor(path.kind);
    ctx.lineWidth = 1;
    ctx.fillRect(bx, by, boxW, boxH);
    ctx.strokeRect(bx, by, boxW, boxH);
    ctx.fillStyle = COLORS.text;
    ctx.textAlign = "left";
    ctx.textBaseline = "top";
    lines.forEach((line, i) => {
      ctx.fillText(line, bx + padX, by + padY + i * lineH);
    });
    ctx.restore();
  },

  drawDrawWallPreview(ctx, view) {
    const preview = this.drawWallPreview;
    if (!preview || !preview.p1 || !preview.p2) return;
    const [x1, y1] = view.project([preview.p1[0], preview.p1[1]]);
    const [x2, y2] = view.project([preview.p2[0], preview.p2[1]]);
    const dx = preview.p2[0] - preview.p1[0];
    const dy = preview.p2[1] - preview.p1[1];
    const length = Math.hypot(dx, dy);
    const deg = length === 0 ? 0 : Math.round((((Math.atan2(dy, dx) * 180) / Math.PI) % 180 + 180) % 180);
    const matEntry = DRAW_WALL_MATERIALS.find(([v]) => v === this.drawWallMaterial);
    const matLabel = matEntry ? matEntry[1] : this.drawWallMaterial;
    const label = `${length.toFixed(2)} m · ${deg}° · ${matLabel}${preview.snapped45 ? " · 45° snap" : ""}`;
    ctx.save();
    ctx.strokeStyle = COLORS.los;
    ctx.lineWidth = 2.5;
    ctx.setLineDash([6, 4]);
    ctx.lineCap = "round";
    ctx.beginPath();
    ctx.moveTo(x1, y1);
    ctx.lineTo(x2, y2);
    ctx.stroke();
    ctx.setLineDash([]);
    [ [x1, y1], [x2, y2] ].forEach(([px, py]) => {
      ctx.beginPath();
      ctx.arc(px, py, 3.5, 0, Math.PI * 2);
      ctx.fillStyle = COLORS.los;
      ctx.fill();
    });
    ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    const width = ctx.measureText(label).width;
    const midX = (x1 + x2) / 2;
    const midY = (y1 + y2) / 2;
    ctx.fillStyle = COLORS.backdropStrong;
    ctx.strokeStyle = COLORS.badgeStroke;
    ctx.lineWidth = 1;
    ctx.fillRect(midX - width / 2 - 6, midY - 19, width + 12, 18);
    ctx.strokeRect(midX - width / 2 - 6, midY - 19, width + 12, 18);
    ctx.fillStyle = COLORS.badgeText;
    ctx.fillText(label, midX, midY - 9);
    ctx.restore();
  },

  drawDragCue(ctx) {
    const pointer = this.dragPointer;
    const preview = this.drag && this.drag.preview;
    if (!pointer || !preview) return;
    const [px, py] = pointer;

    let world = null;
    if (preview.kind === "node") {
      world = preview.pos;
    } else if (preview.kind === "wall_vertex") {
      world = preview.vertices[preview.index];
    } else if (preview.vertices && preview.vertices.length) {
      const count = preview.vertices.length;
      world = [
        preview.vertices.reduce((sum, vertex) => sum + vertex[0], 0) / count,
        preview.vertices.reduce((sum, vertex) => sum + vertex[1], 0) / count
      ];
    }

    ctx.save();
    ctx.strokeStyle = COLORS.dragStroke;
    ctx.lineWidth = 1;
    ctx.setLineDash([3, 3]);
    ctx.beginPath();
    ctx.moveTo(px - 10, py);
    ctx.lineTo(px + 10, py);
    ctx.moveTo(px, py - 10);
    ctx.lineTo(px, py + 10);
    ctx.stroke();
    ctx.setLineDash([]);

    if (world) {
      const label = `${formatNumber(world[0])}, ${formatNumber(world[1])} m`;
      ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
      const width = ctx.measureText(label).width;
      const lx = px + 14;
      const ly = py - 14;
      ctx.fillStyle = COLORS.backdropMid;
      ctx.fillRect(lx - 4, ly - 10, width + 8, 14);
      ctx.fillStyle = COLORS.text;
      ctx.fillText(label, lx, ly);
    }
    ctx.restore();
  },

  drawScaleBar(ctx, { w, h, scale, minX, minY, maxX, maxY, isometric }) {
    const step = niceStep(Math.max(maxX - minX, maxY - minY), scale, 64);
    const length = (isometric ? step * Math.SQRT2 : step) * scale;
    const x = 18;
    const y = h - 20;

    ctx.save();
    ctx.strokeStyle = COLORS.text;
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(x, y);
    ctx.lineTo(x + length, y);
    ctx.moveTo(x, y - 4);
    ctx.lineTo(x, y + 4);
    ctx.moveTo(x + length, y - 4);
    ctx.lineTo(x + length, y + 4);
    ctx.stroke();

    ctx.fillStyle = COLORS.text;
    ctx.font = "500 11px ui-monospace, SFMono-Regular, monospace";
    ctx.textAlign = "left";
    ctx.textBaseline = "bottom";
    ctx.fillText(`${formatNumber(step)} m`, x, y - 7);
    ctx.restore();
  },

  pointerPos(event) {
    const rect = this.canvas.getBoundingClientRect();
    return [event.clientX - rect.left, event.clientY - rect.top];
  },

  clampDrawPoint(pt) {
    if (!this.view || !this.view.bounds || !Array.isArray(pt)) return pt;
    const bounds = this.view.bounds;
    return [
      clamp(pt[0], bounds.min[0] - DRAG_BOUNDS_MARGIN, bounds.max[0] + DRAG_BOUNDS_MARGIN),
      clamp(pt[1], bounds.min[1] - DRAG_BOUNDS_MARGIN, bounds.max[1] + DRAG_BOUNDS_MARGIN)
    ];
  },

  snapWall45(p1, raw, active) {
    if (!active) return this.clampDrawPoint(raw);
    const dx = raw[0] - p1[0];
    const dy = raw[1] - p1[1];
    const len = Math.hypot(dx, dy);
    if (len < 1e-6) return this.clampDrawPoint(p1);
    const step = Math.PI / 4;
    const a = Math.round(Math.atan2(dy, dx) / step) * step;
    const ux = Math.cos(a);
    const uy = Math.sin(a);
    let maxLen = len;
    if (this.view && this.view.bounds) {
      const b = this.view.bounds;
      const minX = b.min[0] - DRAG_BOUNDS_MARGIN;
      const maxX = b.max[0] + DRAG_BOUNDS_MARGIN;
      const minY = b.min[1] - DRAG_BOUNDS_MARGIN;
      const maxY = b.max[1] + DRAG_BOUNDS_MARGIN;
      if (ux > 1e-9) maxLen = Math.min(maxLen, (maxX - p1[0]) / ux);
      else if (ux < -1e-9) maxLen = Math.min(maxLen, (minX - p1[0]) / ux);
      if (uy > 1e-9) maxLen = Math.min(maxLen, (maxY - p1[1]) / uy);
      else if (uy < -1e-9) maxLen = Math.min(maxLen, (minY - p1[1]) / uy);
      maxLen = Math.max(0, maxLen);
    }
    return [p1[0] + maxLen * ux, p1[1] + maxLen * uy];
  },

  hitTest(px, py) {
    const view = this.view;
    const frame = this.frame;
    if (!view || !frame) return null;
    const radius2 = HIT_RADIUS_PX * HIT_RADIUS_PX;

    let best = null;
    let bestD2 = radius2;
    (frame.nodes || []).forEach((node) => {
      if (!node.pos) return;
      const [x, y] = view.project(node.pos);
      const d2 = dist2(px, py, x, y);
      if (d2 <= bestD2) {
        bestD2 = d2;
        best = { kind: "node", id: node.id };
      }
    });
    if (best) return best;

    best = null;
    bestD2 = radius2;
    (frame.walls || []).forEach((wall) => {
      (wall.vertices || []).forEach((vertex, index) => {
        const [x, y] = view.project(vertex);
        const d2 = dist2(px, py, x, y);
        if (d2 <= bestD2) {
          bestD2 = d2;
          best = { kind: "wall_vertex", id: wall.id, index };
        }
      });
    });
    if (best) return best;

    let bestDistance = HIT_RADIUS_PX;
    (frame.walls || []).forEach((wall) => {
      const points = (wall.vertices || []).map(view.project);
      if (points.length < 2) return;
      for (let i = 0; i < points.length; i += 1) {
        const a = points[i];
        const b = points[(i + 1) % points.length];
        const distance = pointSegmentDistance(px, py, a[0], a[1], b[0], b[1]);
        if (distance <= bestDistance) {
          bestDistance = distance;
          best = { kind: "wall", id: wall.id };
        }
      }
    });
    if (best) return best;

    // Paths last: inspection-only hover. Node/wall (draggable) targets above
    // always win, and onPointerDown ignores path hits, so this never starts
    // a drag or captures the pointer.
    best = null;
    bestDistance = HIT_RADIUS_PX;
    const annotated = annotateStatisticalPaths(frame.paths || []);
    annotated.forEach(({ path, statIndex, statTotal }, index) => {
      if (!path || !Array.isArray(path.points) || path.points.length < 2) return;
      const screenPoints = path.points.map(view.project);
      const closest = closestPointOnPath(px, py, screenPoints, path, statIndex, statTotal);
      if (closest && closest.distance <= bestDistance) {
        bestDistance = closest.distance;
        best = { kind: "path", index, point: closest.point };
      }
    });
    return best;
  },

  onPointerDown(event) {
    if (this.drawWallMode) {
      const isMouse = event.pointerType === "mouse";
      const isTouch = event.pointerType === "touch";
      const isPen = event.pointerType === "pen";
      if (event.isPrimary === false) return;
      if (isMouse && event.button !== 0) return;
      if (!isMouse && !isTouch && !isPen) return;
      if (!this.frame || !this.view || this.drag) return;
      const [px, py] = this.pointerPos(event);
      const [wx, wy] = this.view.unproject(px, py);
      const p1 = this.clampDrawPoint([wx, wy]);
      this.drawWallPreview = { p1, p2: [...p1], snapped45: false, lastRaw: [wx, wy] };
      this.drawWallPointerId = event.pointerId;
      try {
        this.canvas.setPointerCapture(event.pointerId);
      } catch (_error) {}
      this.canvas.style.cursor = "crosshair";
      this.scheduleDraw();
      event.preventDefault();
      return;
    }
    if (event.pointerType !== "mouse" || event.button !== 0) return;
    if (!this.frame || !this.view || this.drag) return;
    const [px, py] = this.pointerPos(event);
    const target = this.hitTest(px, py);
    // Path hover is inspection-only: never start a drag (or capture) from it.
    if (!target || target.kind === "path") return;

    const [wx, wy] = this.view.unproject(px, py);
    const drag = { target, preview: null, pointerId: event.pointerId };

    if (target.kind === "node") {
      const node = (this.frame.nodes || []).find((n) => n.id === target.id);
      if (!node || !node.pos) return;
      drag.offset = [node.pos[0] - wx, node.pos[1] - wy];
    } else {
      const wall = (this.frame.walls || []).find((w) => w.id === target.id);
      if (!wall || !wall.vertices || wall.vertices.length < 2) return;
      drag.wall = wall;
      if (target.kind === "wall_vertex") {
        const vertex = wall.vertices[target.index];
        drag.offset = [vertex[0] - wx, vertex[1] - wy];
      } else {
        drag.startWorld = [wx, wy];
        drag.startXY = wall.vertices.map((v) => [v[0], v[1]]);
      }
    }

    this.drag = drag;
    this.drag.startPointer = [px, py];
    this.dragPointer = [px, py];
    try {
      this.canvas.setPointerCapture(event.pointerId);
    } catch (_error) {
      // Synthetic pointers may not hold capture.
    }
    this.canvas.style.cursor = "grabbing";
    event.preventDefault();
  },

  onPointerMove(event) {
    const [px, py] = this.pointerPos(event);

    if (this.drawWallMode && this.drawWallPreview) {
      if (event.pointerId !== this.drawWallPointerId) return;
      if (!this.view) return;
      const [wx, wy] = this.view.unproject(px, py);
      const raw = [wx, wy];
      this.drawWallPreview.lastRaw = raw;
      const snapActive = Boolean(event.shiftKey);
      this.drawWallPreview.p2 = this.snapWall45(this.drawWallPreview.p1, raw, snapActive);
      this.drawWallPreview.snapped45 =
        snapActive &&
        Math.hypot(wx - this.drawWallPreview.p1[0], wy - this.drawWallPreview.p1[1]) >= 1e-6;
      this.scheduleDraw();
      return;
    }

    if (!this.drag) {
      if (this.canvas && event.pointerType === "mouse") {
        this.floorProbePointer = [px, py];
        this.updateFloorProbe(px, py);
        if (this.drawWallMode) {
          this.canvas.style.cursor = "crosshair";
          return;
        }
        const hit = this.hitTest(px, py);
        const key = hit
          ? hit.kind === "path"
            ? `path:${hit.index}`
            : `${hit.kind}:${hit.id}:${hit.index ?? ""}`
          : "";
        // Paths are not draggable, so they keep the default cursor.
        this.canvas.style.cursor = hit && hit.kind !== "path" ? "grab" : "";
        if (key !== this.hoverKey) {
          const hadPathHover = this.hoverKey.startsWith("path:");
          this.hoverKey = key;
          this.hover = hit;
          if (typeof window !== "undefined" && window.dispatchEvent) {
            if (hit && hit.kind === "path") {
              window.dispatchEvent(
                new CustomEvent("chronos:path-hover", {
                  detail: { origin: "2d", key, index: hit.index }
                })
              );
            } else if (!hit || hadPathHover) {
              window.dispatchEvent(
                new CustomEvent("chronos:path-hover", {
                  detail: { origin: "2d", key: null, index: null }
                })
              );
            }
          }
          this.scheduleDraw();
        }
      }
      return;
    }

    if (event.pointerId !== this.drag.pointerId) return;
    this.dragPointer = [px, py];
    const view = this.view;
    if (!view) return;
    const [wx, wy] = view.unproject(px, py);
    const { target } = this.drag;
    const bounds = view.bounds;
    const snap = this.snap && view.gridStep > 0 ? view.gridStep : null;
    let preview = null;

    if (target.kind === "node") {
      let x = wx + this.drag.offset[0];
      let y = wy + this.drag.offset[1];
      if (snap) {
        x = snapValue(x, snap);
        y = snapValue(y, snap);
      }
      preview = {
        kind: "node",
        id: target.id,
        pos: [
          clamp(x, bounds.min[0] - DRAG_BOUNDS_MARGIN, bounds.max[0] + DRAG_BOUNDS_MARGIN),
          clamp(y, bounds.min[1] - DRAG_BOUNDS_MARGIN, bounds.max[1] + DRAG_BOUNDS_MARGIN)
        ]
      };
    } else if (target.kind === "wall_vertex") {
      let x = wx + this.drag.offset[0];
      let y = wy + this.drag.offset[1];
      if (snap) {
        x = snapValue(x, snap);
        y = snapValue(y, snap);
      }
      x = clamp(x, bounds.min[0] - DRAG_BOUNDS_MARGIN, bounds.max[0] + DRAG_BOUNDS_MARGIN);
      y = clamp(y, bounds.min[1] - DRAG_BOUNDS_MARGIN, bounds.max[1] + DRAG_BOUNDS_MARGIN);
      [x, y] = guardWallVertex(x, y, this.drag.wall.vertices, target.index);
      preview = {
        kind: "wall_vertex",
        id: target.id,
        index: target.index,
        vertices: this.drag.wall.vertices.map((v, i) => (i === target.index ? [x, y, v[2]] : v))
      };
    } else {
      let dx = wx - this.drag.startWorld[0];
      let dy = wy - this.drag.startWorld[1];
      if (snap) {
        dx = snapValue(dx, snap);
        dy = snapValue(dy, snap);
      }
      const startXY = this.drag.startXY;
      dx = clampAxis(
        dx,
        Math.max(...startXY.map((v) => bounds.min[0] - DRAG_BOUNDS_MARGIN - v[0])),
        Math.min(...startXY.map((v) => bounds.max[0] + DRAG_BOUNDS_MARGIN - v[0]))
      );
      dy = clampAxis(
        dy,
        Math.max(...startXY.map((v) => bounds.min[1] - DRAG_BOUNDS_MARGIN - v[1])),
        Math.min(...startXY.map((v) => bounds.max[1] + DRAG_BOUNDS_MARGIN - v[1]))
      );
      preview = {
        kind: "wall",
        id: target.id,
        vertices: this.drag.wall.vertices.map((v, i) => [startXY[i][0] + dx, startXY[i][1] + dy, v[2]])
      };
    }

    this.drag.preview = preview;
    this.scheduleDraw();
  },

  onPointerUp(event) {
    if (this.drawWallMode && this.drawWallPreview) {
      if (event.pointerId !== this.drawWallPointerId) return;
      if (!(event.pointerType === "mouse" ? event.button === 0 : true)) return;
      const p1 = this.drawWallPreview.p1;
      let p2 = this.drawWallPreview.p2;
      if (this.view) {
        const [px, py] = this.pointerPos(event);
        const [wx, wy] = this.view.unproject(px, py);
        p2 = this.snapWall45(p1, [wx, wy], Boolean(event.shiftKey));
      }
      const distance = Math.hypot(p2[0] - p1[0], p2[1] - p1[1]);
      if (distance >= 0.25) {
        this.pushEvent("add_wall_at", { p1, p2, material: this.drawWallMaterial });
      } else if (typeof window !== "undefined" && window.dispatchEvent) {
        window.dispatchEvent(
          new CustomEvent("chronos:toast", {
            detail: { message: "Drag at least 0.25 m to place a wall" }
          })
        );
      }
      this.releasePointer(event.pointerId);
      this.exitDrawWallMode();
      return;
    }
    if (!this.drag || event.pointerId !== this.drag.pointerId || event.button !== 0) return;
    const [upX, upY] = this.pointerPos(event);
    const { preview } = this.drag;
    if (
      this.drag.target &&
      (this.drag.target.kind === "wall" || this.drag.target.kind === "wall_vertex") &&
      this.drag.startPointer
    ) {
      const movePx = Math.hypot(upX - this.drag.startPointer[0], upY - this.drag.startPointer[1]);
      if (movePx < 5 && typeof window !== "undefined" && window.dispatchEvent) {
        window.dispatchEvent(
          new CustomEvent("chronos:select-wall", {
            detail: { id: this.drag.target.id, source: "2d" }
          })
        );
      }
    }

    if (preview) {
      const payload =
        preview.kind === "node"
          ? { kind: "node", id: preview.id, pos: preview.pos }
          : preview.kind === "wall_vertex"
            ? {
                kind: "wall_vertex",
                id: preview.id,
                index: preview.index,
                pos: [preview.vertices[preview.index][0], preview.vertices[preview.index][1]]
              }
            : {
                kind: "wall",
                id: preview.id,
                vertices: preview.vertices.map((v) => [v[0], v[1]])
              };
      if (this.snap && this.view && this.view.gridStep > 0) {
        payload.grid_step = this.view.gridStep;
      }
      this.pushEvent("commit_geometry", payload);
    }

    this.endDrag(event.pointerId);
  },

  onPointerCancel(event) {
    if (this.drawWallPreview && event.pointerId === this.drawWallPointerId) {
      this.drawWallPreview = null;
      this.drawWallPointerId = null;
      this.scheduleDraw();
      return;
    }
    if (this.drag && event.pointerId === this.drag.pointerId) this.cancelDrag();
  },

  onLostPointerCapture(event) {
    if (this.drawWallPreview && event.pointerId === this.drawWallPointerId) {
      this.drawWallPreview = null;
      this.drawWallPointerId = null;
      this.scheduleDraw();
      return;
    }
    if (this.drag && event.pointerId === this.drag.pointerId) this.cancelDrag();
  },

  onWindowBlur() {
    this.floorProbePointer = null;
    if (this.drawWallPreview) {
      this.drawWallPreview = null;
      this.drawWallPointerId = null;
      this.scheduleDraw();
    }
    if (this.drag) this.cancelDrag();
  },

  onPointerLeave() {
    this.floorProbePointer = null;
    this.clearFloorProbe();
    if (!this.hover && this.hoverKey === "") return;
    const hadPathHover = this.hover && this.hover.kind === "path";
    this.hover = null;
    this.hoverKey = "";
    if (hadPathHover && typeof window !== "undefined" && window.dispatchEvent) {
      window.dispatchEvent(
        new CustomEvent("chronos:path-hover", {
          detail: { origin: "2d", key: null, index: null }
        })
      );
    }
    this.scheduleDraw();
  },

  refreshDrawWallPreviewFromShift(shiftKey) {
    if (!this.drawWallPreview || !this.drawWallPreview.lastRaw) return;
    const raw = this.drawWallPreview.lastRaw;
    const snapActive = Boolean(shiftKey);
    this.drawWallPreview.p2 = this.snapWall45(this.drawWallPreview.p1, raw, snapActive);
    this.drawWallPreview.snapped45 =
      snapActive &&
      Math.hypot(raw[0] - this.drawWallPreview.p1[0], raw[1] - this.drawWallPreview.p1[1]) >= 1e-6;
    this.scheduleDraw();
  },

  onKeyDown(event) {
    if (event.key === "Shift") {
      this.refreshDrawWallPreviewFromShift(true);
      return;
    }
    if (event.key !== "Escape") return;
    if (this.drawWallMode) {
      event.preventDefault();
      this.exitDrawWallMode();
      return;
    }
    if (this.benchMode && !this.drag && this.selectedWallId && this.el.contains(document.activeElement)) {
      event.preventDefault();
      window.dispatchEvent(new CustomEvent("chronos:select-wall", { detail: { id: null, source: "2d" } }));
      return;
    }
    if (!this.drag) return;
    event.preventDefault();
    this.cancelDrag();
  },

  onKeyUp(event) {
    if (event.key === "Shift") {
      this.refreshDrawWallPreviewFromShift(false);
    }
  },

  cancelDrag() {
    const pointerId = this.drag ? this.drag.pointerId : null;
    this.drag = null;
    this.dragPointer = null;
    this.releasePointer(pointerId);
    this.scheduleDraw();
  },

  endDrag(pointerId) {
    this.drag = null;
    this.dragPointer = null;
    this.releasePointer(pointerId);
    this.scheduleDraw();
  },

  releasePointer(pointerId) {
    if (!this.canvas) return;
    try {
      if (pointerId != null && this.canvas.hasPointerCapture(pointerId)) {
        this.canvas.releasePointerCapture(pointerId);
      }
    } catch (_error) {
      // Already released.
    }
    this.canvas.style.cursor = "";
  },

  destroyed() {
    if (this.onBaselineCovEvent && typeof window !== "undefined" && window.removeEventListener) {
      window.removeEventListener("chronos:baseline-cov", this.onBaselineCovEvent);
    }
    this.onBaselineCovEvent = null;
    if (this.onChronosHighlightRay && typeof window !== "undefined" && window.removeEventListener) {
      window.removeEventListener("chronos:highlight-ray", this.onChronosHighlightRay);
    }
    this.onChronosHighlightRay = null;
    if (this.onChronosSelectWall && typeof window !== "undefined" && window.removeEventListener) {
      window.removeEventListener("chronos:select-wall", this.onChronosSelectWall);
    }
    this.onChronosSelectWall = null;
    if (this._onWalkTest && typeof window !== "undefined" && window.removeEventListener) {
      window.removeEventListener("chronos:walktest", this._onWalkTest);
    }
    this._onWalkTest = null;
    if (this.onHeatMetricEvent && typeof window !== "undefined" && window.removeEventListener) {
      window.removeEventListener("chronos:heat-metric", this.onHeatMetricEvent);
    }
    this.onHeatMetricEvent = null;
    if (this.onCovTierEvent && typeof window !== "undefined" && window.removeEventListener) {
      window.removeEventListener("chronos:cov-tier", this.onCovTierEvent);
    }
    this.onCovTierEvent = null;
    if (this.heatMetricSelect) {
      if (this.onHeatMetricChange) {
        this.heatMetricSelect.removeEventListener("change", this.onHeatMetricChange);
      }
      this.onHeatMetricChange = null;
      if (this.heatMetricSelect.parentNode) {
        this.heatMetricSelect.parentNode.removeChild(this.heatMetricSelect);
      }
      this.heatMetricSelect = null;
    }
    if (this.drawWallMaterialSelect) {
      if (this.onDrawWallMaterialChange) {
        this.drawWallMaterialSelect.removeEventListener("change", this.onDrawWallMaterialChange);
      }
      this.onDrawWallMaterialChange = null;
      if (this.drawWallMaterialSelect.parentNode) {
        this.drawWallMaterialSelect.parentNode.removeChild(this.drawWallMaterialSelect);
      }
      this.drawWallMaterialSelect = null;
    }
    if (this.floorProbeEl) {
      if (this.floorProbeEl.parentNode) {
        this.floorProbeEl.parentNode.removeChild(this.floorProbeEl);
      }
      this.floorProbeEl = null;
    }
    if (this.drawWallBtn) {
      if (this.onDrawWallToggle) {
        this.drawWallBtn.removeEventListener("click", this.onDrawWallToggle);
      }
      this.onDrawWallToggle = null;
      if (this.drawWallBtn.parentNode) {
        this.drawWallBtn.parentNode.removeChild(this.drawWallBtn);
      }
      this.drawWallBtn = null;
    }
    this.drawWallMode = false;
    this.drawWallPreview = null;
    this.drawWallPointerId = null;
    if (this.canvas) {
      this.canvas.removeEventListener("pointerdown", this.onPointerDown);
      this.canvas.removeEventListener("pointermove", this.onPointerMove);
      this.canvas.removeEventListener("pointerup", this.onPointerUp);
      this.canvas.removeEventListener("pointercancel", this.onPointerCancel);
      this.canvas.removeEventListener("pointerleave", this.onPointerLeave);
      this.canvas.removeEventListener("lostpointercapture", this.onLostPointerCapture);
    }
    window.removeEventListener("blur", this.onWindowBlur);
    window.removeEventListener("keydown", this.onKeyDown);
    window.removeEventListener("keyup", this.onKeyUp);
    if (this.motionQuery && this.onMotionChange) {
      if (this.motionQuery.removeEventListener) {
        this.motionQuery.removeEventListener("change", this.onMotionChange);
      } else if (this.motionQuery.removeListener) {
        this.motionQuery.removeListener(this.onMotionChange);
      }
    }
    this.motionQuery = null;
    this.onMotionChange = null;
    if (this.observer) this.observer.disconnect();
    if (this.raf) cancelAnimationFrame(this.raf);
    this.observer = null;
    this.raf = null;
    this.drag = null;
    this.hover = null;
  }
};
