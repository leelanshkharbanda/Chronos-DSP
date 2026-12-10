import { clamp } from "./shared.js";

// First Fresnel zone (60% ellipsoid) for the 3D propagation stage.
// Extracted as a zero-bundler ESM module; operates on the host ThreeScene object,
// following the host-object pattern of three_pulses.js / three_heatmap.js.

export function fresnelRadius(lambda, d, t, fraction = 0.6) {
  const lam = Number(lambda);
  const distance = Number(d);
  const frac = Number(fraction);
  const clampedT = clamp(Number(t), 0, 1);
  if (!Number.isFinite(lam) || !Number.isFinite(distance) || !Number.isFinite(frac)) return 0;
  if (lam <= 0 || distance <= 0 || frac <= 0) return 0;
  return frac * Math.sqrt(Math.max(0, lam * distance * clampedT * (1 - clampedT)));
}

function toVec3(p) {
  if (!p) return { x: 0, y: 0, z: 0 };
  if (Array.isArray(p)) {
    return { x: Number(p[0]) || 0, y: Number(p[1]) || 0, z: Number(p[2]) || 0 };
  }
  if (typeof p === "object") {
    if ("x" in p || "y" in p || "z" in p) {
      return { x: Number(p.x) || 0, y: Number(p.y) || 0, z: Number(p.z) || 0 };
    }
    if (p.pos) return toVec3(p.pos);
  }
  return { x: 0, y: 0, z: 0 };
}

export function clearanceForPoint(p, tx, rx, lambda) {
  const point = toVec3(p);
  const a = toVec3(tx);
  const b = toVec3(rx);
  const lam = Number(lambda);

  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const dz = b.z - a.z;
  const lenSq = dx * dx + dy * dy + dz * dz;
  const d = Math.sqrt(lenSq);

  if (!Number.isFinite(lam) || lam <= 0 || !Number.isFinite(d) || d < 1e-6) {
    return { t: 0, rho: 0, r60: 0, q: null, d, lambda: lam, inRange: false, valid: false };
  }

  let t = ((point.x - a.x) * dx + (point.y - a.y) * dy + (point.z - a.z) * dz) / lenSq;
  if (!Number.isFinite(t)) t = 0;
  const clampedT = clamp(t, 0, 1);

  const closestX = a.x + dx * clampedT;
  const closestY = a.y + dy * clampedT;
  const closestZ = a.z + dz * clampedT;
  const rho = Math.hypot(point.x - closestX, point.y - closestY, point.z - closestZ);
  const r60 = fresnelRadius(lam, d, clampedT, 0.6);
  const inRange = t > 0.02 && t < 0.98;
  const q = inRange && r60 > 1e-12 ? rho / r60 : null;

  return { t, clampedT, rho, r60, q, d, lambda: lam, inRange, valid: true };
}

function firstNodeOfType(nodes, type) {
  const list = nodes || [];
  for (let i = 0; i < list.length; i += 1) {
    const node = list[i];
    if (node && node.type === type && node.pos) return node;
  }
  return null;
}

function collectWallSamplePoints(walls) {
  const points = [];
  (walls || []).forEach((wall) => {
    const vertices = (wall && wall.vertices) || [];
    if (!vertices || vertices.length < 1) return;
    const pts = vertices.map((v) => toVec3(v));

    // Wall vertices.
    pts.forEach((pt) => points.push(pt));

    // Edge midpoints + quarter points (edge subdivisions).
    for (let i = 0; i < pts.length; i += 1) {
      const a = pts[i];
      const b = pts[(i + 1) % pts.length];
      for (const f of [0.25, 0.5, 0.75]) {
        points.push({
          x: a.x + (b.x - a.x) * f,
          y: a.y + (b.y - a.y) * f,
          z: a.z + (b.z - a.z) * f
        });
      }
    }

    // Centroid.
    if (pts.length) {
      let cx = 0;
      let cy = 0;
      let cz = 0;
      pts.forEach((pt) => {
        cx += pt.x;
        cy += pt.y;
        cz += pt.z;
      });
      cx /= pts.length;
      cy /= pts.length;
      cz /= pts.length;
      points.push({ x: cx, y: cy, z: cz });

      // Face subdivisions: fan triangles from centroid, sampled at their
      // centroids and edge midpoints (covers interior obstruction).
      for (let i = 0; i < pts.length; i += 1) {
        const a = pts[i];
        const b = pts[(i + 1) % pts.length];
        const fx = (cx + a.x + b.x) / 3;
        const fy = (cy + a.y + b.y) / 3;
        const fz = (cz + a.z + b.z) / 3;
        points.push({ x: fx, y: fy, z: fz });
        points.push({ x: (cx + a.x) / 2, y: (cy + a.y) / 2, z: (cz + a.z) / 2 });
        points.push({ x: (cx + b.x) / 2, y: (cy + b.y) / 2, z: (cz + b.z) / 2 });
      }
    }
  });
  return points;
}

