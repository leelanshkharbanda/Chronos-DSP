import { covThresholds, normalizeCovTier, normalizeHeatMetric } from "./shared.js";

export const COVERAGE_SIZE = 64;
const CELLS = COVERAGE_SIZE ** 2;
const SPEED_OF_LIGHT = 299792458;
const MIN_DISTANCE_M = 0.05;
const EDGE_M = 1e-9;
const DEFAULT_BOUNDS = { minX: -5, minY: -5, maxX: 5, maxY: 5 };
const cache = new Map();
const labels = { rssi: "RSSI", snr: "SNR", sinr: "SINR", shadow: "Loss" };

const finite = (value, fallback = null) => Number.isFinite(value) ? value : fallback;
const validPoint = (pos) => Array.isArray(pos) && pos.length >= 3 && pos.slice(0, 3).every(Number.isFinite);
const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const db = (x) => 10 * Math.log10(x);
const power = (x) => 10 ** (x / 10);
const compareKey = (a, b) => a.key < b.key ? -1 : a.key > b.key ? 1 : 0;

function boundsFor(frame, nodes, walls) {
  const original = frame?.bounds;
  const minX = finite(original?.min?.[0], DEFAULT_BOUNDS.minX);
  const minY = finite(original?.min?.[1], DEFAULT_BOUNDS.minY);
  const maxX = finite(original?.max?.[0], DEFAULT_BOUNDS.maxX);
  const maxY = finite(original?.max?.[1], DEFAULT_BOUNDS.maxY);
  const bounds = { minX: Math.min(minX, maxX), minY: Math.min(minY, maxY),
    maxX: Math.max(minX, maxX), maxY: Math.max(minY, maxY) };
  for (const [x, y] of [...nodes.map((node) => node.pos), ...walls.flatMap((wall) => wall.vertices)]) {
    bounds.minX = Math.min(bounds.minX, x); bounds.maxX = Math.max(bounds.maxX, x);
    bounds.minY = Math.min(bounds.minY, y); bounds.maxY = Math.max(bounds.maxY, y);
  }
  if (bounds.maxX === bounds.minX) { bounds.minX -= 0.5; bounds.maxX += 0.5; }
  if (bounds.maxY === bounds.minY) { bounds.minY -= 0.5; bounds.maxY += 0.5; }
  return bounds;
}

function wallPlane(wall) {
  const vertices = wall.vertices;
  const a = vertices[0];
  for (let i = 1; i + 1 < vertices.length; i += 1) {
    const n = cross(sub(vertices[i], a), sub(vertices[i + 1], a));
    const length = Math.hypot(...n);
    if (length <= 1e-12) continue;
    const normal = n.map((v) => v / length);
    let dominant = 0;
    for (let axis = 1; axis < 3; axis += 1) {
      if (Math.abs(normal[axis]) > Math.abs(normal[dominant])) dominant = axis;
    }
    const [u, v] = [0, 1, 2].filter((axis) => axis !== dominant);
    return { a, normal, u, v, vertices, loss: wall.loss };
  }
  return null;
}

// Closed polygon boundaries count once. A ray lying in the plane or touching
// it at a transmitter/point endpoint is not a through-wall crossing.
function crosses(a, b, wall) {
  const sideA = dot(sub(a, wall.a), wall.normal);
  const sideB = dot(sub(b, wall.a), wall.normal);
  if (Math.abs(sideA) <= EDGE_M || Math.abs(sideB) <= EDGE_M || (sideA < 0) === (sideB < 0)) return false;
  const t = sideA / (sideA - sideB);
  const { u, v, vertices } = wall;
  const x = a[u] + t * (b[u] - a[u]);
  const y = a[v] + t * (b[v] - a[v]);
  let inside = false;
  for (let i = 0, j = vertices.length - 1; i < vertices.length; j = i++) {
    const ax = vertices[j][u], ay = vertices[j][v];
    const bx = vertices[i][u], by = vertices[i][v];
    const dx = bx - ax, dy = by - ay;
    const edgeLength = Math.hypot(dx, dy);
    if (edgeLength > EDGE_M && Math.abs((x - ax) * dy - (y - ay) * dx) <= EDGE_M * edgeLength &&
        x >= Math.min(ax, bx) - EDGE_M && x <= Math.max(ax, bx) + EDGE_M &&
        y >= Math.min(ay, by) - EDGE_M && y <= Math.max(ay, by) + EDGE_M) return true;
    if ((ay > y) !== (by > y) && x < ax + (y - ay) * dx / dy) inside = !inside;
  }
  return inside;
}

