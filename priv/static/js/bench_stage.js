"use strict";

export const ALL_WALL_LABEL_LIMIT = 6;

export function measurementVolume(frame) {
  const points = [
    ...(frame?.nodes || []).map((node) => node.pos),
    ...(frame?.walls || []).flatMap((wall) => wall.vertices),
    ...(frame?.paths || []).flatMap((path) => path.points)
  ].filter((point) => Array.isArray(point) && point.length === 3 && point.every(Number.isFinite));
  if (!points.length) return null;
  const axes = [0, 1, 2];
  const min = axes.map((axis) => Math.min(...points.map((point) => point[axis])));
  const max = axes.map((axis) => Math.max(...points.map((point) => point[axis])));
  return {
    points,
    center: axes.map((axis) => (min[axis] + max[axis]) / 2),
    span: axes.map((axis) => max[axis] - min[axis])
  };
}

export function stageOptions(label = "Stage options") {
  const disclosure = document.createElement("details");
  disclosure.className = "bench-stage-options";
  const summary = document.createElement("summary");
  summary.textContent = label;
  disclosure.appendChild(summary);
  return disclosure;
}