function subVec(a, b) {
  return { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z };
}

function dotVec(a, b) {
  return a.x * b.x + a.y * b.y + a.z * b.z;
}

function wallPolygonNormal(pts) {
  // Newell's method over the closed polygon loop.
  let nx = 0;
  let ny = 0;
  let nz = 0;
  for (let i = 0; i < pts.length; i += 1) {
    const a = pts[i];
    const b = pts[(i + 1) % pts.length];
    nx += (a.y - b.y) * (a.z + b.z);
    ny += (a.z - b.z) * (a.x + b.x);
    nz += (a.x - b.x) * (a.y + b.y);
  }
  const len = Math.hypot(nx, ny, nz);
  if (!Number.isFinite(len) || len <= 1e-12) return null;
  return { x: nx / len, y: ny / len, z: nz / len };
}

function pointInTriangleBarycentric(p, a, b, c) {
  const v0 = subVec(b, a);
  const v1 = subVec(c, a);
  const v2 = subVec(p, a);
  const dot00 = dotVec(v0, v0);
  const dot01 = dotVec(v0, v1);
  const dot11 = dotVec(v1, v1);
  const dot02 = dotVec(v0, v2);
  const dot12 = dotVec(v1, v2);
  const denom = dot00 * dot11 - dot01 * dot01;
  if (!Number.isFinite(denom) || Math.abs(denom) <= 1e-18) return false;
  const invDenom = 1 / denom;
  const u = (dot11 * dot02 - dot01 * dot12) * invDenom;
  const v = (dot00 * dot12 - dot01 * dot02) * invDenom;
  const eps = 1e-9;
  return u >= -eps && v >= -eps && u + v <= 1 + eps;
}

function pointInWallPolygon(point, pts) {
  // Fan-triangulation point-in-polygon test from the first vertex.
  if (!pts || pts.length < 3) return false;
  for (let i = 1; i < pts.length - 1; i += 1) {
    if (pointInTriangleBarycentric(point, pts[0], pts[i], pts[i + 1])) return true;
  }
  return false;
}

function segmentIntersectsWallPolygon(tx, rx, pts) {
  if (!pts || pts.length < 3) return false;
  const normal = wallPolygonNormal(pts);
  if (!normal) return false;
  const dir = subVec(rx, tx);
  const denom = dotVec(dir, normal);
  if (!Number.isFinite(denom) || Math.abs(denom) <= 1e-12) return false;
  // Intersect TX -> RX with the wall plane; keep t strictly inside (0.02, 0.98).
  const t = dotVec(subVec(pts[0], tx), normal) / denom;
  if (!Number.isFinite(t) || !(t > 0.02 && t < 0.98)) return false;
  const hit = {
    x: tx.x + dir.x * t,
    y: tx.y + dir.y * t,
    z: tx.z + dir.z * t
  };
  return pointInWallPolygon(hit, pts);
}

