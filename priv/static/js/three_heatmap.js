// RF heatmap + live floor probe for the 3D propagation stage.
// Extracted from three_scene.js; operates on the host ThreeScene object.

import { covThresholds, heatMetricValue, normalizeCovTier, normalizeHeatMetric, readChronosUiState, writeChronosUiState } from "./shared.js";

function segmentsCross(ax, ay, bx, by, cx, cy, dx, dy) {
  const rx = bx - ax;
  const ry = by - ay;
  const sx = dx - cx;
  const sy = dy - cy;
  const denom = rx * sy - ry * sx;
  if (Math.abs(denom) < 1e-12) return false;
  const qx = cx - ax;
  const qy = cy - ay;
  const t = (qx * sy - qy * sx) / denom;
  const u = (qx * ry - qy * rx) / denom;
  return t >= 0 && t <= 1 && u >= 0 && u <= 1;
}

function isHostVisible(host) {
  return Boolean(
    host && host.el && !host.el.hidden && !host.el.classList.contains("hidden") && host.active !== false && host.el.offsetParent !== null
  );
}

function wallLossForRay(txX, txY, px, py, wallGroups) {
  let loss = 0;
  let count = 0;
  if (!wallGroups) return { loss, count };
  for (const wall of wallGroups) {
    const segs = wall.segs || [];
    for (const s of segs) {
      if (segmentsCross(txX, txY, px, py, s.ax, s.ay, s.bx, s.by)) {
        loss += wall.loss;
        count += 1;
        break;
      }
    }
  }
  return { loss, count };
}

