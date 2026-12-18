import { coverageCompatible } from "./spatial_coverage.js";

let owner = null;
let publication = null;

export function stageVisible(host, layer = host?.canvas) {
  const element = host?.el;
  return Boolean(element && element.isConnected !== false && !element.hidden && !element.classList?.contains?.("hidden") &&
    element.offsetParent !== null && host.active !== false && !host.isometric &&
    (!layer || layer.offsetParent !== null));
}

export function clearCoverage(host) {
  if (typeof window === "undefined" || owner !== host) return;
  owner = null;
  publication = null;
  window.__chronosCoverageState = null;
  window.__chronosCoverageGrid = null;
  if (typeof document !== "undefined") {
    const data = document.documentElement.dataset;
    data.chronosHeatContourCells = "0";
    data.chronosHeatContourCells2d = "0";
    data.chronosHandoffCells = "0";
    data.chronosCovDelta = "";
  }
}

export function publishCoverage(host, grid, stage) {
  if (typeof window === "undefined") return null;
  if (!stageVisible(host) || !grid || host.heatmapOn === false || host.drag?.preview ||
      host.dragState?.active || host.heatCoverageRevision == null ||
      host.heatCoverageRevision !== host.frame?.frame_revision) {
    clearCoverage(host);
    return null;
  }
  const base = window.__chronosBaselineCov;
  if (owner === host && publication?.grid === grid && publication.stage === stage &&
      publication.revision === host.heatCoverageRevision && publication.base === base &&
      publication.record === window.__chronosCoverageGrid) return publication.delta;
  owner = host;
  const { metric, tier, boundsKey, unit, mode, sourceMode, receiver, servingKey, thresholdLabel } = grid;
  const view = window.__chronosCoverageState = Number.isFinite(grid.coverage) && metric !== "shadow"
    ? { pct: grid.coverage, metric, tier, boundsKey, unit, mode, sourceMode, receiver, servingKey, thresholdLabel,
        frameRevision: host.heatCoverageRevision, frameTick: host.frame.tick, stage }
    : null;
  const record = window.__chronosCoverageGrid = { grid, stage, frameRevision: host.heatCoverageRevision };
  const delta = coverageCompatible(view, base) && Number.isFinite(base.pct) ? grid.coverage - base.pct : null;
  const data = document.documentElement.dataset;
  data.chronosHeatContourCells = String(grid.contourCount);
  data.chronosHeatContourCells2d = stage === "canvas" ? String(grid.contourCount) : "0";
  data.chronosHandoffCells = String(grid.handoffCount);
  data.chronosCovDelta = delta === null ? "" : delta.toFixed(1);
  publication = { grid, stage, revision: host.heatCoverageRevision, base, record, delta };
  return delta;
}

export function currentSpatialCoverage(frame) {
  if (owner && (!stageVisible(owner) || owner.heatmapOn === false || owner.drag?.preview || owner.dragState?.active)) {
    clearCoverage(owner);
  }
  const coverage = window.__chronosCoverageState;
  return frame?.frame_revision != null && coverage?.frameRevision === frame.frame_revision ? coverage : null;
}

export function coverageFraction(grid, value, dbRange = -40) {
  if (!Number.isFinite(value) || grid.peak === null || grid.floor === null) return null;
  const min = grid.metric === "shadow" ? grid.floor
    : grid.unit === "relative_linear" ? grid.peak * 10 ** (dbRange / 10) : grid.peak + dbRange;
  const top = grid.unit === "relative_linear" ? Math.log10(grid.peak) : grid.peak;
  const bottom = grid.unit === "relative_linear" ? Math.log10(min) : min;
  const input = grid.unit === "relative_linear" ? Math.log10(value) : value;
  if (!Number.isFinite(input)) return null;
  return Math.min(1, Math.max(0, (input - bottom) / (top - bottom || 1)));
}