// Closest points between TX->RX segment and a wall edge segment (C->D).
// Returns { distance, tLos } where tLos parameterises the TX->RX segment.
function segmentSegmentClosest(p1, q1, p2, q2) {
  const d1 = subVec(q1, p1);
  const d2 = subVec(q2, p2);
  const r = subVec(p1, p2);
  const a = dotVec(d1, d1);
  const e = dotVec(d2, d2);
  const f = dotVec(d2, r);
  let s = 0;
  let t = 0;
  const eps = 1e-12;
  if (a <= eps && e <= eps) {
    s = 0;
    t = 0;
  } else if (a <= eps) {
    s = 0;
    t = clamp(f / e, 0, 1);
  } else {
    const c = dotVec(d1, r);
    if (e <= eps) {
      t = 0;
      s = clamp(-c / a, 0, 1);
    } else {
      const b = dotVec(d1, d2);
      const denom = a * e - b * b;
      s = denom > eps ? clamp((b * f - c * e) / denom, 0, 1) : 0;
      t = (b * s + f) / e;
      if (t < 0) {
        t = 0;
        s = clamp(-c / a, 0, 1);
      } else if (t > 1) {
        t = 1;
        s = clamp((b - c) / a, 0, 1);
      }
    }
  }
  const c1 = { x: p1.x + d1.x * s, y: p1.y + d1.y * s, z: p1.z + d1.z * s };
  const c2 = { x: p2.x + d2.x * t, y: p2.y + d2.y * t, z: p2.z + d2.z * t };
  const distance = Math.hypot(c1.x - c2.x, c1.y - c2.y, c1.z - c2.z);
  return { distance, tLos: s };
}

function wallEdgeMinQ(tx, rx, lambda, walls) {
  const a = toVec3(tx);
  const b = toVec3(rx);
  const lam = Number(lambda);
  const d = Math.hypot(b.x - a.x, b.y - a.y, b.z - a.z);
  if (!Number.isFinite(lam) || lam <= 0 || !Number.isFinite(d) || d < 1e-6) return null;
  let minQ = null;
  (walls || []).forEach((wall) => {
    const pts = ((wall && wall.vertices) || []).map((v) => toVec3(v));
    if (pts.length < 2) return;
    for (let i = 0; i < pts.length; i += 1) {
      const c = pts[i];
      const ePt = pts[(i + 1) % pts.length];
      const closest = segmentSegmentClosest(a, b, c, ePt);
      if (!Number.isFinite(closest.distance) || !Number.isFinite(closest.tLos)) continue;
      if (!(closest.tLos > 0.02 && closest.tLos < 0.98)) continue;
      const r60 = fresnelRadius(lam, d, closest.tLos, 0.6);
      if (!(r60 > 1e-12)) continue;
      const q = closest.distance / r60;
      if (minQ == null || q < minQ) minQ = q;
    }
  });
  return minQ;
}

function minClearanceQ(txPos, rxPos, lambda, walls) {
  const a = toVec3(txPos);
  const b = toVec3(rxPos);
  // Exact TX->RX segment vs wall polygon test first: any intersection blocks.
  const wallList = walls || [];
  for (let wi = 0; wi < wallList.length; wi += 1) {
    const pts = ((wallList[wi] && wallList[wi].vertices) || []).map((v) => toVec3(v));
    if (segmentIntersectsWallPolygon(a, b, pts)) return 0;
  }

  const samples = collectWallSamplePoints(wallList);
  let minQ = null;
  for (let i = 0; i < samples.length; i += 1) {
    const result = clearanceForPoint(samples[i], txPos, rxPos, lambda);
    if (result.q == null) continue;
    if (minQ == null || result.q < minQ) minQ = result.q;
  }

  // Exact segment-to-edge distance catches narrow walls crossing the 60%
  // Fresnel zone between sample points (grazed: 0 < minQ < 1).
  const edgeQ = wallEdgeMinQ(a, b, lambda, wallList);
  if (edgeQ != null && (minQ == null || edgeQ < minQ)) minQ = edgeQ;

  return minQ;
}

function fresnelColorsFor(host, colors) {
  const source = colors || host.fresnelColors || host.SCENE3D_COLORS || {};
  return {
    clear: source.statistical,
    grazed: source.reflection,
    blocked: source.transmission,
    fallback: source.los
  };
}

function tintHexForMinQ(host, minQ) {
  const palette = fresnelColorsFor(host, host.fresnelColors);
  let colorHex;
  if (minQ == null) colorHex = palette.clear;
  else if (minQ <= 0.05) colorHex = palette.blocked;
  else if (minQ < 1) colorHex = palette.grazed;
  else colorHex = palette.clear;
  if (colorHex == null || !Number.isFinite(Number(colorHex))) colorHex = palette.fallback;
  const hex = Number(colorHex);
  return Number.isFinite(hex) ? hex : 0;
}