export function coverageModel(frame, nodes = frame?.nodes, walls = frame?.walls) {
  const metrics = frame?.metrics ?? frame?.meta ?? {};
  const mode = metrics.link_budget_mode || "absolute";
  const absolute = mode === "absolute";
  const phasePolicy = frame?.spatial_source_policy;
  const sourceMode = phasePolicy?.mode ?? "strongest_direct_estimate";
  const options = {
    mode, unit: absolute ? "dBm" : "relative_linear",
    carrier: finite(metrics.carrier_freq_hz, 2.4e9),
    rxGain: finite(metrics.rx_gain_dbi, 0),
    cable: finite(metrics.cable_loss_db, 2),
    relativeGain: finite(frame?.spatial_global_gain, 1),
    noise: absolute ? (Number.isFinite(metrics.noise_power_dbm) ? power(metrics.noise_power_dbm - 10) : null)
      : finite(frame?.spatial_noise_power),
    noiseModel: absolute ? "thermal_290k_plus_noise_figure" : "configured_awgn_no_thermal_floor",
    receiver: frame?.spatial_receiver_id ?? null,
    sourceMode, servingKey: phasePolicy?.serving_source_key ?? null
  };
  const geometry = (nodes || []).filter((n) => validPoint(n.pos));
  const polygons = (walls || []).filter((w) => Array.isArray(w.vertices) && w.vertices.length >= 3 &&
    w.vertices.every(validPoint)).map((w) => ({
    vertices: w.vertices,
    material: w.material,
    loss: finite(w.transmission_loss_db, finite(w.loss_db, 10))
  }));
  const byId = new Map((phasePolicy?.sources ?? []).map((source) => [String(source.node_id), source]));
  const sources = geometry.filter((node) => node.type === "tx").map((node) => {
    const id = String(node.id);
    const explicit = byId.get(id);
    return {
      id, key: explicit?.key ?? id, pos: node.pos,
      txPower: finite(explicit?.tx_power_dbm, finite(metrics.tx_power_dbm, 10)),
      gain: finite(explicit?.tx_gain_dbi, finite(metrics.tx_gain_dbi, 0)),
      phase: finite(explicit?.phase_rad, 0)
    };
  }).sort(compareKey);
  const bounds = boundsFor(frame, geometry, polygons);
  const channel = frame?.spatial_channel_model ?? "geometric";
  const compatiblePolicy = !phasePolicy || (byId.size === sources.length &&
    sources.every((source) => byId.has(source.id)) && sources.some((source) => source.key === options.servingKey) &&
    ["independent", "synchronized_shared"].includes(sourceMode));
  const available = Boolean(frame) && channel === "geometric" && ["absolute", "normalized", "physical"].includes(mode) &&
    options.carrier > 0 && compatiblePolicy && sources.length > 0;
  const reason = !compatiblePolicy ? "Source bindings no longer match this scene." :
    channel !== "geometric" ? "Floor estimate requires the geometric channel." :
    !sources.length ? "No transmitter is available." : available ? null : "Floor estimate unavailable.";
  const boundsKey = Object.values(bounds).join(",");
  return {
    ...options, absolute, sources, bounds, boundsKey, available, reason,
    walls: polygons.map(wallPlane).filter(Boolean),
    key: JSON.stringify([bounds, sources, polygons, options, channel, compatiblePolicy])
  };
}

function ratio(signal, denominator, empty) {
  if (!(signal > 0)) return [null, "no_desired_signal"];
  if (denominator === null) return [null, "noise_unreported"];
  if (denominator === 0) return [null, empty];
  return [db(signal) - db(denominator), "finite"];
}

