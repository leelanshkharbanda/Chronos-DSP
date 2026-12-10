import { COLORS, clamp } from "./shared.js";

// Live 3D walk-test breadcrumb trail for the propagation stage.
// Host-object pattern mirrors three_measure.js / three_fresnel.js: this
// module operates on the host ThreeScene object, reaches Three.js only
// through host.THREE, and parents its group under host.world.
//
// Colors resolve from host.THREE_PALETTE / host.palette / SCENE3D_COLORS
// (all generated tokens) when present, then from CSS custom properties,
// then from the generated COLORS map in shared.js. No hand-authored color
// literals live in this module. Coordinates use the scene's direct
// mapping: world [x, y, z] becomes Three.js (x, y, z) in a Z-up stage.

const WALK_TRAIL_CAPACITY = 6000;

// Unit-aware RSSI color ramp (quality t in [0, 1]). See trailQualityT.
const LEGEND_RSSI_WIDTH_DBM = 25;
const RSSI_DBM_FLOOR = -85;

const STOP_CSS_NAMES = {
  bad: ["--bad", "--delta-bad", "--red", "--series-pink"],
  warn: ["--warn", "--series-warn", "--orange", "--accent-warm", "--accent-primary"],
  good: ["--good", "--delta-good", "--green", "--series-sky"],
  neutral: ["--muted", "--ink-2", "--text-secondary", "--neutral-slate"]
};

// Generated-token palette keys checked in priority order against
// host.THREE_PALETTE / host.palette / host.SCENE3D_COLORS. Semantic stops
// (bad/warn/good/neutral) are preferred; scene keys mirror the 2D trail
// tiers (sim_canvas: bad=transmission, warn=rx, good=statistical, neutral=muted).
const STOP_PALETTE_KEYS = {
  bad: ["bad", "deltaBad", "red", "transmission", "gridStrong", "tx", "los"],
  warn: ["warn", "warning", "seriesWarn", "orange", "rx", "reflection", "accentWarm"],
  good: ["good", "deltaGood", "green", "statistical", "los", "tx", "accentPrimary"],
  neutral: ["neutral", "muted", "ink2", "textSecondary", "gridStrong", "wall", "borderUi"]
};

// Generated-token fallback colors (shared.js COLORS, mirroring
// SCENE3D_COLORS). Used only when no host palette or CSS value resolves.
const FALLBACK_KEYS = {
  bad: "transmission",
  warn: "rx",
  good: "statistical",
  neutral: "muted"
};

function clamp01(value) {
  return clamp(value, 0, 1);
}

