import { clamp } from "./shared.js";

const LIMIT = 5;
const MARGIN = 0.25;

export function editLimits(bounds, axis) {
  return [
    clamp((bounds?.min?.[axis] ?? -LIMIT) - MARGIN, -LIMIT, LIMIT),
    clamp((bounds?.max?.[axis] ?? LIMIT) + MARGIN, -LIMIT, LIMIT)
  ];
}

export function editXY(x, y, bounds) {
  return [clamp(x, ...editLimits(bounds, 0)), clamp(y, ...editLimits(bounds, 1))];
}

export function editHeight(z) {
  return clamp(z, -LIMIT, LIMIT);
}

export function rectangularPreview(vertices, index, x, y) {
  if (vertices.length !== 4) return null;
  const [baseX, baseY] = vertices[index];
  const matching = (v) => v[0] === baseX && v[1] === baseY;
  const pair = vertices.filter(matching);
  const opposite = vertices.filter((v) => !matching(v));
  if (pair.length !== 2 || opposite.length !== 2 ||
      opposite[0][0] !== opposite[1][0] || opposite[0][1] !== opposite[1][1] ||
      pair[0][2] === pair[1][2] || pair.some((v) => !opposite.some((w) => w[2] === v[2]))) {
    return null;
  }
  if (Math.hypot(x - opposite[0][0], y - opposite[0][1]) < 0.25) return vertices;
  return vertices.map((v) => matching(v) ? [x, y, v[2]] : v);
}