export function floorPoint(model, point) {
  if (!model.available || !validPoint(point)) return null;
  const wavelength = SPEED_OF_LIGHT / model.carrier;
  const direct = model.sources.map((source, index) => {
    const rawDistance = Math.hypot(point[0] - source.pos[0], point[1] - source.pos[1], point[2] - source.pos[2]);
    const distance = Math.max(rawDistance, MIN_DISTANCE_M);
    let wallLoss = 0, wallCount = 0;
    for (const wall of model.walls) {
      if (crosses(source.pos, point, wall)) { wallLoss += wall.loss; wallCount += 1; }
    }
    const fspl = 20 * Math.log10(4 * Math.PI * distance / wavelength);
    const pathLoss = model.mode === "normalized" ? 20 * Math.log10(distance) : fspl;
    const antennas = model.mode === "normalized" ? 0 : source.gain + model.rxGain;
    const samplePower = power(source.txPower - 10 + antennas - pathLoss - wallLoss -
      (model.absolute ? model.cable : 0)) * (model.absolute ? 1 : model.relativeGain ** 2);
    // Reducing distance first keeps the static phase numerically bounded.
    const phase = -2 * Math.PI * ((rawDistance % wavelength) / wavelength) + source.phase;
    return { id: source.id, key: source.key, index, distance: rawDistance, wallLoss, wallCount,
      samplePower, phase, pathLoss };
  });
  const strongest = direct.reduce((best, source) => source.samplePower > best.samplePower ? source : best);
  const serving = model.servingKey ? direct.find((source) => source.key === model.servingKey) : null;
  const reference = serving ?? strongest;
  let signal = reference.samplePower, interference = null;
  if (model.sourceMode === "synchronized_shared") {
    let real = 0, imaginary = 0, totalAmp = 0;
    for (const source of direct) {
      const amp = Math.sqrt(source.samplePower);
      real += amp * Math.cos(source.phase);
      imaginary += amp * Math.sin(source.phase);
      totalAmp += amp;
    }
    const magnitude = Math.hypot(real, imaginary);
    signal = magnitude <= totalAmp * 1e-12 ? 0 : magnitude ** 2;
    interference = 0;
  } else if (model.sourceMode === "independent") {
    interference = direct.reduce((sum, source) => source.key === serving.key ? sum : sum + source.samplePower, 0);
  }
  const [snrDb, snrState] = ratio(signal, model.noise, "no_noise");
  const [sinrDb, sinrState] = interference === null ? [null, "no_interference_policy"]
    : ratio(signal, model.noise === null ? null : model.noise + interference, "no_interference_or_noise");
  const rssi = model.absolute ? (signal > 0 ? 10 + db(signal) : null) : signal;
  return { rssi, unit: model.unit, signal, interference, noise: model.noise, noiseModel: model.noiseModel,
    snrDb, snrState, sinrDb, sinrState, serving, strongest, reference, shadow: reference.pathLoss + reference.wallLoss };
}

function descriptor(model, metric, tier) {
  const thresholds = covThresholds(tier);
  const unit = metric === "rssi" ? model.unit : "dB";
  const threshold = metric === "rssi" ? (model.absolute ? thresholds.rssiDbm : null)
    : ["snr", "sinr"].includes(metric) ? thresholds.snrDb : null;
  return { label: labels[metric], unit, threshold, thresholdLabel: threshold !== null ? `${labels[metric]} ≥ ${threshold} ${unit}` : null };
}

export function metricAt(point, metric) {
  if (!point) return null;
  if (metric === "snr") return point.snrDb;
  if (metric === "sinr") return point.sinrDb;
  return point[metric];
}