function finiteCoord(value) {
  if (value == null) return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function setWalkTrailCount(host, count) {
  host.walkTrailCount = count;
  try {
    if (
      typeof document !== "undefined" &&
      document.documentElement &&
      document.documentElement.dataset
    ) {
      document.documentElement.dataset.chronosWalkTrailCount = String(count);
    }
  } catch (_error) {
    // Dataset reporting is best-effort outside a live document.
  }
}

function colorFromCssString(THREE, raw) {
  if (raw == null) return null;
  const text = String(raw).trim();
  if (!text) return null;
  if (text.indexOf("var(") !== -1) return null;
  try {
    return new THREE.Color(text);
  } catch (_error) {
    return null;
  }
}

function cssColor(THREE, names) {
  let styles = null;
  try {
    if (
      typeof document !== "undefined" &&
      document.documentElement &&
      typeof getComputedStyle === "function"
    ) {
      styles = getComputedStyle(document.documentElement);
    }
  } catch (_error) {
    return null;
  }
  if (!styles || typeof styles.getPropertyValue !== "function") return null;
  for (const name of names) {
    let raw = "";
    try {
      raw = styles.getPropertyValue(name);
    } catch (_error) {
      raw = "";
    }
    const color = colorFromCssString(THREE, raw);
    if (color) return color;
  }
  return null;
}

function paletteColor(THREE, host, keys) {
  if (!host) return null;
  const palettes = [];
  if (host.THREE_PALETTE) palettes.push(host.THREE_PALETTE);
  if (host.palette) palettes.push(host.palette);
  if (host.SCENE3D_COLORS) palettes.push(host.SCENE3D_COLORS);
  if (host.fresnelColors) palettes.push(host.fresnelColors);
  if (host.antennaColors) palettes.push(host.antennaColors);
  for (const palette of palettes) {
    for (const key of keys) {
      const value = palette[key];
      if (value == null) continue;
      if (typeof value === "object" && typeof value.r === "number") return value;
      if (typeof value === "number" && Number.isFinite(value)) return new THREE.Color(value);
      const color = colorFromCssString(THREE, value);
      if (color) return color;
    }
  }
  return null;
}

function fallbackColor(THREE, stop) {
  const key = FALLBACK_KEYS[stop];
  const value = key ? COLORS[key] : null;
  const color = value != null ? colorFromCssString(THREE, value) : null;
  return color || new THREE.Color();
}

function resolveTrailStops(THREE, host) {
  const resolveStop = (stop) =>
    paletteColor(THREE, host, STOP_PALETTE_KEYS[stop]) ||
    cssColor(THREE, STOP_CSS_NAMES[stop]) ||
    fallbackColor(THREE, stop);
  return {
    bad: resolveStop("bad"),
    warn: resolveStop("warn"),
    good: resolveStop("good"),
    neutral: resolveStop("neutral")
  };
}

function finiteSampleValue(value) {
  if (value == null) return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function rssiDbmOf(sample) {
  if (!sample) return null;
  const unit = sample.rssi_unit;
  if (sample.rssi_dbm != null && (unit == null || unit === "dBm")) {
    return finiteSampleValue(sample.rssi_dbm);
  }
  if (sample.rssi != null && unit === "dBm") return finiteSampleValue(sample.rssi);
  return null;
}

function sampleRssiValue(sample) {
  if (!sample) return null;
  const rssi = finiteSampleValue(sample.rssi);
  if (rssi !== null) return rssi;
  return finiteSampleValue(sample.rssi_dbm);
}

function rssiUnitOf(sample) {
  if (!sample) return null;
  if (sample.rssi_unit) return String(sample.rssi_unit);
  const mode = sample.link_budget_mode ? String(sample.link_budget_mode) : "";
  if (mode === "absolute") return "dBm";
  if (mode === "physical") return "dB";
  if (mode === "normalized") return "lin";
  if (sample.rssi_dbm != null && finiteSampleValue(sample.rssi_dbm) !== null) return "dBm";
  return null;
}

function rssiRangeOverBuffer(samples) {
  let minVal = null;
  let maxVal = null;
  const list = Array.isArray(samples) ? samples : [];
  for (const sample of list) {
    const value = sampleRssiValue(sample);
    if (value === null) continue;
    if (minVal === null || value < minVal) minVal = value;
    if (maxVal === null || value > maxVal) maxVal = value;
  }
  return { minVal, maxVal };
}

function trailQualityT(sample, metric, rssiRange) {
  if (!sample) return null;
  if (metric === "snr") {
    const snrDb = finiteSampleValue(sample.snr_db);
    if (snrDb === null) return null;
    return clamp01((snrDb - 3) / 19);
  }
  const unit = rssiUnitOf(sample);
  if (unit === "dBm") {
    const rssiDbm = rssiDbmOf(sample);
    if (rssiDbm === null) return null;
    return clamp01((rssiDbm - RSSI_DBM_FLOOR) / LEGEND_RSSI_WIDTH_DBM);
  }
  if (unit === "dB") {
    const value = sampleRssiValue(sample);
    if (value === null) return null;
    const range = rssiRange || {};
    const minVal = range.minVal;
    const maxVal = range.maxVal;
    if (minVal != null && maxVal != null && maxVal - minVal >= 1e-6) {
      const span = maxVal - minVal;
      const denom = Math.max(6, span);
      const centeredStart = minVal - (denom - span) / 2;
      return clamp01((value - centeredStart) / denom);
    }
    return clamp01((value + 40) / 40);
  }
  if (unit === "lin") {
    const value = sampleRssiValue(sample);
    if (value === null) return null;
    const range = rssiRange || {};
    const minVal = range.minVal;
    const maxVal = range.maxVal;
    if (minVal != null && maxVal != null && maxVal - minVal >= 1e-9) {
      return clamp01((value - minVal) / (maxVal - minVal));
    }
    return 0.5;
  }
  // Unknown/unit-less samples: keep the legacy dBm ramp when a dBm value is
  // present, otherwise fall back to the SNR ramp (may be null -> neutral).
  const rssiDbm = rssiDbmOf(sample);
  if (rssiDbm !== null) {
    return clamp01((rssiDbm - RSSI_DBM_FLOOR) / LEGEND_RSSI_WIDTH_DBM);
  }
  const snrDb = finiteSampleValue(sample.snr_db);
  if (snrDb !== null) return clamp01((snrDb - 3) / 19);
  return null;
}

function isTrailSample(sample) {
  if (!sample || sample.has_pos === false) return false;
  return (
    finiteCoord(sample.rx_x) !== null && finiteCoord(sample.rx_y) !== null
  );
}

function validTrailSampleCount(samples) {
  const list = Array.isArray(samples) ? samples : [];
  const start =
    list.length > WALK_TRAIL_CAPACITY ? list.length - WALK_TRAIL_CAPACITY : 0;
  let count = 0;
  for (let i = start; i < list.length; i += 1) {
    if (isTrailSample(list[i])) count += 1;
  }
  return count;
}

function markDynamic(THREE, attribute) {
  if (!attribute || typeof attribute.setUsage !== "function") return;
  if (!THREE || THREE.DynamicDrawUsage == null) return;
  attribute.setUsage(THREE.DynamicDrawUsage);
}

function trailBuffers(host) {
  const pointGeometry = host.walkTrailPointsGeometry || host.walkTrailGeometry;
  if (!pointGeometry) return null;
  let positionAttribute = host._walkTrailPositionAttribute || null;
  let colorAttribute = host._walkTrailColorAttribute || null;
  if (
    (!positionAttribute || !colorAttribute) &&
    typeof pointGeometry.getAttribute === "function"
  ) {
    positionAttribute = positionAttribute || pointGeometry.getAttribute("position");
    colorAttribute = colorAttribute || pointGeometry.getAttribute("color");
  }
  const positions =
    (positionAttribute && positionAttribute.array) || host._walkTrailPositions || null;
  const colors =
    (colorAttribute && colorAttribute.array) || host._walkTrailColors || null;
  if (!positions || !colors) return null;

  const lineGeometry = host.walkTrailLineGeometry || null;
  let linePositionAttribute = host._walkTrailLinePositionAttribute || null;
  let lineColorAttribute = host._walkTrailLineColorAttribute || null;
  let linePositions = null;
  let lineColors = null;
  if (lineGeometry) {
    if (
      (!linePositionAttribute || !lineColorAttribute) &&
      typeof lineGeometry.getAttribute === "function"
    ) {
      linePositionAttribute =
        linePositionAttribute || lineGeometry.getAttribute("position");
      lineColorAttribute = lineColorAttribute || lineGeometry.getAttribute("color");
    }
    linePositions =
      (linePositionAttribute && linePositionAttribute.array) ||
      host._walkTrailLinePositions ||
      null;
    lineColors =
      (lineColorAttribute && lineColorAttribute.array) ||
      host._walkTrailLineColors ||
      null;
    if (!linePositions || !lineColors) return null;
  }

  return {
    geometry: pointGeometry,
    pointGeometry,
    lineGeometry,
    positionAttribute,
    colorAttribute,
    positions,
    colors,
    linePositionAttribute,
    lineColorAttribute,
    linePositions,
    lineColors
  };
}

function trackTrailGeometry(host, geometry) {
  return (
    (typeof host.trackGeometry === "function" ? host.trackGeometry(geometry) : geometry) ||
    geometry
  );
}

export function initWalkTrail(host) {
  if (!host) return null;
  if (host.walkTrailGroup) return host.walkTrailGroup;

  const THREE = host.THREE;
  if (!THREE || !host.world) {
    const existing = Number(host.walkTrailCount);
    setWalkTrailCount(
      host,
      Number.isFinite(existing) && existing > 0 ? existing : 0
    );
    return null;
  }

  const positions = new Float32Array(WALK_TRAIL_CAPACITY * 3);
  const colors = new Float32Array(WALK_TRAIL_CAPACITY * 3);
  const pointGeometry = new THREE.BufferGeometry();
  const positionAttribute = new THREE.Float32BufferAttribute(positions, 3);
  const colorAttribute = new THREE.Float32BufferAttribute(colors, 3);
  markDynamic(THREE, positionAttribute);
  markDynamic(THREE, colorAttribute);
  pointGeometry.setAttribute("position", positionAttribute);
  pointGeometry.setAttribute("color", colorAttribute);
  pointGeometry.setDrawRange(0, 0);
  const trackedPointGeometry = trackTrailGeometry(host, pointGeometry);

  // LineSegments holds paired vertices (p[i-1], p[i]) only for consecutive
  // samples in the same recording segment, so paused/resumed recordings
  // never draw a phantom connecting line across the gap.
  const linePositions = new Float32Array((WALK_TRAIL_CAPACITY - 1) * 2 * 3);
  const lineColors = new Float32Array((WALK_TRAIL_CAPACITY - 1) * 2 * 3);
  const lineGeometry = new THREE.BufferGeometry();
  const linePositionAttribute = new THREE.Float32BufferAttribute(linePositions, 3);
  const lineColorAttribute = new THREE.Float32BufferAttribute(lineColors, 3);
  markDynamic(THREE, linePositionAttribute);
  markDynamic(THREE, lineColorAttribute);
  lineGeometry.setAttribute("position", linePositionAttribute);
  lineGeometry.setAttribute("color", lineColorAttribute);
  lineGeometry.setDrawRange(0, 0);
  const trackedLineGeometry = trackTrailGeometry(host, lineGeometry);

  const lineMaterial = new THREE.LineBasicMaterial({
    vertexColors: true,
    transparent: true,
    opacity: 0.9
  });
  const pointsMaterial = new THREE.PointsMaterial({
    size: 0.24,
    sizeAttenuation: true,
    vertexColors: true,
    transparent: true,
    opacity: 0.95
  });

  const LineSegments = THREE.LineSegments || THREE.Line;
  const line = new LineSegments(trackedLineGeometry, lineMaterial);
  line.frustumCulled = false;
  line.renderOrder = 4;
  line.raycast = () => {};

  const points = new THREE.Points(trackedPointGeometry, pointsMaterial);
  points.frustumCulled = false;
  points.renderOrder = 4;
  points.raycast = () => {};

  const group = new THREE.Group();
  group.name = "walkTrailGroup";
  group.visible = false;
  group.frustumCulled = false;
  group.add(line);
  group.add(points);
  host.world.add(group);

  host.walkTrailGroup = group;
  host.walkTrailLine = line;
  host.walkTrailPoints = points;
  host.walkTrailGeometry = trackedPointGeometry;
  host.walkTrailPointsGeometry = trackedPointGeometry;
  host.walkTrailLineGeometry = trackedLineGeometry;
  host.walkTrailLineMaterial = lineMaterial;
  host.walkTrailPointsMaterial = pointsMaterial;
  host._walkTrailPositions = positions;
  host._walkTrailColors = colors;
  host._walkTrailPositionAttribute = positionAttribute;
  host._walkTrailColorAttribute = colorAttribute;
  host._walkTrailLinePositions = linePositions;
  host._walkTrailLineColors = lineColors;
  host._walkTrailLinePositionAttribute = linePositionAttribute;
  host._walkTrailLineColorAttribute = lineColorAttribute;
  setWalkTrailCount(host, 0);

  const pending = host._walkTrailPendingDetail;
  if (pending) {
    host._walkTrailPendingDetail = null;
    updateWalkTrail(host, pending);
  } else if (
    typeof window !== "undefined" &&
    window.__chronosWalkState &&
    Array.isArray(window.__chronosWalkState.samples) &&
    window.__chronosWalkState.samples.length
  ) {
    updateWalkTrail(host, window.__chronosWalkState);
  }

  return group;
}

export function updateWalkTrail(host, detail) {
  if (!host) return 0;

  const safeDetail = detail && typeof detail === "object" ? detail : {};
  const samples = Array.isArray(safeDetail.samples) ? safeDetail.samples : [];
  const metric = safeDetail.metric === "snr" ? "snr" : "rssi";

  if (!host.walkTrailGroup || !host.walkTrailGeometry) {
    if (host.THREE && host.world) initWalkTrail(host);
  }

  const buffers =
    host.walkTrailGroup && host.walkTrailGeometry ? trailBuffers(host) : null;
  if (!buffers) {
    // Three.js is not ready yet: keep the latest state for init replay
    // while still reporting the pending point count.
    host._walkTrailPendingDetail = safeDetail;
    const pendingCount = validTrailSampleCount(samples);
    setWalkTrailCount(host, pendingCount);
    return pendingCount;
  }

  const THREE = host.THREE;
  const stops = resolveTrailStops(THREE, host);
  let scratch = host._walkTrailScratchColor;
  if (!scratch || typeof scratch.lerpColors !== "function") {
    scratch = new THREE.Color(stops.bad);
    host._walkTrailScratchColor = scratch;
  }

  const pointGeometry = buffers.pointGeometry;
  const positions = buffers.positions;
  const colors = buffers.colors;
  const lineGeometry = buffers.lineGeometry;
  const linePositions = buffers.linePositions;
  const lineColors = buffers.lineColors;
  const hasLineBuffers = Boolean(lineGeometry && linePositions && lineColors);
  const start =
    samples.length > WALK_TRAIL_CAPACITY
      ? samples.length - WALK_TRAIL_CAPACITY
      : 0;
  const rssiRange =
    metric === "rssi" ? rssiRangeOverBuffer(samples.slice(start)) : null;

  const colorForT = (t) => {
    if (t === null) return stops.neutral;
    let fromColor;
    let toColor;
    let local;
    if (t <= 0.5) {
      fromColor = stops.bad;
      toColor = stops.warn;
      local = t * 2;
    } else {
      fromColor = stops.warn;
      toColor = stops.good;
      local = (t - 0.5) * 2;
    }
    const alpha = clamp01(local);
    if (typeof scratch.lerpColors === "function") {
      scratch.lerpColors(fromColor, toColor, alpha);
    } else {
      scratch.r = fromColor.r + (toColor.r - fromColor.r) * alpha;
      scratch.g = fromColor.g + (toColor.g - fromColor.g) * alpha;
      scratch.b = fromColor.b + (toColor.b - fromColor.b) * alpha;
    }
    return scratch;
  };

  let count = 0;
  let segmentVertexCount = 0;
  let prevWrittenIndex = -1;
  let prevSegment = null;
  let prevR = 0;
  let prevG = 0;
  let prevB = 0;
  for (
    let i = start;
    i < samples.length && count < WALK_TRAIL_CAPACITY;
    i += 1
  ) {
    const sample = samples[i];
    if (!isTrailSample(sample)) continue;

    const x = finiteCoord(sample.rx_x);
    const y = finiteCoord(sample.rx_y);
    const zCoord = finiteCoord(sample.rx_z);
    const z = zCoord === null ? 0 : zCoord;
    const zOut = Math.max(0.08, z + 0.08);

    const offset = count * 3;
    positions[offset] = x;
    positions[offset + 1] = y;
    positions[offset + 2] = zOut;

    const t = trailQualityT(sample, metric, rssiRange);
    const color = colorForT(t);
    const r = color.r;
    const g = color.g;
    const b = color.b;
    colors[offset] = r;
    colors[offset + 1] = g;
    colors[offset + 2] = b;

    if (
      hasLineBuffers &&
      prevWrittenIndex >= 0 &&
      segmentVertexCount + 2 <= (WALK_TRAIL_CAPACITY - 1) * 2 &&
      sample.segment === prevSegment
    ) {
      const prevOffset = prevWrittenIndex * 3;
      const lineOffset = segmentVertexCount * 3;
      linePositions[lineOffset] = positions[prevOffset];
      linePositions[lineOffset + 1] = positions[prevOffset + 1];
      linePositions[lineOffset + 2] = positions[prevOffset + 2];
      linePositions[lineOffset + 3] = x;
      linePositions[lineOffset + 4] = y;
      linePositions[lineOffset + 5] = zOut;
      lineColors[lineOffset] = prevR;
      lineColors[lineOffset + 1] = prevG;
      lineColors[lineOffset + 2] = prevB;
      lineColors[lineOffset + 3] = r;
      lineColors[lineOffset + 4] = g;
      lineColors[lineOffset + 5] = b;
      segmentVertexCount += 2;
    }

    prevWrittenIndex = count;
    prevSegment = sample.segment;
    prevR = r;
    prevG = g;
    prevB = b;
    count += 1;
  }

  if (pointGeometry && typeof pointGeometry.setDrawRange === "function") {
    pointGeometry.setDrawRange(0, count);
  }
  if (lineGeometry && typeof lineGeometry.setDrawRange === "function") {
    lineGeometry.setDrawRange(0, segmentVertexCount);
  }
  if (buffers.positionAttribute) buffers.positionAttribute.needsUpdate = true;
  if (buffers.colorAttribute) buffers.colorAttribute.needsUpdate = true;
  if (buffers.linePositionAttribute) buffers.linePositionAttribute.needsUpdate = true;
  if (buffers.lineColorAttribute) buffers.lineColorAttribute.needsUpdate = true;
  if (host.walkTrailGroup) host.walkTrailGroup.visible = count > 0;

  setWalkTrailCount(host, count);
  if (typeof host.requestRender === "function") host.requestRender();
  return count;
}

function disposeTrailGeometry(host, geometry) {
  if (!geometry) return;
  if (typeof host.releaseGeometry === "function") {
    try {
      host.releaseGeometry(geometry);
      return;
    } catch (_error) {
      // Fall through to direct disposal below.
    }
  }
  if (typeof geometry.dispose === "function") geometry.dispose();
}

export function disposeWalkTrail(host) {
  if (!host) return;

  const group = host.walkTrailGroup;
  const geometries = new Set();
  const materials = new Set();

  if (host.walkTrailGeometry) geometries.add(host.walkTrailGeometry);
  if (host.walkTrailPointsGeometry) geometries.add(host.walkTrailPointsGeometry);
  if (host.walkTrailLineGeometry) geometries.add(host.walkTrailLineGeometry);
  if (host.walkTrailLineMaterial) materials.add(host.walkTrailLineMaterial);
  if (host.walkTrailPointsMaterial) {
    materials.add(host.walkTrailPointsMaterial);
  }

  if (group) {
    const children = Array.isArray(group.children) ? group.children : [];
    children.forEach((child) => {
      if (!child) return;
      if (child.geometry) geometries.add(child.geometry);
      if (child.material) materials.add(child.material);
    });
    if (group.parent && typeof group.parent.remove === "function") {
      try {
        group.parent.remove(group);
      } catch (_error) {
        // Ignore removal errors during teardown.
      }
    } else if (host.world && typeof host.world.remove === "function") {
      try {
        host.world.remove(group);
      } catch (_error) {
        // Ignore removal errors during teardown.
      }
    }
  }

  geometries.forEach((geometry) => disposeTrailGeometry(host, geometry));
  materials.forEach((material) => {
    if (material && typeof material.dispose === "function") material.dispose();
  });

  host.walkTrailGroup = null;
  host.walkTrailLine = null;
  host.walkTrailPoints = null;
  host.walkTrailGeometry = null;
  host.walkTrailPointsGeometry = null;
  host.walkTrailLineGeometry = null;
  host.walkTrailLineMaterial = null;
  host.walkTrailPointsMaterial = null;
  host._walkTrailPositions = null;
  host._walkTrailColors = null;
  host._walkTrailPositionAttribute = null;
  host._walkTrailColorAttribute = null;
  host._walkTrailLinePositions = null;
  host._walkTrailLineColors = null;
  host._walkTrailLinePositionAttribute = null;
  host._walkTrailLineColorAttribute = null;
  host._walkTrailScratchColor = null;
  host._walkTrailPendingDetail = null;
  setWalkTrailCount(host, 0);
}
