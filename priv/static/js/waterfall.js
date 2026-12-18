"use strict";

// Real-time RF spectrogram waterfall.
//
// History lives on an offscreen canvas one pixel column per frequency bin
// and 96 rows tall. Each push scrolls the history down by a single row and
// paints the newest spectrum at the top. A same-tick edit repaints that row.
// The renderer then blits the offscreen canvas
// onto the visible one with smoothing off so bins stay crisp rectangles.
//
// Color comes from a pure numeric heat ramp: stops are plain
// [position, red, green, blue] number tuples interpolated into a
// 256-entry lookup table, so this module needs no color literals at all.

const HEAT_STOPS = [
  [0.0, 13, 8, 44],
  [0.18, 49, 54, 149],
  [0.38, 32, 110, 180],
  [0.56, 23, 168, 150],
  [0.72, 109, 203, 90],
  [0.86, 240, 195, 48],
  [1.0, 255, 240, 210]
];

function smoothstep(t) {
  return t * t * (3 - 2 * t);
}

// Build a 256-entry perceptual heat lookup table as a flat numeric
// Uint8Array(256 * 3) of red, green, blue triples. `stops` may omit to use
// the default ramp, or be numeric entries in any of these shapes:
// [position, red, green, blue], [red, green, blue], or a packed integer.
export function buildHeatmapLut(stops) {
  const source = stops && stops.length ? stops : HEAT_STOPS;
  const norm = [];
  source.forEach((entry, i) => {
    const even = source.length > 1 ? i / (source.length - 1) : 0;
    if (typeof entry === "number") {
      norm.push([even, (entry >> 16) & 255, (entry >> 8) & 255, entry & 255]);
    } else if (Array.isArray(entry) && entry.length >= 4) {
      norm.push([Number(entry[0]) || 0, entry[1] | 0, entry[2] | 0, entry[3] | 0]);
    } else if (Array.isArray(entry) && entry.length === 3) {
      norm.push([even, entry[0] | 0, entry[1] | 0, entry[2] | 0]);
    }
  });
  if (!norm.length) norm.push([0, 0, 0, 0], [1, 255, 255, 255]);
  norm.sort((a, b) => a[0] - b[0]);

  const lut = new Uint8Array(256 * 3);
  for (let i = 0; i < 256; i += 1) {
    const t = i / 255;
    let seg = 0;
    while (seg < norm.length - 2 && t > norm[seg + 1][0]) seg += 1;
    const c0 = norm[seg];
    const c1 = norm[Math.min(seg + 1, norm.length - 1)];
    const span = c1[0] - c0[0] || 1;
    const local = smoothstep(Math.max(0, Math.min(1, (t - c0[0]) / span)));
    lut[i * 3] = Math.round(c0[1] + (c1[1] - c0[1]) * local);
    lut[i * 3 + 1] = Math.round(c0[2] + (c1[2] - c0[2]) * local);
    lut[i * 3 + 2] = Math.round(c0[3] + (c1[3] - c0[3]) * local);
  }
  return lut;
}

let cachedLut = null;
function heatLut() {
  if (!cachedLut) cachedLut = buildHeatmapLut();
  return cachedLut;
}

function pixelRatio() {
  try {
    return (typeof window !== "undefined" && Number(window.devicePixelRatio)) || 1;
  } catch (e) {
    return 1;
  }
}

// Mount a scrolling waterfall on a visible canvas element. Returns
// { push(dbBins, replaceTop), resize(), clear(), destroy() }.
export function mountWaterfall(canvas) {
  let target = canvas || null;
  let visibleCtx = null;
  let off = null;
  let offCtx = null;
  let rowImg = null;
  let W = 0;
  const H = 96;
  let destroyed = false;

  function contextOf(el) {
    try {
      return el && el.getContext ? el.getContext("2d") : null;
    } catch (e) {
      return null;
    }
  }

  function makeRowImage(width) {
    try {
      if (offCtx && typeof offCtx.createImageData === "function") return offCtx.createImageData(W, 1);
    } catch (e) {}
    try {
      return new ImageData(width, 1);
    } catch (e) {
      return null;
    }
  }

  function ensureOffscreen(width) {
    if (destroyed || !target) return false;
    if (!off) {
      try {
        off = document.createElement("canvas");
      } catch (e) {
        return false;
      }
    }
    if (!off) return false;
    if (off.width !== width || off.height !== H) {
      off.width = width;
      off.height = H;
    }
    offCtx = contextOf(off);
    if (W !== width) {
      W = width;
      rowImg = makeRowImage(width);
    }
    return !!offCtx;
  }

  function blit() {
    if (destroyed || !target || !off || !visibleCtx) return;
    try {
      visibleCtx.imageSmoothingEnabled = false;
      const vw = Number(target.width) || 0;
      const vh = Number(target.height) || 0;
      if (vw > 0 && vh > 0) visibleCtx.drawImage(off, 0, 0, off.width, off.height, 0, 0, vw, vh);
    } catch (e) {}
  }

  function push(dbBins, replaceTop = false) {
    if (destroyed || !target || !dbBins || typeof dbBins.length !== "number" || dbBins.length === 0) return;
    if (!ensureOffscreen(dbBins.length)) return;

    // Auto-range this row over a 60 dB window under its own peak so
    // spectral peaks and the noise floor both stay legible.
    let peakDb = -Infinity;
    for (let i = 0; i < W; i += 1) {
      const v = Number(dbBins[i]);
      if (Number.isFinite(v) && v > peakDb) peakDb = v;
    }
    if (!Number.isFinite(peakDb)) peakDb = 0;
    const floorDb = peakDb - 60;

    if (!replaceTop && typeof offCtx.drawImage === "function") {
      offCtx.drawImage(off, 0, 0, W, H - 1, 0, 1, W, H - 1);
    }
    if (!rowImg) rowImg = makeRowImage(W);
    if (rowImg && rowImg.data) {
      const lut = heatLut();
      const data = rowImg.data;
      for (let i = 0; i < W; i += 1) {
        const v = Number(dbBins[i]);
        let idx = 0;
        if (Number.isFinite(v)) {
          idx = Math.round(((v - floorDb) / 60) * 255);
          if (idx < 0) idx = 0;
          else if (idx > 255) idx = 255;
        }
        const o = i * 4;
        data[o] = lut[idx * 3];
        data[o + 1] = lut[idx * 3 + 1];
        data[o + 2] = lut[idx * 3 + 2];
        data[o + 3] = 255;
      }
      if (typeof offCtx.putImageData === "function") offCtx.putImageData(rowImg, 0, 0);
    }
    blit();
  }

  function resize() {
    if (destroyed || !target) return;
    const dpr = pixelRatio();
    try {
      target.width = Math.max(1, Math.round((target.clientWidth || target.width || 1) * dpr));
      target.height = Math.max(1, Math.round((target.clientHeight || target.height || 1) * dpr));
    } catch (e) {}
    if (!visibleCtx) visibleCtx = contextOf(target);
    blit();
  }

  function clear() {
    if (destroyed) return;
    try {
      if (offCtx) offCtx.clearRect(0, 0, off ? off.width : W, off ? off.height : H);
    } catch (e) {}
    try {
      if (visibleCtx && target) visibleCtx.clearRect(0, 0, Number(target.width) || 0, Number(target.height) || 0);
    } catch (e) {}
  }

  function destroy() {
    destroyed = true;
    target = null;
    visibleCtx = null;
    off = null;
    offCtx = null;
    rowImg = null;
    W = 0;
  }

  visibleCtx = contextOf(target);
  return { push, resize, clear, destroy };
}