function applyTintToMaterial(mat, hex, opacity) {
  if (!mat) return;
  if (mat.color && typeof mat.color.setHex === "function") {
    mat.color.setHex(hex);
  }
  mat.opacity = opacity;
}

function tintFresnelEntry(host, entry, minQ) {
  const hex = tintHexForMinQ(host, minQ);
  if (!entry) return hex;
  applyTintToMaterial(entry.mat, hex, 0.14);
  applyTintToMaterial(entry.wireMat, hex, 0.32);
  if (entry.mesh && entry.mesh.material && entry.mesh.material !== entry.mat) {
    applyTintToMaterial(entry.mesh.material, hex, 0.14);
  }
  if (entry.wireMesh && entry.wireMesh.material && entry.wireMesh.material !== entry.wireMat) {
    applyTintToMaterial(entry.wireMesh.material, hex, 0.32);
  }
  return hex;
}

function applyFresnelTint(host, minQ) {
  const entries = host.fresnelEntries instanceof Map ? Array.from(host.fresnelEntries.values()) : [];
  const entry = entries.length ? entries[0] : null;
  let hex;
  if (entry) {
    hex = tintFresnelEntry(host, entry, minQ);
  } else {
    hex = tintHexForMinQ(host, minQ);
    applyTintToMaterial(host.fresnelMesh && host.fresnelMesh.material, hex, 0.14);
    applyTintToMaterial(host.fresnelWireMesh && host.fresnelWireMesh.material, hex, 0.32);
  }
  host.fresnelMinQ = minQ;
  return hex;
}

function fresnelInitialHex(host) {
  const palette = fresnelColorsFor(host, host.fresnelColors);
  const clearHex = Number(palette.clear);
  if (Number.isFinite(clearHex)) return clearHex;
  const fallbackHex = Number(palette.fallback);
  return Number.isFinite(fallbackHex) ? fallbackHex : 0;
}

function createFresnelEntry(THREE, host) {
  const initialColor = fresnelInitialHex(host);
  const mat = new THREE.MeshBasicMaterial({
    color: initialColor,
    transparent: true,
    opacity: 0.14,
    depthWrite: false,
    side: THREE.DoubleSide
  });
  const mesh = new THREE.Mesh(undefined, mat);
  mesh.renderOrder = 3;
  mesh.frustumCulled = false;
  mesh.visible = false;
  const wireMat = new THREE.MeshBasicMaterial({
    color: initialColor,
    transparent: true,
    opacity: 0.32,
    depthWrite: false,
    side: THREE.DoubleSide,
    wireframe: true
  });
  const wireMesh = new THREE.Mesh(undefined, wireMat);
  wireMesh.renderOrder = 3;
  wireMesh.frustumCulled = false;
  wireMesh.visible = false;
  return { mesh, wireMesh, mat, wireMat, hash: "" };
}

function disposeFresnelEntry(host, entry) {
  if (!entry) return;
  const geometries = new Set();
  const materials = new Set();
  const meshes = [entry.mesh, entry.wireMesh];
  meshes.forEach((mesh) => {
    if (!mesh) return;
    if (host.fresnelGroup && typeof host.fresnelGroup.remove === "function") {
      try {
        host.fresnelGroup.remove(mesh);
      } catch (_error) {
        // Ignore removal errors during teardown.
      }
    } else if (host.world && typeof host.world.remove === "function") {
      try {
        host.world.remove(mesh);
      } catch (_error) {
        // Ignore removal errors during teardown.
      }
    }
    if (mesh.geometry) geometries.add(mesh.geometry);
    if (mesh.material) materials.add(mesh.material);
  });
  if (entry.mat) materials.add(entry.mat);
  if (entry.wireMat) materials.add(entry.wireMat);
  geometries.forEach((geometry) => {
    if (host.releaseGeometry) host.releaseGeometry(geometry);
    else if (geometry.dispose) geometry.dispose();
  });
  materials.forEach((material) => {
    if (material && material.dispose) material.dispose();
  });
}

