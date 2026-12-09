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
