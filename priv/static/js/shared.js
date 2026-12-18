"use strict";

// Canvas 2D palette, generated from scripts/tokens.json by `mix tokens`.
// <generated: tokens>
export const COLORS = {
  background: "#0b0c0e",
  deep: "#08090a",
  grid: "rgba(138, 143, 152, 0.09)",
  gridStrong: "rgba(138, 143, 152, 0.18)",
  wallFill: "rgba(138, 143, 152, 0.22)",
  wallStroke: "rgba(208, 211, 218, 0.85)",
  shadow: "rgba(138, 143, 152, 0.35)",
  los: "#5e9eff",
  reflection: "#f59e0b",
  diffraction: "#a78bfa",
  transmission: "#f472b6",
  statistical: "#38bdf8",
  tx: "#5e9eff",
  rx: "#f59e0b",
  text: "#d0d3da",
  muted: "#858994",
  panel: "#18191d",
  overlayBackdrop: "rgba(24, 25, 29, 0.85)",
  backdrop: "rgba(11, 12, 14, 0.72)",
  backdropStrong: "rgba(11, 12, 14, 0.92)",
  backdropMid: "rgba(11, 12, 14, 0.88)",
  hoverStroke: "rgba(94, 158, 255, 0.85)",
  dragStroke: "rgba(242, 243, 245, 0.7)",
  badgeStroke: "rgba(94, 158, 255, 0.4)",
  badgeText: "#bae6fd",
  white: "#ffffff"
};
// </generated: tokens>

export function normalizeHeatMetric(value) {
  const normalized = typeof value === "string" ? value.trim().toLowerCase() : value;
  if (normalized === "snr") return "snr";
  if (normalized === "sinr") return "sinr";
  if (normalized === "shadow" || normalized === "loss") return "shadow";
  return "rssi";
}

export function normalizeCameraPreset(value) {
  const normalized = typeof value === "string" ? value.trim().toLowerCase() : value;
  if (normalized === "top" || normalized === "top_down" || normalized === "top-down" || normalized === "2") return "top";
  if (normalized === "side" || normalized === "3") return "side";
  if (normalized === "los" || normalized === "4") return "los";
  return "iso";
}

export function normalizeCovTier(value) {
  const normalized = typeof value === "string" ? value.trim().toLowerCase() : value;
  if (normalized === "high") return "high";
  if (normalized === "edge") return "edge";
  return "nominal";
}

export function covThresholds(tier) {
  const normalized = normalizeCovTier(tier);
  if (normalized === "high") return { rssiDbm: -65, snrDb: 20 };
  if (normalized === "edge") return { rssiDbm: -85, snrDb: 3 };
  return { rssiDbm: -75, snrDb: 10 };
}

export function heatMetricUnit(metric) {
  return normalizeHeatMetric(metric) === "rssi" ? "dBm" : "dB";
}

export function heatMetricLabel(metric) {
  const normalized = normalizeHeatMetric(metric);
  if (normalized === "snr") return "SNR";
  if (normalized === "shadow") return "Loss";
  return "RSSI";
}

function chronosDataset() {
  try {
    if (typeof document === "undefined" || !document || !document.documentElement) return null;
    return document.documentElement.dataset || null;
  } catch (_error) {
    return null;
  }
}

export function readChronosUiState() {
  const dataset = chronosDataset() || {};
  const fresnelRaw = dataset.chronosFresnel;
  const fresnelOn = fresnelRaw === "on" || fresnelRaw === "true" || fresnelRaw === "1";
  const heatMetric = normalizeHeatMetric(dataset.chronosHeatMetric);
  const cameraPreset = normalizeCameraPreset(dataset.chronosCameraPreset);
  const covTier = normalizeCovTier(dataset.chronosCovTier);
  return {
    fresnel: fresnelOn,
    fresnelOn,
    chronosFresnel: fresnelOn ? "on" : "off",
    heatMetric,
    chronosHeatMetric: heatMetric,
    cameraPreset,
    chronosCameraPreset: cameraPreset,
    covTier,
    chronosCovTier: covTier
  };
}

export function writeChronosUiState(patch) {
  const dataset = chronosDataset();
  if (!dataset || !patch || typeof patch !== "object") return readChronosUiState();
  const fresnelValue = patch.chronosFresnel !== undefined ? patch.chronosFresnel : patch.fresnelOn !== undefined ? patch.fresnelOn : patch.fresnel;
  if (fresnelValue !== undefined) {
    const on = fresnelValue === true || fresnelValue === "on" || fresnelValue === "true" || fresnelValue === 1;
    dataset.chronosFresnel = on ? "on" : "off";
  }
  const heatValue =
    patch.chronosHeatMetric !== undefined ? patch.chronosHeatMetric : patch.heatMetric !== undefined ? patch.heatMetric : patch.metric;
  if (heatValue !== undefined) {
    dataset.chronosHeatMetric = normalizeHeatMetric(heatValue);
  }
  const cameraValue =
    patch.chronosCameraPreset !== undefined
      ? patch.chronosCameraPreset
      : patch.cameraPreset !== undefined
        ? patch.cameraPreset
        : patch.camera !== undefined
          ? patch.camera
          : patch.preset;
  if (cameraValue !== undefined) {
    const rawCamera = typeof cameraValue === "string" ? cameraValue.trim().toLowerCase() : cameraValue;
    if (rawCamera !== "fit" && rawCamera !== "f") {
      dataset.chronosCameraPreset = normalizeCameraPreset(cameraValue);
    }
  }
  const covTierValue = patch.chronosCovTier ?? patch.covTier;
  if (covTierValue !== undefined) {
    dataset.chronosCovTier = normalizeCovTier(covTierValue);
  }
  return readChronosUiState();
}

export function heatMetricValue(input, metric) {
  const source = input || {};
  const normalized = normalizeHeatMetric(metric);
  if (normalized === "snr") return Number(source.rssiDbm) - Number(source.noiseDbm);
  if (normalized === "shadow") return Number(source.fsplDb) + Number(source.wallLossDb);
  return Number(source.rssiDbm);
}

export function clamp(value, min, max) {
  return Math.min(Math.max(value, min), max);
}

export function niceStep(span, scale, targetPx) {
  const raw = Math.max(targetPx / Math.max(scale, 1e-6), 1e-6);
  const power = Math.pow(10, Math.floor(Math.log10(raw)));
  const candidates = [1, 2, 5, 10].map((multiplier) => multiplier * power);
  return candidates.find((candidate) => candidate >= raw) || 10 * power;
}

export function formatNumber(value) {
  if (value === null || value === undefined || Number.isNaN(Number(value))) return "—";
  const number = Number(value);
  if (Math.abs(number) >= 1000) return number.toFixed(0);
  if (Math.abs(number) >= 10) return number.toFixed(1);
  return number.toFixed(2);
}

export function pathHexColor(kind) {
  if (kind === "reflection") return COLORS.reflection;
  if (kind === "diffraction") return COLORS.diffraction;
  if (kind === "transmission") return COLORS.transmission;
  if (kind === "statistical") return COLORS.statistical;
  return COLORS.los;
}