function syncFresnelLegacyPointers(host, preferredEntry) {
  let entry = preferredEntry || null;
  if (!entry && host.fresnelEntries instanceof Map && host.fresnelEntries.size > 0) {
    entry = host.fresnelEntries.values().next().value || null;
  }
  host.fresnelMesh = entry ? entry.mesh : null;
  host.fresnelWireMesh = entry ? entry.wireMesh : null;
  if (host.materials && typeof host.materials === "object") {
    if (entry) {
      host.materials.fresnel = entry.mat;
      host.materials.fresnelWire = entry.wireMat;
    } else {
      // Delete rather than null: ThreeScene.destroyed() iterates
      // Object.values(host.materials) calling .dispose() on each entry.
      delete host.materials.fresnel;
      delete host.materials.fresnelWire;
      delete host.materials.fresnelRing;
    }
  }
  return entry;
}

function buildFresnelGeometry(THREE, txPos, rxPos, lambda) {
  const rings = 28;
  const segments = 36;
  const a = toVec3(txPos);
  const b = toVec3(rxPos);
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const dz = b.z - a.z;
  const d = Math.hypot(dx, dy, dz);
  const axis = { x: dx / d, y: dy / d, z: dz / d };

  // Orthonormal basis perpendicular to the TX->RX axis.
  const helper = Math.abs(axis.z) < 0.9 ? { x: 0, y: 0, z: 1 } : { x: 1, y: 0, z: 0 };
  let ux = helper.y * axis.z - helper.z * axis.y;
  let uy = helper.z * axis.x - helper.x * axis.z;
  let uz = helper.x * axis.y - helper.y * axis.x;
  const uLen = Math.hypot(ux, uy, uz) || 1;
  ux /= uLen;
  uy /= uLen;
  uz /= uLen;
  const vx = axis.y * uz - axis.z * uy;
  const vy = axis.z * ux - axis.x * uz;
  const vz = axis.x * uy - axis.y * ux;

  const positions = [];
  const indices = [];

  for (let ring = 0; ring <= rings; ring += 1) {
    const t = ring / rings;
    const cx = a.x + dx * t;
    const cy = a.y + dy * t;
    const cz = a.z + dz * t;
    const radius = fresnelRadius(lambda, d, t, 0.6);
    for (let seg = 0; seg <= segments; seg += 1) {
      const angle = (seg / segments) * Math.PI * 2;
      const cosA = Math.cos(angle);
      const sinA = Math.sin(angle);
      positions.push(
        cx + (ux * cosA + vx * sinA) * radius,
        cy + (uy * cosA + vy * sinA) * radius,
        cz + (uz * cosA + vz * sinA) * radius
      );
    }
  }

  const row = segments + 1;
  for (let ring = 0; ring < rings; ring += 1) {
    for (let seg = 0; seg < segments; seg += 1) {
      const i0 = ring * row + seg;
      const i1 = i0 + 1;
      const i2 = i0 + row;
      const i3 = i2 + 1;
      indices.push(i0, i2, i1, i1, i2, i3);
    }
  }

  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
  geometry.setIndex(indices);
  geometry.computeVertexNormals();
  return geometry;
}

export function buildFresnel(host, colors) {
  const THREE = host && host.THREE;
  if (!THREE || !host.world) return;
  host.fresnelColors = colors || host.fresnelColors || null;

  if (!host.fresnelGroup) {
    host.fresnelGroup = new THREE.Group();
    host.fresnelGroup.frustumCulled = false;
    host.world.add(host.fresnelGroup);
  } else {
    host.fresnelGroup.frustumCulled = false;
  }

  if (!(host.fresnelEntries instanceof Map)) {
    host.fresnelEntries = new Map();
  }

  const state = host.fresnelOn === true || host.fresnelOn === "on";
  const datasetOn = (() => {
    try {
      const dataset = host.el && host.el.dataset ? host.el.dataset : (typeof document !== "undefined" && document.documentElement ? document.documentElement.dataset : null);
      return dataset && dataset.chronosFresnel === "on";
    } catch (_error) {
      return false;
    }
  })();
  host.fresnelOn = state || datasetOn ? true : host.fresnelOn === true;
  if (host.fresnelGroup) host.fresnelGroup.visible = Boolean(host.fresnelOn);
  host.fresnelHash = "";
  host.fresnelMinQ = null;
  host.fresnelCount = 0;
  syncFresnelLegacyPointers(host, null);
}