export function coverageGrid(model, requestedMetric, requestedTier) {
  const metric = normalizeHeatMetric(requestedMetric);
  const tier = normalizeCovTier(requestedTier);
  const key = JSON.stringify([model.key, metric, tier]);
  if (cache.has(key)) return cache.get(key);

  const desc = descriptor(model, metric, tier);
  const { minX, minY, maxX, maxY } = model.bounds;
  const values = new Float64Array(CELLS).fill(NaN);
  const above = new Uint8Array(CELLS);
  const contour = new Uint8Array(CELLS);
  const handoff = new Uint8Array(CELLS);
  const strongest = new Int16Array(CELLS).fill(-1);
  let covered = 0, finiteCount = 0, peak = -Infinity, floor = Infinity;
  if (model.available) {
    for (let row = 0; row < COVERAGE_SIZE; row += 1) {
      const y = row === COVERAGE_SIZE - 1 ? maxY : minY + (maxY - minY) * row / (COVERAGE_SIZE - 1);
      for (let col = 0; col < COVERAGE_SIZE; col += 1) {
        const x = col === COVERAGE_SIZE - 1 ? maxX : minX + (maxX - minX) * col / (COVERAGE_SIZE - 1);
        const i = row * COVERAGE_SIZE + col;
        const point = floorPoint(model, [x, y, 0]);
        const value = metricAt(point, metric);
        strongest[i] = point.strongest.index;
        if (metric === "shadow" ? point.reference.wallCount > 0 : desc.threshold !== null && value !== null && value >= desc.threshold) {
          above[i] = 1;
          covered += 1;
        }
        if (value !== null) {
          values[i] = value;
          finiteCount += 1;
          floor = Math.min(floor, value);
          peak = Math.max(peak, value);
        }
      }
    }
  }
  let contourCount = 0, handoffCount = 0;
  if (model.available) {
    for (let i = 0; i < CELLS; i += 1) {
      const col = i % COVERAGE_SIZE, row = Math.floor(i / COVERAGE_SIZE);
      if (desc.threshold !== null && above[i] &&
          ((col > 0 && !above[i - 1]) || (col + 1 < COVERAGE_SIZE && !above[i + 1]) ||
           (row > 0 && !above[i - COVERAGE_SIZE]) || (row + 1 < COVERAGE_SIZE && !above[i + COVERAGE_SIZE]))) {
        contour[i] = 1;
        contourCount += 1;
      }
      if ((col + 1 < COVERAGE_SIZE && strongest[i] !== strongest[i + 1]) ||
          (row + 1 < COVERAGE_SIZE && strongest[i] !== strongest[i + COVERAGE_SIZE])) {
        handoff[i] = 1;
        handoffCount += 1;
      }
    }
  }
  const coverage = finiteCount && (metric === "shadow" || desc.threshold !== null) ? 100 * covered / CELLS : null;
  const grid = { ...desc, key, metric, tier, bounds: model.bounds, boundsKey: model.boundsKey,
    values, contour, handoff, strongest, contourCount, handoffCount, coverage, finiteCount,
    peak: finite(peak), floor: finite(floor), mode: model.mode, sourceMode: model.sourceMode,
    receiver: model.receiver, servingKey: model.servingKey, available: model.available, reason: model.reason };
  if (cache.size >= 4) cache.delete(cache.keys().next().value);
  cache.set(key, grid);
  return grid;
}

// Model and Three store +Y upwards. Canvas paints +Y at the top, so only its
// raster adapter reverses rows. Picking and cell identity remain in world order.
export function coveragePixelIndex(i, stage) {
  return stage === "canvas"
    ? (COVERAGE_SIZE - 1 - Math.floor(i / COVERAGE_SIZE)) * COVERAGE_SIZE + i % COVERAGE_SIZE : i;
}

export function coverageCompatible(a, b) {
  return Boolean(a && b && ["metric", "tier", "boundsKey", "unit", "mode", "sourceMode", "receiver", "servingKey"]
    .every((field) => a[field] === b[field]));
}

export function floorProbeText(model, point, metric) {
  if (!point) return "Floor estimate unavailable.";
  const details = descriptor(model, metric, "nominal");
  const value = metricAt(point, metric);
  const shown = value === null ? "unavailable" : `${formatCoverage(value, details.unit)} ${details.unit}`;
  const serving = point.serving ? `Serving ${point.serving.id} · ` : "";
  return `Floor estimate ${details.label} ${shown} · ${serving}strongest ${point.strongest.id} · ${point.reference.distance.toFixed(1)} m · ${point.reference.wallCount}w`;
}

export function formatCoverage(value, unit) {
  return unit === "relative_linear" ? value.toPrecision(3) : value.toFixed(1);
}
