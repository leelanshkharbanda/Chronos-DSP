"use strict";

// Resolve the same semantic colors used by the bench's CSS. Canvas normalizes
// color-mix and other CSS color forms before the 3D adapter receives hex.
export function lightBenchPalette(element) {
  const shell = element.closest?.(".measurement-shell");
  if (!shell || !matchMedia("(prefers-color-scheme: light)").matches) return null;
  const sample = document.createElement("canvas");
  sample.width = sample.height = 1;
  const ctx = sample.getContext("2d", {willReadFrequently: true});
  const style = getComputedStyle(shell);
  const resolve = (name) => {
    ctx.clearRect(0, 0, 1, 1);
    ctx.fillStyle = style.getPropertyValue(name).trim();
    ctx.fillRect(0, 0, 1, 1);
    const [r, g, b] = ctx.getImageData(0, 0, 1, 1).data;
    return "#" + [r, g, b].map((v) => v.toString(16).padStart(2, "0")).join("");
  };
  return {
    background: resolve("--bg-canvas"),
    surface: resolve("--surface-panel"),
    raised: resolve("--surface-raised"),
    ink: resolve("--text-primary"),
    muted: resolve("--text-secondary"),
    border: resolve("--border-ui"),
    grid: resolve("--border-subtle"),
    signal: resolve("--accent-primary"),
    warm: resolve("--accent-warm"),
    edge: resolve("--series-alt"),
    through: resolve("--series-pink"),
    neutral: resolve("--neutral-slate")
  };
}
