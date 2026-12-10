import { clamp } from "./shared.js";

// Live 3D walk-test breadcrumb trail for the propagation stage.
// Host-object pattern mirrors three_measure.js / three_fresnel.js: this
// module operates on the host ThreeScene object, reaches Three.js only
// through host.THREE, and parents its group under host.world.
//
// Colors resolve from host.THREE_PALETTE / host.palette when present,
// then from CSS custom properties (--bad / --warn / --good plus the
// design-token aliases), then numeric fallback constants mirroring the
// delta/series tokens. Coordinates use the scene's direct mapping:
// world [x, y, z] becomes Three.js (x, y, z) in a Z-up stage.

const WALK_TRAIL_CAPACITY = 6000;

// Numeric fallbacks mirroring the --delta-bad / --series-warn /
// --delta-good design tokens, used when no palette or CSS value resolves.
const FALLBACK_BAD = 0xf87171;
const FALLBACK_WARN = 0xfbbf24;
const FALLBACK_GOOD = 0x34d399;

const STOP_CSS_NAMES = {
  bad: ["--bad", "--delta-bad", "--red"],
  warn: ["--warn", "--series-warn", "--orange", "--accent-warm"],
  good: ["--good", "--delta-good", "--green"]
};

const STOP_PALETTE_KEYS = {
  bad: ["bad", "deltaBad", "red"],
  warn: ["warn", "warning", "seriesWarn", "orange"],
  good: ["good", "deltaGood", "green"]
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

function resolveTrailStops(THREE, host) {
  const resolveStop = (stop, fallback) =>
    paletteColor(THREE, host, STOP_PALETTE_KEYS[stop]) ||
    cssColor(THREE, STOP_CSS_NAMES[stop]) ||
    new THREE.Color(fallback);
  return {
    bad: resolveStop("bad", FALLBACK_BAD),
    warn: resolveStop("warn", FALLBACK_WARN),
    good: resolveStop("good", FALLBACK_GOOD)
  };
}

function rssiDbmOf(sample) {
  if (!sample) return null;
  const unit = sample.rssi_unit;
  if (sample.rssi_dbm != null && (unit == null || unit === "dBm")) {
    const value = Number(sample.rssi_dbm);
    if (Number.isFinite(value)) return value;
  }
  if (sample.rssi != null && unit === "dBm") {
    const value = Number(sample.rssi);
    if (Number.isFinite(value)) return value;
  }
  return null;
}

function trailQualityT(sample, metric) {
  if (metric === "rssi") {
    const rssiDbm = rssiDbmOf(sample);
    if (rssiDbm !== null) return clamp01((rssiDbm + 85) / 25);
  }
  if (sample && sample.snr_db != null) {
    const snrDb = Number(sample.snr_db);
    if (Number.isFinite(snrDb)) return clamp01((snrDb - 3) / 19);
  }
  return 0;
}

function isTrailSample(sample) {
  return (
    Boolean(sample) &&
    finiteCoord(sample.rx_x) !== null &&
    finiteCoord(sample.rx_y) !== null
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
  const geometry = host.walkTrailGeometry;
  if (!geometry) return null;
  let positionAttribute = host._walkTrailPositionAttribute || null;
  let colorAttribute = host._walkTrailColorAttribute || null;
  if (
    (!positionAttribute || !colorAttribute) &&
    typeof geometry.getAttribute === "function"
  ) {
    positionAttribute = positionAttribute || geometry.getAttribute("position");
    colorAttribute = colorAttribute || geometry.getAttribute("color");
  }
  const positions =
    (positionAttribute && positionAttribute.array) || host._walkTrailPositions || null;
  const colors =
    (colorAttribute && colorAttribute.array) || host._walkTrailColors || null;
  if (!positions || !colors) return null;
  return { geometry, positionAttribute, colorAttribute, positions, colors };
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
  const geometry = new THREE.BufferGeometry();
  const positionAttribute = new THREE.Float32BufferAttribute(positions, 3);
  const colorAttribute = new THREE.Float32BufferAttribute(colors, 3);
  markDynamic(THREE, positionAttribute);
  markDynamic(THREE, colorAttribute);
  geometry.setAttribute("position", positionAttribute);
  geometry.setAttribute("color", colorAttribute);
  geometry.setDrawRange(0, 0);
  const trackedGeometry =
    (typeof host.trackGeometry === "function"
      ? host.trackGeometry(geometry)
      : geometry) || geometry;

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

  const line = new THREE.Line(trackedGeometry, lineMaterial);
  line.frustumCulled = false;
  line.renderOrder = 4;
  line.raycast = () => {};

  const points = new THREE.Points(trackedGeometry, pointsMaterial);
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
  host.walkTrailGeometry = trackedGeometry;
  host.walkTrailLineMaterial = lineMaterial;
  host.walkTrailPointsMaterial = pointsMaterial;
  host._walkTrailPositions = positions;
  host._walkTrailColors = colors;
  host._walkTrailPositionAttribute = positionAttribute;
  host._walkTrailColorAttribute = colorAttribute;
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

  const geometry = buffers.geometry;
  const positions = buffers.positions;
  const colors = buffers.colors;
  const start =
    samples.length > WALK_TRAIL_CAPACITY
      ? samples.length - WALK_TRAIL_CAPACITY
      : 0;

  let count = 0;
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

    const offset = count * 3;
    positions[offset] = x;
    positions[offset + 1] = y;
    positions[offset + 2] = Math.max(0.08, z + 0.08);

    const t = trailQualityT(sample, metric);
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
    colors[offset] = scratch.r;
    colors[offset + 1] = scratch.g;
    colors[offset + 2] = scratch.b;

    count += 1;
  }

  if (typeof geometry.setDrawRange === "function") {
    geometry.setDrawRange(0, count);
  }
  if (buffers.positionAttribute) buffers.positionAttribute.needsUpdate = true;
  if (buffers.colorAttribute) buffers.colorAttribute.needsUpdate = true;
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
  host.walkTrailLineMaterial = null;
  host.walkTrailPointsMaterial = null;
  host._walkTrailPositions = null;
  host._walkTrailColors = null;
  host._walkTrailPositionAttribute = null;
  host._walkTrailColorAttribute = null;
  host._walkTrailScratchColor = null;
  host._walkTrailPendingDetail = null;
  setWalkTrailCount(host, 0);
}