function previewPosFor(previewPosById, node) {
  if (!node || !previewPosById) return node && node.pos;
  const get = (key) => (typeof previewPosById.get === "function" ? previewPosById.get(key) : previewPosById[key]);
  const override = get(node.id) ?? get(String(node.id)) ?? get(node.type);
  return override != null ? override : node.pos;
}

export function updateFresnel(host, previewPositions) {
  const THREE = host && host.THREE;
  if (!THREE || !host.world || !host.fresnelGroup) return;
  if (!(host.fresnelEntries instanceof Map)) {
    host.fresnelEntries = new Map();
  }

  const frame = host.lastFrame || host.frame;
  if (!frame) {
    host.fresnelGroup.visible = false;
    host.fresnelEntries.forEach((entry) => {
      if (entry.mesh) entry.mesh.visible = false;
      if (entry.wireMesh) entry.wireMesh.visible = false;
    });
    if (host.fresnelMesh) host.fresnelMesh.visible = false;
    if (host.fresnelWireMesh) host.fresnelWireMesh.visible = false;
    host.fresnelCount = 0;
    host.fresnelHash = "";
    if (typeof document !== "undefined") {
      document.documentElement.dataset.chronosFresnelCount = "0";
    }
    return;
  }

  const nodes = frame.nodes || [];
  const txNodes = nodes.filter((n) => n && n.type === "tx");
  const rx = firstNodeOfType(nodes, "rx");
  const activeTxIds = new Set(txNodes.map((n) => String(n.id)));

  // Prune entries for removed transmitters even when Fresnel is hidden,
  // so stale geometry/materials are not retained while toggled off.
  Array.from(host.fresnelEntries.keys()).forEach((txId) => {
    if (!activeTxIds.has(txId)) {
      disposeFresnelEntry(host, host.fresnelEntries.get(txId));
      host.fresnelEntries.delete(txId);
    }
  });

  if (!host.fresnelOn || !rx || txNodes.length === 0) {
    host.fresnelGroup.visible = false;
    host.fresnelEntries.forEach((entry) => {
      if (entry.mesh) entry.mesh.visible = false;
      if (entry.wireMesh) entry.wireMesh.visible = false;
    });
    if (host.fresnelMesh) host.fresnelMesh.visible = false;
    if (host.fresnelWireMesh) host.fresnelWireMesh.visible = false;
    host.fresnelCount = 0;
    host.fresnelHash = "";
    if (typeof document !== "undefined") {
      document.documentElement.dataset.chronosFresnelCount = "0";
    }
    return;
  }

  host.fresnelGroup.visible = true;

  const metrics = frame.metrics || frame.meta || {};
  const carrierFreqHz = Number.isFinite(metrics.carrier_freq_hz) ? metrics.carrier_freq_hz : 2.4e9;
  const lambda = 299792458 / carrierFreqHz;
  const rxPos = toVec3(previewPosFor(previewPositions, rx));
  const walls = frame.walls || [];
  let visibleCount = 0;
  let firstEntry = null;
  let firstMinQ = null;
  let firstHash = "";

  txNodes.forEach((tx) => {
    const txId = String(tx.id);
    activeTxIds.add(txId);
    const txPos = toVec3(previewPosFor(previewPositions, tx));
    const d = Math.hypot(rxPos.x - txPos.x, rxPos.y - txPos.y, rxPos.z - txPos.z);
    if (!Number.isFinite(d) || d < 1e-6) {
      const staleEntry = host.fresnelEntries.get(txId);
      if (staleEntry) {
        if (staleEntry.mesh) staleEntry.mesh.visible = false;
        if (staleEntry.wireMesh) staleEntry.wireMesh.visible = false;
      }
      return;
    }

    let entry = host.fresnelEntries.get(txId);
    if (!entry) {
      entry = createFresnelEntry(THREE, host);
      host.fresnelEntries.set(txId, entry);
      host.fresnelGroup.add(entry.mesh);
      host.fresnelGroup.add(entry.wireMesh);
    }

    const hash = [txPos.x, txPos.y, txPos.z, rxPos.x, rxPos.y, rxPos.z, carrierFreqHz].join("|");
    const needsGeometry = hash !== entry.hash || !entry.mesh.geometry || entry.mesh.geometry !== entry.wireMesh.geometry;
    if (needsGeometry) {
      const geometry = buildFresnelGeometry(THREE, txPos, rxPos, lambda);
      const tracked = host.trackGeometry ? host.trackGeometry(geometry) : geometry;
      const oldGeometries = new Set();
      if (entry.mesh.geometry) oldGeometries.add(entry.mesh.geometry);
      if (entry.wireMesh.geometry) oldGeometries.add(entry.wireMesh.geometry);
      entry.mesh.geometry = tracked;
      entry.wireMesh.geometry = tracked;
      oldGeometries.forEach((oldGeometry) => {
        if (oldGeometry && oldGeometry !== tracked) {
          if (host.releaseGeometry) host.releaseGeometry(oldGeometry);
          else if (oldGeometry.dispose) oldGeometry.dispose();
        }
      });
      entry.hash = hash;
    }

    const minQ = minClearanceQ(txPos, rxPos, lambda, walls);
    tintFresnelEntry(host, entry, minQ);
    entry.mesh.visible = true;
    entry.wireMesh.visible = true;
    visibleCount += 1;

    if (!firstEntry) {
      firstEntry = entry;
      firstMinQ = minQ;
      firstHash = hash;
    }
  });

  Array.from(host.fresnelEntries.keys()).forEach((txId) => {
    if (!activeTxIds.has(txId)) {
      const entry = host.fresnelEntries.get(txId);
      disposeFresnelEntry(host, entry);
      host.fresnelEntries.delete(txId);
    }
  });

  host.fresnelCount = visibleCount;
  host.fresnelHash = firstHash;
  host.fresnelMinQ = firstMinQ;
  syncFresnelLegacyPointers(host, firstEntry);
  if (typeof document !== "undefined") {
    document.documentElement.dataset.chronosFresnelCount = String(visibleCount);
  }
}

