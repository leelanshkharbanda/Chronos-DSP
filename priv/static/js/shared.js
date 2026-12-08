"use strict";

// Canvas 2D palette, generated from scripts/tokens.json by `mix tokens`.
// <generated: tokens>
export const COLORS = {
  background: "#0b0f14",
  grid: "rgba(148, 163, 184, 0.09)",
  gridStrong: "rgba(148, 163, 184, 0.18)",
  wallFill: "rgba(148, 163, 184, 0.22)",
  wallStroke: "rgba(203, 213, 225, 0.85)",
  los: "#22d3ee",
  reflection: "#fb923c",
  diffraction: "#a78bfa",
  transmission: "#f472b6",
  statistical: "#38bdf8",
  tx: "#22d3ee",
  rx: "#fb923c",
  text: "#cbd5e1",
  muted: "#64748b",
  panel: "#0f172a"
};
// </generated: tokens>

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
