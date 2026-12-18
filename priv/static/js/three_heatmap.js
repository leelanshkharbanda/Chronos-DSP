// RF heatmap + live floor probe for the 3D propagation stage.
// Extracted from three_scene.js; operates on the host ThreeScene object.

import { normalizeCovTier, normalizeHeatMetric, readChronosUiState, writeChronosUiState } from "./shared.js";
import { COVERAGE_SIZE, coverageGrid, coverageModel, coveragePixelIndex, floorPoint, floorProbeText, formatCoverage } from "./spatial_coverage.js";
import { clearCoverage, coverageFraction, publishCoverage, stageVisible } from "./spatial_stage.js";

export function buildHeatmap(host, SCENE3D_COLORS) {
  const THREE = host.THREE;
  if (!THREE || !host.world) return;
  host.SCENE3D_COLORS = SCENE3D_COLORS || host.SCENE3D_COLORS || null;
  host.covTier = readChronosUiState().covTier;
  const stops = [SCENE3D_COLORS.background, SCENE3D_COLORS.gridStrong, SCENE3D_COLORS.statistical, SCENE3D_COLORS.los, SCENE3D_COLORS.reflection];
  const lut = new Uint8Array(256 * 3);
  for (let i = 0; i < 256; i += 1) {
    const t = i / 255;
    const seg = Math.min(stops.length - 2, Math.floor(t * (stops.length - 1)));
    const local = t * (stops.length - 1) - seg;
    const c0 = stops[seg];
    const c1 = stops[seg + 1];
    const r0 = (c0 >> 16) & 255;
    const g0 = (c0 >> 8) & 255;
    const b0 = c0 & 255;
    const r1 = (c1 >> 16) & 255;
    const g1 = (c1 >> 8) & 255;
    const b1 = c1 & 255;
    lut[i * 3] = Math.round(r0 + (r1 - r0) * local);
    lut[i * 3 + 1] = Math.round(g0 + (g1 - g0) * local);
    lut[i * 3 + 2] = Math.round(b0 + (b1 - b0) * local);
  }
  host.heatmapLut = lut;
  host.heatmapData = new Uint8Array(COVERAGE_SIZE ** 2 * 4);
  host.heatmapTexture = new THREE.DataTexture(host.heatmapData, COVERAGE_SIZE, COVERAGE_SIZE, THREE.RGBAFormat);
  host.heatmapTexture.minFilter = THREE.LinearFilter;
  host.heatmapTexture.magFilter = THREE.LinearFilter;
  host.heatmapTexture.generateMipmaps = false;
  host.heatmapTexture.flipY = false;
  host.heatmapTexture.needsUpdate = true;
  const heatGeo = host.trackGeometry(new THREE.PlaneGeometry(1, 1));
  const heatMat = new THREE.MeshBasicMaterial({ map: host.heatmapTexture, transparent: true, opacity: 0.85, depthWrite: false });
  host.materials.heatmap = heatMat;
  host.heatmapMesh = new THREE.Mesh(heatGeo, heatMat);
  host.heatmapMesh.position.z = 0.008;
  host.heatmapMesh.renderOrder = 1;
  host.heatmapMesh.visible = host.heatmapOn;
  host.world.add(host.heatmapMesh);

  if (typeof window !== "undefined" && window.addEventListener) {
    if (host.onCovTierEvent && window.removeEventListener) {
      window.removeEventListener("chronos:cov-tier", host.onCovTierEvent);
    }
    host.onCovTierEvent = (event) => {
      const detail = (event && event.detail) || {};
      const next = normalizeCovTier(detail.covTier ?? detail.chronosCovTier ?? detail);
      host.covTier = next;
      host.heatmapDirty = true;
      updateHeatmapIfDirty(host);
    };
    window.addEventListener("chronos:cov-tier", host.onCovTierEvent);
    if (host.onBaselineCovEvent && window.removeEventListener) {
      window.removeEventListener("chronos:baseline-cov", host.onBaselineCovEvent);
    }
    host.onBaselineCovEvent = () => {
      if (!stageVisible(host)) return;
      paintHeatLegend(host, host.heatPeak ?? null, host.heatFloor ?? null, normalizeHeatMetric(host.heatMetric));

    };
    window.addEventListener("chronos:baseline-cov", host.onBaselineCovEvent);
  }

  if (!host.heatmapLegendEl) {
    const legend = document.createElement("div");
    legend.className = "scene-3d-heat-legend";
    const canvas = document.createElement("canvas");
    canvas.width = 96;
    canvas.height = 10;
    canvas.style.cssText = "width:96px;height:10px;display:block;border-radius:2px;";
    const labels = document.createElement("div");
    labels.style.cssText = "display:flex;justify-content:space-between;width:96px;font-size:11px;gap:8px;";
    const floorEl = document.createElement("span");
    floorEl.textContent = "";
    const peakEl = document.createElement("span");
    peakEl.textContent = "";
    labels.appendChild(floorEl);
    labels.appendChild(peakEl);
    const probeEl = document.createElement("span");
    probeEl.className = "scene-3d-heat-probe";
    probeEl.style.cssText = "display:block;font-size:11px;line-height:1.4;margin-top:2px;";
    probeEl.textContent = "";
    probeEl.hidden = true;
    const covEl = document.createElement("button");
    covEl.type = "button";
    covEl.className = "scene-3d-heat-coverage";
    covEl.title = "Click to cycle coverage threshold (-65 / -75 / -85 dBm or 20 / 10 / 3 dB)";
    covEl.style.cssText = "display:block;font-size:11px;line-height:1.4;margin-top:2px;opacity:0.9;background:none;border:0;color:inherit;font:inherit;cursor:pointer;padding:0;text-align:left;pointer-events:auto;";
    covEl.textContent = "";
    covEl.addEventListener("click", () => {
      if (normalizeHeatMetric(host.heatMetric) === "shadow") return;
      const current = normalizeCovTier(host.covTier);
      const next = current === "nominal" ? "high" : current === "high" ? "edge" : "nominal";
      writeChronosUiState({ covTier: next });
      host.covTier = next;
      if (typeof window === "undefined") {
        host.heatmapDirty = true;
        updateHeatmapIfDirty(host);
      } else {
        window.dispatchEvent(new CustomEvent("chronos:cov-tier", { detail: { covTier: next, chronosCovTier: next } }));
      }
    });
    legend.appendChild(canvas);
    legend.appendChild(labels);
    legend.appendChild(probeEl);
    legend.appendChild(covEl);
    host.heatmapLegendEl = legend;
    host.heatmapLegendCanvas = canvas;
    host.heatmapPeakEl = peakEl;
    host.heatmapFloorEl = floorEl;
    host.heatProbeEl = probeEl;
    host.heatCoverageEl = covEl;
    host.el.appendChild(legend);
    paintHeatLegend(host, null, null, normalizeHeatMetric(host.heatMetric));
  }
}