export function disposeFresnel(host) {
  if (!host) return;
  const entryMeshes = new Set();
  if (host.fresnelEntries instanceof Map) {
    Array.from(host.fresnelEntries.values()).forEach((entry) => {
      if (entry.mesh) entryMeshes.add(entry.mesh);
      if (entry.wireMesh) entryMeshes.add(entry.wireMesh);
      disposeFresnelEntry(host, entry);
    });
    host.fresnelEntries.clear();
  } else {
    host.fresnelEntries = new Map();
  }

  const legacyMeshes = new Set();
  if (host.fresnelMesh && !entryMeshes.has(host.fresnelMesh)) legacyMeshes.add(host.fresnelMesh);
  if (host.fresnelWireMesh && !entryMeshes.has(host.fresnelWireMesh)) legacyMeshes.add(host.fresnelWireMesh);
  legacyMeshes.forEach((mesh) => {
    if (host.fresnelGroup) host.fresnelGroup.remove(mesh);
    else if (host.world) host.world.remove(mesh);
    if (mesh.geometry) {
      if (host.releaseGeometry) host.releaseGeometry(mesh.geometry);
      else if (mesh.geometry.dispose) mesh.geometry.dispose();
    }
    if (mesh.material && mesh.material.dispose) mesh.material.dispose();
  });
  host.fresnelMesh = null;
  host.fresnelWireMesh = null;
  if (host.materials && typeof host.materials === "object") {
    // Delete rather than null: ThreeScene.destroyed() iterates
    // Object.values(host.materials) calling .dispose() on each entry.
    delete host.materials.fresnel;
    delete host.materials.fresnelWire;
    delete host.materials.fresnelRing;
  }

  if (host.fresnelGroup) {
    if (host.world) host.world.remove(host.fresnelGroup);
    host.fresnelGroup = null;
  }
  host.fresnelHash = "";
  host.fresnelMinQ = null;
  host.fresnelCount = 0;
  if (typeof document !== "undefined") {
    delete document.documentElement.dataset.chronosFresnelCount;
  }
}