export function buildHeatmap(host, SCENE3D_COLORS) {
  const THREE = host.THREE;
  if (!THREE || !host.world) return;
  host.SCENE3D_COLORS = SCENE3D_COLORS || host.SCENE3D_COLORS || null;
  host.covTier = readChronosUiState().covTier;
  const stops = [SCENE3D_COLORS.background, SCENE3D_COLORS.gridStrong, SCENE3D_COLORS.statistical, SCENE3D_COLORS.los, SCENE3D_COLORS.reflection];
  const lut = new Uint8Array(256 * 3);
  for (let i = 0; i < 256; i += 1) {
    const t = i / 255;
    const seg = Math.min(stops.length - 2, Math.floor(t * (stops.length - 1)));
    const local = t * (stops.length - 1) - seg;
    const c0 = stops[seg];
    const c1 = stops[seg + 1];
    const r0 = (c0 >> 16) & 255;
    const g0 = (c0 >> 8) & 255;
    const b0 = c0 & 255;
    const r1 = (c1 >> 16) & 255;
    const g1 = (c1 >> 8) & 255;
    const b1 = c1 & 255;
    lut[i * 3] = Math.round(r0 + (r1 - r0) * local);
    lut[i * 3 + 1] = Math.round(g0 + (g1 - g0) * local);
    lut[i * 3 + 2] = Math.round(b0 + (b1 - b0) * local);
  }
  host.heatmapLut = lut;
  host.heatmapData = new Uint8Array(64 * 64 * 4);
  host.heatmapTexture = new THREE.DataTexture(host.heatmapData, 64, 64, THREE.RGBAFormat);
  host.heatmapTexture.minFilter = THREE.LinearFilter;
  host.heatmapTexture.magFilter = THREE.LinearFilter;
  host.heatmapTexture.generateMipmaps = false;
  host.heatmapTexture.needsUpdate = true;
  const heatGeo = host.trackGeometry(new THREE.PlaneGeometry(1, 1));
  const heatMat = new THREE.MeshBasicMaterial({ map: host.heatmapTexture, transparent: true, opacity: 0.85, depthWrite: false });
  host.materials.heatmap = heatMat;
  host.heatmapMesh = new THREE.Mesh(heatGeo, heatMat);
  host.heatmapMesh.position.z = 0.008;
  host.heatmapMesh.renderOrder = 1;
  host.heatmapMesh.visible = host.heatmapOn;
  host.world.add(host.heatmapMesh);

  if (typeof window !== "undefined" && window.addEventListener) {
    if (host.onCovTierEvent && window.removeEventListener) {
      window.removeEventListener("chronos:cov-tier", host.onCovTierEvent);
    }
    host.onCovTierEvent = (event) => {
      const detail = (event && event.detail) || {};
      const next = normalizeCovTier(detail.covTier ?? detail.chronosCovTier ?? detail);
      host.covTier = next;
      host.heatmapDirty = true;
      updateHeatmapIfDirty(host);
    };
    window.addEventListener("chronos:cov-tier", host.onCovTierEvent);
    if (host.onBaselineCovEvent && window.removeEventListener) {
      window.removeEventListener("chronos:baseline-cov", host.onBaselineCovEvent);
    }
    host.onBaselineCovEvent = () => {
      if (!isHostVisible(host)) return;
      paintHeatLegend(host, host.heatPeak ?? null, host.heatFloor ?? null, normalizeHeatMetric(host.heatMetric));
      syncCoverageDelta(host, normalizeHeatMetric(host.heatMetric));
    };
    window.addEventListener("chronos:baseline-cov", host.onBaselineCovEvent);
  }

  if (!host.heatmapLegendEl) {
    const legend = document.createElement("div");
    legend.className = "scene-3d-heat-legend";
    const canvas = document.createElement("canvas");
    canvas.width = 96;
    canvas.height = 10;
    canvas.style.cssText = "width:96px;height:10px;display:block;border-radius:2px;";
    const labels = document.createElement("div");
    labels.style.cssText = "display:flex;justify-content:space-between;width:96px;font-size:11px;gap:8px;";
    const floorEl = document.createElement("span");
    floorEl.textContent = "";
    const peakEl = document.createElement("span");
    peakEl.textContent = "";
    labels.appendChild(floorEl);
    labels.appendChild(peakEl);
    const probeEl = document.createElement("span");
    probeEl.className = "scene-3d-heat-probe";
    probeEl.style.cssText = "display:block;font-size:11px;line-height:1.4;margin-top:2px;";
    probeEl.textContent = "";
    probeEl.hidden = true;
    const covEl = document.createElement("button");
    covEl.type = "button";
    covEl.className = "scene-3d-heat-coverage";
    covEl.title = "Click to cycle coverage threshold (-65 / -75 / -85 dBm or 20 / 10 / 3 dB)";
    covEl.style.cssText = "display:block;font-size:11px;line-height:1.4;margin-top:2px;opacity:0.9;background:none;border:0;color:inherit;font:inherit;cursor:pointer;padding:0;text-align:left;pointer-events:auto;";
    covEl.textContent = "";
    covEl.addEventListener("click", () => {
      if (normalizeHeatMetric(host.heatMetric) === "shadow") return;
      const current = normalizeCovTier(host.covTier);
      const next = current === "nominal" ? "high" : current === "high" ? "edge" : "nominal";
      writeChronosUiState({ covTier: next });
      host.covTier = next;
      if (typeof window === "undefined") {
        host.heatmapDirty = true;
        updateHeatmapIfDirty(host);
      } else {
        window.dispatchEvent(new CustomEvent("chronos:cov-tier", { detail: { covTier: next, chronosCovTier: next } }));
      }
    });
    legend.appendChild(canvas);
    legend.appendChild(labels);
    legend.appendChild(probeEl);
    legend.appendChild(covEl);
    host.heatmapLegendEl = legend;
    host.heatmapLegendCanvas = canvas;
    host.heatmapPeakEl = peakEl;
    host.heatmapFloorEl = floorEl;
    host.heatProbeEl = probeEl;
    host.heatCoverageEl = covEl;
    host.el.appendChild(legend);
    paintHeatLegend(host, null, null, normalizeHeatMetric(host.heatMetric));
  }
}