export function paintHeatLegend(host, peak, floor, metric) {
  const canvas = host.heatmapLegendCanvas;
  if (!canvas || !host.heatmapLut) return;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const w = canvas.width || 96;
  const h = canvas.height || 10;
  const img = ctx.createImageData(w, h);
  for (let x = 0; x < w; x += 1) {
    const idx = Math.floor((x / Math.max(1, w - 1)) * 255);
    const r = host.heatmapLut[idx * 3];
    const g = host.heatmapLut[idx * 3 + 1];
    const b = host.heatmapLut[idx * 3 + 2];
    for (let y = 0; y < h; y += 1) {
      const o = (y * w + x) * 4;
      img.data[o] = r;
      img.data[o + 1] = g;
      img.data[o + 2] = b;
      img.data[o + 3] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);
  const grid = host.heatGrid;
  const activeMetric = normalizeHeatMetric(metric ?? host.heatMetric);
  const label = grid?.label ?? "RSSI";
  const unit = grid?.unit ?? "dBm";
  const fmt = (value) => Number.isFinite(value) ? formatCoverage(value, unit) + " " + unit : "";
  if (host.heatmapPeakEl) host.heatmapPeakEl.textContent = fmt(peak);
  if (host.heatmapFloorEl) host.heatmapFloorEl.textContent = grid?.finiteCount
    ? `Floor estimate · ${label} ${fmt(floor)}`
    : `Floor estimate · ${grid?.reason ?? "No finite " + label}`;
  if (host.heatmapLegendEl) {
    host.heatmapLegendEl.dataset.heatMetric = activeMetric;
    host.heatmapLegendEl.dataset.heatLabel = label;
    host.heatmapLegendEl.dataset.heatUnit = unit;
    host.heatmapLegendEl.dataset.covTier = normalizeCovTier(host.covTier);
  }
  const delta = publishCoverage(host, grid, "three");
  if (host.heatCoverageEl) {
    const p = grid?.coverage;
    host.heatCoverageEl.disabled = !grid?.thresholdLabel;
    host.heatCoverageEl.style.cursor = grid?.thresholdLabel ? "pointer" : "default";
    host.heatCoverageEl.dataset.covTier = normalizeCovTier(host.covTier);
    let text = !Number.isFinite(p) ? "" : activeMetric === "shadow" ? `Shadowed ${p.toFixed(1)}%`
      : `Cov ${p.toFixed(1)}% · ${grid.thresholdLabel}`;
    host.heatCoverageEl.textContent = text;
    if (text && delta !== null) {
      const span = document.createElement("span");
      span.className = "heat-cov-delta " + (delta > 0.05 ? "is-good" : delta < -0.05 ? "is-bad" : "is-flat");
      span.setAttribute("data-heat-cov-delta", "");
      span.textContent = " (" + (delta >= 0 ? "+" : "") + delta.toFixed(1) + "%)";
      span.title = "Change in percentage points";
      host.heatCoverageEl.appendChild(span);
    }
    if (host.heatmapLegendEl) {
      if (Number.isFinite(p)) host.heatmapLegendEl.dataset.heatCoveragePct = p.toFixed(1);
      else delete host.heatmapLegendEl.dataset.heatCoveragePct;
    }
  }
}

export function updateHeatmapIfDirty(host) {
  if (!stageVisible(host) || !host.heatmapOn || !host.THREE || !host.world || !host.frame) {
    clearCoverage(host);
    return;
  }
  if (!host.heatmapDirty) {
    publishCoverage(host, host.heatGrid, "three");
    return;
  }
  const metric = normalizeHeatMetric(host.heatMetric);
  const model = host.heatModel = coverageModel(host.frame);
  const grid = coverageGrid(model, metric, host.covTier);
  const { minX, minY, maxX, maxY } = grid.bounds;
  host.heatmapDirty = false;
  host.heatCoverageRevision = null;

  if (host.heatmapMesh) {
    host.heatmapMesh.position.set((minX + maxX) / 2, (minY + maxY) / 2, 0.008);
    host.heatmapMesh.scale.set(maxX - minX, maxY - minY, 1);
    host.heatmapMesh.renderOrder = 1;
    host.heatmapMesh.visible = host.heatmapOn;
  }
  if (host.heatmapLegendEl) host.heatmapLegendEl.style.display = "";
  if (!host.heatmapTexture || !host.heatmapData || !host.heatmapLut) {
    clearCoverage(host);
    return;
  }

  const dyn = Number.isFinite(host.dynamicRangeDb) ? host.dynamicRangeDb : -40;
  const textureKey = `${grid.key}:${dyn}`;
  if (host.heatmapHash !== textureKey) {
    const data = host.heatmapData;
    const handoffColor = host.THREE_PALETTE?.rx ?? host.palette?.rx ?? host.SCENE3D_COLORS?.rx ??
      host.THREE_PALETTE?.reflection ?? host.palette?.reflection ?? host.SCENE3D_COLORS?.reflection ?? 0;
    const handoff = [(handoffColor >> 16) & 255, (handoffColor >> 8) & 255, handoffColor & 255];
    const contour = [240, 248, 255];
    for (let i = 0; i < grid.values.length; i += 1) {
      const p = coveragePixelIndex(i, "three") * 4;
      const t = coverageFraction(grid, grid.values[i], dyn) ?? 0;
      const index = Math.round(t * 255) * 3;
      for (let channel = 0; channel < 3; channel += 1) {
        data[p + channel] = host.heatmapLut[index + channel];
        if (grid.contour[i]) data[p + channel] = Math.round(data[p + channel] * 0.22 + contour[channel] * 0.78);
        if (grid.handoff[i]) data[p + channel] = Math.round(data[p + channel] * 0.25 + handoff[channel] * 0.75);
      }
      data[p + 3] = grid.handoff[i] ? 240 : grid.contour[i] ? 235 : t <= 0.04 ? 0 : Math.round((t - 0.04) / 0.96 * 185);
    }
    host.heatmapTexture.needsUpdate = true;
    host.heatmapHash = textureKey;
  }
  host.heatGrid = grid;
  host.heatCoveragePct = grid.coverage;
  host.heatContourCells = grid.contourCount;
  host.heatHandoffCells = grid.handoffCount;
  host.heatPeak = grid.peak;
  host.heatFloor = grid.floor;
  host.heatMetricActive = metric;
  host.heatCoverageRevision = host.frame.frame_revision;
  paintHeatLegend(host, grid.peak, grid.floor, metric);
}

export function updateFloorProbe(host, raycaster) {
  const el = host.heatProbeEl;
  const model = host.heatModel;
  if (!el) return;
  if (!host.heatmapOn || !stageVisible(host) || host.dragState || host.hoveredPathKey || !model || !raycaster?.ray) {
    hideFloorProbe(host);
    return;
  }
  if (!host.heatPlane) host.heatPlane = new host.THREE.Plane(new host.THREE.Vector3(0, 0, 1), 0);
  if (!host.heatHitPoint) host.heatHitPoint = new host.THREE.Vector3();
  if (!raycaster.ray.intersectPlane(host.heatPlane, host.heatHitPoint)) {
    hideFloorProbe(host);
    return;
  }
  const { x, y } = host.heatHitPoint;
  const b = model.bounds;
  if (!Number.isFinite(x) || !Number.isFinite(y) || x < b.minX || x > b.maxX || y < b.minY || y > b.maxY) {
    hideFloorProbe(host);
    return;
  }
  el.textContent = floorProbeText(model, floorPoint(model, [x, y, 0]), normalizeHeatMetric(host.heatMetric));
  el.hidden = false;
}
export function hideFloorProbe(host) {
  const el = host.heatProbeEl;
  if (!el) return;
  el.textContent = "";
  el.hidden = true;
}
export function disposeHeatmap(host) {
  if (host.onCovTierEvent && typeof window !== "undefined" && window.removeEventListener) {
    window.removeEventListener("chronos:cov-tier", host.onCovTierEvent);
  }
  host.onCovTierEvent = null;
  if (host.onBaselineCovEvent && typeof window !== "undefined" && window.removeEventListener) {
    window.removeEventListener("chronos:baseline-cov", host.onBaselineCovEvent);
  }
  host.onBaselineCovEvent = null;
  clearCoverage(host);
  if (host.heatmapTexture) {
    host.heatmapTexture.dispose();
    host.heatmapTexture = null;
  }
  host.heatmapData = null;
  host.heatmapLut = null;
  if (host.heatmapMesh) {
    if (host.world) host.world.remove(host.heatmapMesh);
    if (host.heatmapMesh.geometry) host.releaseGeometry(host.heatmapMesh.geometry);
    host.heatmapMesh = null;
  }
}