function syncCoverageState(host, metric) {
  if (typeof window === "undefined") return;
  if (!isHostVisible(host)) return;
  const activeMetric = normalizeHeatMetric(metric !== undefined && metric !== null ? metric : host.heatMetric);
  const covPct = host.heatCoveragePct;
  const visible = host.heatmapOn !== false;
  if (visible && activeMetric !== "shadow" && Number.isFinite(covPct)) {
    const frame = host.frame;
    const bounds = host.currentBounds || (frame && typeof host.frameBounds === "function" ? host.frameBounds(frame) : null);
    const thresholds = covThresholds(host.covTier);
    const threshold = activeMetric === "snr" ? thresholds.snrDb : thresholds.rssiDbm;
    window.__chronosCoverageState = {
      pct: covPct,
      metric: activeMetric,
      tier: normalizeCovTier(host.covTier),
      boundsKey:
        bounds && [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].every((v) => Number.isFinite(v))
          ? `${bounds.minX.toFixed(2)},${bounds.minY.toFixed(2)},${bounds.maxX.toFixed(2)},${bounds.maxY.toFixed(2)}`
          : null,
      frameRevision: host.heatCoverageRevision,
      frameTick: frame && Number.isFinite(Number(frame.tick)) ? Math.round(Number(frame.tick)) : null,
      thresholdLabel: activeMetric === "snr" ? `SNR ≥ ${threshold} dB` : `RSSI ≥ ${threshold} dBm`
    };
  } else {
    window.__chronosCoverageState = null;
  }
}

function syncCoverageDelta(host, metric) {
  if (typeof document === "undefined" || !document.documentElement || !document.documentElement.dataset) return;
  if (!isHostVisible(host)) return;
  const el = host.heatCoverageEl;
  const activeMetric = normalizeHeatMetric(metric !== undefined && metric !== null ? metric : host.heatMetric);
  const covPct = host.heatCoveragePct;
  const base = typeof window !== "undefined" ? window.__chronosBaselineCov : null;
  const cur = typeof window !== "undefined" ? window.__chronosCoverageState : null;
  let delta = null;
  if (
    base &&
    cur &&
    Number.isFinite(base.pct) &&
    Number.isFinite(cur.pct) &&
    base.metric === cur.metric &&
    base.tier === cur.tier &&
    base.boundsKey === cur.boundsKey &&
    activeMetric !== "shadow" &&
    Number.isFinite(covPct)
  ) {
    delta = covPct - base.pct;
  }
  document.documentElement.dataset.chronosCovDelta = delta === null ? "" : delta.toFixed(1);
  if (!el) return;
  const existing = el.querySelector ? el.querySelector("[data-heat-cov-delta]") : null;
  if (delta === null) {
    if (existing) existing.remove();
    return;
  }
  const kind = delta > 0.05 ? "is-good" : delta < -0.05 ? "is-bad" : "is-flat";
  const text = delta > 0.05 ? `(+${delta.toFixed(1)}%)` : delta < -0.05 ? `(−${Math.abs(delta).toFixed(1)}%)` : "(0.0%)";
  const span = existing || document.createElement("span");
  span.className = "heat-cov-delta " + kind;
  span.setAttribute("data-heat-cov-delta", "");
  span.textContent = text;
  if (!existing) el.appendChild(span);
}

export function paintHeatLegend(host, peak, floor, metric) {
  const canvas = host.heatmapLegendCanvas;
  if (!canvas || !host.heatmapLut) return;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const w = canvas.width || 96;
  const h = canvas.height || 10;
  const img = ctx.createImageData(w, h);
  for (let x = 0; x < w; x += 1) {
    const idx = Math.floor((x / Math.max(1, w - 1)) * 255);
    const r = host.heatmapLut[idx * 3];
    const g = host.heatmapLut[idx * 3 + 1];
    const b = host.heatmapLut[idx * 3 + 2];
    for (let y = 0; y < h; y += 1) {
      const o = (y * w + x) * 4;
      img.data[o] = r;
      img.data[o + 1] = g;
      img.data[o + 2] = b;
      img.data[o + 3] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);
  const activeMetric = normalizeHeatMetric(metric !== undefined && metric !== null ? metric : host.heatMetric);
  const label = activeMetric === "snr" ? "SNR" : activeMetric === "shadow" ? "Loss" : "RSSI";
  const unit = activeMetric === "rssi" ? "dBm" : "dB";
  const fmt = (value) => (value != null && Number.isFinite(Number(value)) ? Number(value).toFixed(1) + " " + unit : "");
  if (host.heatmapPeakEl) host.heatmapPeakEl.textContent = fmt(peak);
  if (host.heatmapFloorEl) host.heatmapFloorEl.textContent = floor != null && Number.isFinite(Number(floor)) ? label + " " + fmt(floor) : label;
  if (host.heatmapLegendEl) {
    host.heatmapLegendEl.dataset.heatMetric = activeMetric;
    host.heatmapLegendEl.dataset.heatLabel = label;
    host.heatmapLegendEl.dataset.heatUnit = unit;
    host.heatmapLegendEl.dataset.covTier = normalizeCovTier(host.covTier);
  }
  if (host.heatCoverageEl) {
    const isShadow = activeMetric === "shadow";
    host.heatCoverageEl.disabled = isShadow;
    host.heatCoverageEl.style.cursor = isShadow ? "default" : "pointer";
    const thresholds = covThresholds(host.covTier);
    host.heatCoverageEl.dataset.covTier = normalizeCovTier(host.covTier);
    if (host.heatCoveragePct != null && Number.isFinite(host.heatCoveragePct)) {
      const p = host.heatCoveragePct.toFixed(1);
      const covLabel = activeMetric === "shadow" ? `Shadowed ${p}%` : activeMetric === "snr" ? `Cov ${p}% ≥ ${thresholds.snrDb} dB` : `Cov ${p}% ≥ ${thresholds.rssiDbm} dBm`;
      host.heatCoverageEl.textContent = covLabel;
      if (host.heatmapLegendEl) host.heatmapLegendEl.dataset.heatCoveragePct = p;
    } else {
      host.heatCoverageEl.textContent = "";
      if (host.heatmapLegendEl) delete host.heatmapLegendEl.dataset.heatCoveragePct;
    }
  }
  syncCoverageState(host, activeMetric);
  syncCoverageDelta(host, activeMetric);
}
export function updateHeatmapIfDirty(host) {
  if (!host.heatmapDirty || !host.heatmapOn || !host.THREE || !host.world) {
    if (!host.heatmapOn) {
      syncCoverageState(host, normalizeHeatMetric(host.heatMetric));
      syncCoverageDelta(host, normalizeHeatMetric(host.heatMetric));
    }
    if (!host.heatmapOn && typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
      document.documentElement.dataset.chronosHeatContourCells = "0";
    }
    if (!host.heatmapOn && isHostVisible(host) && typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
      document.documentElement.dataset.chronosHandoffCells = "0";
    }
    return;
  }
  host.heatmapDirty = false;
  host.heatCoverageRevision = null;
  if (!host.frame) {
    host.heatCoveragePct = null;
    syncCoverageState(host, normalizeHeatMetric(host.heatMetric));
    syncCoverageDelta(host, normalizeHeatMetric(host.heatMetric));
    if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
      document.documentElement.dataset.chronosHeatContourCells = "0";
    }
    if (isHostVisible(host) && typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
      document.documentElement.dataset.chronosHandoffCells = "0";
    }
    return;
  }
  const THREE = host.THREE;
  const frame = host.frame;
  const bounds = host.currentBounds || host.frameBounds(frame);
  const walls = frame.walls || [];
  const nodes = frame.nodes || [];
  const txNodes = nodes.filter((n) => n.type === "tx" && n.pos);
  const metric = normalizeHeatMetric(host.heatMetric);
  const metricsEarly = frame.metrics || frame.meta || {};
  const thresholdsEarly = covThresholds(host.covTier);
  const contourThreshold = metric === "snr" ? thresholdsEarly.snrDb : thresholdsEarly.rssiDbm;
  const contourActive = metric !== "shadow" && txNodes.length > 0 && Number.isFinite(contourThreshold);
  const bw = Number.isFinite(metricsEarly.bandwidth_hz) ? metricsEarly.bandwidth_hz : 20e6;
  const noiseDbm = Number.isFinite(metricsEarly.noise_power_dbm)
    ? metricsEarly.noise_power_dbm
    : -174 + 10 * Math.log10(bw) + 7;
  host.heatmapHash = JSON.stringify([
    bounds.minX, bounds.minY, bounds.maxX, bounds.maxY,
    txNodes.map((n) => n.pos.join(",")),
    walls.map((w) => (w.vertices || []).map((v) => v.join(",")).join(";")),
    host.dynamicRangeDb,
    metric,
    noiseDbm,
    host.covTier
  ]);
  if (host.heatCoverageEl) host.heatCoverageEl.dataset.covTier = normalizeCovTier(host.covTier);
  if (host.heatmapMesh) {
    const w = Math.max(bounds.maxX - bounds.minX, 0.001);
    const h = Math.max(bounds.maxY - bounds.minY, 0.001);
    host.heatmapMesh.position.set(bounds.cx, bounds.cy, 0.008);
    host.heatmapMesh.scale.set(w, h, 1);
    host.heatmapMesh.renderOrder = 1;
    host.heatmapMesh.visible = host.heatmapOn;
  }
  if (host.heatmapLegendEl) host.heatmapLegendEl.style.display = host.heatmapOn ? "" : "none";
  if (!host.heatmapTexture || !host.heatmapData || !host.heatmapLut) {
    if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
      document.documentElement.dataset.chronosHeatContourCells = "0";
    }
    if (isHostVisible(host) && typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
      document.documentElement.dataset.chronosHandoffCells = "0";
    }
    return;
  }
  const metrics = frame.metrics || frame.meta || {};
  const carrierHz = metrics.carrier_freq_hz ?? 2.4e9;
  const lam = 299792458 / (Number(carrierHz) || 2.4e9);
  const txPower = metrics.tx_power_dbm ?? 10;
  const txGain = metrics.tx_gain_dbi ?? 0;
  const rxGain = metrics.rx_gain_dbi ?? 0;
  const cableLoss = metrics.cable_loss_db ?? 2.0;
  const wallGroups = [];
  walls.forEach((wall) => {
    const vs = wall.vertices || [];
    const loss = wall.transmission_loss_db != null ? Number(wall.transmission_loss_db) : wall.loss_db != null ? Number(wall.loss_db) : 10;
    const segs = [];
    for (let i = 0; i < vs.length; i += 1) {
      const a = vs[i];
      const b = vs[(i + 1) % vs.length];
      segs.push({ ax: Number(a[0]) || 0, ay: Number(a[1]) || 0, bx: Number(b[0]) || 0, by: Number(b[1]) || 0 });
    }
    wallGroups.push({ loss, segs });
  });
  host.heatWallSegs = wallGroups;
  host.heatLam = lam;
  host.heatTxPower = Number(txPower);
  host.heatTxGain = Number(txGain);
  host.heatRxGain = Number(rxGain);
  host.heatCableLoss = Number(cableLoss);
  host.heatNoiseDbm = noiseDbm;
  const txFlat = [];
  const txIds = [];
  txNodes.forEach((tx) => {
    txFlat.push(Number(tx.pos[0]) || 0, Number(tx.pos[1]) || 0, Number(tx.pos[2]) || 0);
    txIds.push(String(tx.id || "tx1"));
  });
  host.heatTxFlat = txFlat;
  host.heatTxIds = txIds;
  const N = 64;
  const vals = new Float32Array(N * N);
  const aboveMask = contourActive ? new Uint8Array(N * N) : null;
  const handoffActive = txNodes.length > 1;
  const bestTxIdx = handoffActive ? new Uint8Array(N * N) : null;
  let peak = -Infinity;
  let floorVal = Infinity;
  let covered = 0;
  for (let row = 0; row < N; row += 1) {
    const y = bounds.minY + (row / (N - 1)) * (bounds.maxY - bounds.minY);
    for (let col = 0; col < N; col += 1) {
      const x = bounds.minX + (col / (N - 1)) * (bounds.maxX - bounds.minX);
      let best = metric === "shadow" ? Infinity : -Infinity;
      let bestRssi = -Infinity, bestWall = 0;
      let winIdx = 0;
      txNodes.forEach((tx, tIdx) => {
        const txX = Number(tx.pos[0]) || 0;
        const tyY = Number(tx.pos[1]) || 0;
        const tzZ = Number(tx.pos[2]) || 0;
        const d3d = Math.max(Math.hypot(x - txX, y - tyY, -tzZ), 0.05);
        const fspl = 20 * Math.log10(4 * Math.PI * d3d / lam);
        const { loss: wallLoss } = wallLossForRay(txX, tyY, x, y, wallGroups);
        const rssiDbm = Number(txPower) + Number(txGain) + Number(rxGain) - Number(cableLoss) - fspl - wallLoss;
        const value = heatMetricValue({ rssiDbm, noiseDbm, fsplDb: fspl, wallLossDb: wallLoss }, metric);
        if (metric === "shadow") {
          if (value < best) {
            best = value;
            bestRssi = rssiDbm;
            bestWall = wallLoss;
            winIdx = tIdx;
          }
        } else if (value > best) {
          best = value;
          bestRssi = rssiDbm;
          bestWall = wallLoss;
          winIdx = tIdx;
        }
      });
      if (bestTxIdx) bestTxIdx[row * N + col] = winIdx;
      if (txNodes.length > 0) {
        const thresholds = covThresholds(host.covTier);
        const rssiThreshold = thresholds.rssiDbm;
        const snrThreshold = thresholds.snrDb;
        const isCovered = metric === "shadow" ? bestWall > 0 : metric === "snr" ? (bestRssi - noiseDbm) >= snrThreshold : bestRssi >= rssiThreshold;
        if (isCovered) covered += 1;
        if (aboveMask) {
          const val = metric === "snr" ? bestRssi - noiseDbm : bestRssi;
          const thr = metric === "snr" ? snrThreshold : rssiThreshold;
          aboveMask[row * N + col] = val >= thr ? 1 : 0;
        }
      }
      const v = txNodes.length ? best : metric === "shadow" ? 0 : -120;
      vals[row * N + col] = v;
      if (v > peak) peak = v;
      if (v < floorVal) floorVal = v;
    }
  }
  host.heatCoveragePct = txNodes.length > 0 ? (covered / (N * N)) * 100 : null;
  const dyn = host.dynamicRangeDb != null && Number.isFinite(Number(host.dynamicRangeDb)) ? Number(host.dynamicRangeDb) : -40;
  let floor;
  if (metric === "shadow") {
    floor = Number.isFinite(floorVal) ? floorVal : 0;
  } else {
    floor = Number.isFinite(peak) ? peak + dyn : -120;
  }
  for (let i = 0; i < N * N; i += 1) {
    const v = vals[i];
    const t = peak === floor ? 0 : Math.max(0, Math.min(1, (v - floor) / (peak - floor || 1)));
    const idx = Math.round(t * 255);
    host.heatmapData[i * 4] = host.heatmapLut[idx * 3];
    host.heatmapData[i * 4 + 1] = host.heatmapLut[idx * 3 + 1];
    host.heatmapData[i * 4 + 2] = host.heatmapLut[idx * 3 + 2];
    host.heatmapData[i * 4 + 3] = t <= 0.04 ? 0 : Math.round(((t - 0.04) / 0.96) * 185);
  }
  let contourCells = 0;
  if (contourActive && aboveMask) {
    for (let gy = 0; gy < N; gy += 1) {
      for (let gx = 0; gx < N; gx += 1) {
        const idx = gy * N + gx;
        if (aboveMask[idx] !== 1) continue;
        const isBoundary =
          (gx > 0 && aboveMask[idx - 1] === 0) ||
          (gx + 1 < N && aboveMask[idx + 1] === 0) ||
          (gy > 0 && aboveMask[idx - N] === 0) ||
          (gy + 1 < N && aboveMask[idx + N] === 0);
        if (!isBoundary) continue;
        const o = idx * 4;
        host.heatmapData[o] = Math.min(255, Math.round(host.heatmapData[o] * 0.22 + 240 * 0.78));
        host.heatmapData[o + 1] = Math.min(255, Math.round(host.heatmapData[o + 1] * 0.22 + 248 * 0.78));
        host.heatmapData[o + 2] = Math.min(255, Math.round(host.heatmapData[o + 2] * 0.22 + 255 * 0.78));
        host.heatmapData[o + 3] = Math.max(host.heatmapData[o + 3], 235);
        contourCells += 1;
      }
    }
  }
  host.heatContourCells = contourCells;
  if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
    document.documentElement.dataset.chronosHeatContourCells = String(contourCells);
  }
  let handoffCells = 0;
  if (bestTxIdx) {
    const handoffColor = [
      host.THREE_PALETTE?.rx ?? host.palette?.rx ?? host.SCENE3D_COLORS?.rx,
      host.THREE_PALETTE?.reflection ?? host.palette?.reflection ?? host.SCENE3D_COLORS?.reflection
    ].find((v) => Number.isFinite(Number(v)) && Number(v) > 0);
    const handoffHex = Number(handoffColor) || 0;
    const hr = (handoffHex >> 16) & 255;
    const hg = (handoffHex >> 8) & 255;
    const hb = handoffHex & 255;
    for (let row = 0; row < N; row += 1) {
      for (let col = 0; col < N; col += 1) {
        const idx = row * N + col;
        if (!((col + 1 < N && bestTxIdx[idx] !== bestTxIdx[idx + 1]) || (row + 1 < N && bestTxIdx[idx] !== bestTxIdx[idx + N]))) continue;
        const p = idx * 4;
        host.heatmapData[p] = Math.round(host.heatmapData[p] * 0.25 + hr * 0.75);
        host.heatmapData[p + 1] = Math.round(host.heatmapData[p + 1] * 0.25 + hg * 0.75);
        host.heatmapData[p + 2] = Math.round(host.heatmapData[p + 2] * 0.25 + hb * 0.75);
        host.heatmapData[p + 3] = Math.max(host.heatmapData[p + 3], 240);
        handoffCells += 1;
      }
    }
  }
  host.heatHandoffCells = handoffCells;
  if (isHostVisible(host) && typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
    document.documentElement.dataset.chronosHandoffCells = String(handoffCells);
  }
  if (host.heatmapTexture) host.heatmapTexture.needsUpdate = true;
  host.heatPeak = Number.isFinite(peak) ? peak : null;
  host.heatFloor = Number.isFinite(floor) ? floor : null;
  host.heatMetricActive = metric;
  host.heatCoverageRevision = frame.frame_revision;
  paintHeatLegend(host, host.heatPeak, host.heatFloor, metric);
}
export function updateFloorProbe(host, raycaster) {
  const el = host.heatProbeEl;
  if (!el) return;
  if (!host.heatmapOn || !host.active || host.dragState || host.hoveredPathKey || !host.currentBounds || !host.frame) {
    el.textContent = "";
    el.hidden = true;
    return;
  }
  if (!raycaster || !raycaster.ray) return;
  const plane = host.heatPlane || (() => {
    const p = new host.THREE.Plane(new host.THREE.Vector3(0, 0, 1), 0);
    host.heatPlane = p;
    return p;
  })();
  if (!host.heatHitPoint) host.heatHitPoint = new host.THREE.Vector3();
  const hit = raycaster.ray.intersectPlane(plane, host.heatHitPoint);
  if (!hit) {
    el.textContent = "";
    el.hidden = true;
    return;
  }
  const x = host.heatHitPoint.x;
  const y = host.heatHitPoint.y;
  const b = host.currentBounds;
  if (!Number.isFinite(x) || !Number.isFinite(y) || x < b.minX || x > b.maxX || y < b.minY || y > b.maxY) {
    el.textContent = "";
    el.hidden = true;
    return;
  }
  if (!host.heatTxFlat || !host.heatWallSegs || !host.heatLam) {
    el.textContent = "";
    el.hidden = true;
    return;
  }
  const txs = host.heatTxFlat;
  const txIds = host.heatTxIds || [];
  const segs = host.heatWallSegs;
  const lam = host.heatLam;
  const metric = normalizeHeatMetric(host.heatMetricActive || host.heatMetric);
  const noiseDbm = Number.isFinite(host.heatNoiseDbm) ? host.heatNoiseDbm : -101;
  let best = metric === "shadow" ? Infinity : -Infinity;
  let bestD = 0;
  let bestWalls = 0;
  let bestTxId = null;
  for (let t = 0; t < txs.length; t += 3) {
    const txX = txs[t];
    const tyY = txs[t + 1];
    const tzZ = txs[t + 2];
    const dx = x - txX;
    const dy = y - tyY;
    const d3d = Math.max(Math.hypot(dx, dy, -tzZ), 0.05);
    const fspl = 20 * Math.log10(4 * Math.PI * d3d / lam);
    const { loss: wallLoss, count: wallCount } = wallLossForRay(txX, tyY, x, y, segs);
    const rssiDbm = host.heatTxPower + host.heatTxGain + host.heatRxGain - host.heatCableLoss - fspl - wallLoss;
    const value = heatMetricValue({ rssiDbm, noiseDbm, fsplDb: fspl, wallLossDb: wallLoss }, metric);
    const better = metric === "shadow" ? value < best : value > best;
    if (better) {
      best = value;
      bestD = d3d;
      bestWalls = wallCount;
      bestTxId = txIds[t / 3] || null;
    }
  }
  if (!Number.isFinite(best)) {
    el.textContent = "";
    el.hidden = true;
    return;
  }
  const label = metric === "snr" ? "SNR" : metric === "shadow" ? "Loss" : "RSSI";
  const unit = metric === "rssi" ? "dBm" : "dB";
  el.textContent =
    txIds.length > 1 && bestTxId
      ? "Probe " + label + " " + best.toFixed(1) + " " + unit + " \u00b7 " + bestTxId + " \u00b7 " + bestD.toFixed(1) + " m \u00b7 " + bestWalls + "w"
      : "Probe " + label + " " + best.toFixed(1) + " " + unit + " \u00b7 " + bestD.toFixed(1) + "m \u00b7 " + bestWalls + "w";
  el.hidden = false;
}
export function hideFloorProbe(host) {
  const el = host.heatProbeEl;
  if (!el) return;
  el.textContent = "";
  el.hidden = true;
}
export function disposeHeatmap(host) {
  if (host.onCovTierEvent && typeof window !== "undefined" && window.removeEventListener) {
    window.removeEventListener("chronos:cov-tier", host.onCovTierEvent);
  }
  host.onCovTierEvent = null;
  if (host.onBaselineCovEvent && typeof window !== "undefined" && window.removeEventListener) {
    window.removeEventListener("chronos:baseline-cov", host.onBaselineCovEvent);
  }
  host.onBaselineCovEvent = null;
  if (typeof window !== "undefined") window.__chronosCoverageState = null;
  if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
    document.documentElement.dataset.chronosCovDelta = "";
  }
  if (typeof document !== "undefined" && document.documentElement && document.documentElement.dataset) {
    document.documentElement.dataset.chronosHandoffCells = "0";
  }
  host.heatWallSegs = null;
  host.heatTxFlat = null;
  host.heatTxIds = null;
  host.heatPlane = null;
  host.heatHitPoint = null;
  host.heatProbeEl = null;
  if (host.heatmapLegendEl && host.heatmapLegendEl.parentNode) {
    host.heatmapLegendEl.parentNode.removeChild(host.heatmapLegendEl);
  }
  host.heatmapLegendEl = null;
  host.heatmapLegendCanvas = null;
  host.heatmapPeakEl = null;
  host.heatmapFloorEl = null;
  host.heatCoverageEl = null;
  host.heatCoveragePct = null;
  if (host.heatmapTexture) {
    host.heatmapTexture.dispose();
    host.heatmapTexture = null;
  }
  host.heatmapData = null;
  host.heatmapLut = null;
  if (host.heatmapMesh) {
    if (host.world) host.world.remove(host.heatmapMesh);
    if (host.heatmapMesh.geometry) host.releaseGeometry(host.heatmapMesh.geometry);
    host.heatmapMesh = null;
  }
}
