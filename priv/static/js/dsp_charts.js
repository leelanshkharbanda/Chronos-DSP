"use strict";

import { pathHexColor } from "./shared.js";
import { mountWaterfall } from "./waterfall.js";
import { BenchWaveEvidence } from "./bench_wave_evidence.js";
import { lightBenchPalette } from "./bench_theme.js";

// ECharts theme, generated from scripts/tokens.json by `mix tokens`.
// <generated: tokens>
export const ECHARTS_THEME = {
  backgroundColor: "transparent",
  textStyle: {
    color: "#d0d3da",
    fontFamily: "ui-monospace, SFMono-Regular, monospace"
  },
  axis: {
    line: "rgba(138, 143, 152, 0.18)",
    label: "#858994",
    splitLine: "rgba(138, 143, 152, 0.09)"
  },
  tooltip: {
    backgroundColor: "#18191d",
    borderColor: "#636770",
    textStyle: { color: "#d0d3da", fontSize: 11 }
  },
  series: {
    constellation: "#5e9eff",
    waveform: "#5e9eff",
    spectrum: "#818cf8",
    ber: "#f59e0b"
  },
  area: {
    constellation: "rgba(94, 158, 255, 0.1)",
    waveform: "rgba(94, 158, 255, 0.1)",
    spectrum: "rgba(129, 140, 248, 0.1)",
    ber: "rgba(245, 158, 11, 0.12)"
  }
};
// </generated: tokens>

// Builds the PDP bar data. `sampleRate` (Hz) bins the geometric paths into the
// delay resolution the receiver actually has: taps closer together than one
// sample period are unresolved and merge into a single bin whose power is the
// incoherent sum of its taps. Without a positive rate the chart falls back to
// one bar per geometric path (the historic behavior).
function buildPdpData(paths, sampleRate) {
  if (!paths || !paths.length) return { unit: "ns", items: [], axisMax: null, yMax: 6, spread: 0, rmsSpread: 0 };

  const delays = paths.map((p) => Number(p.delay_s) || 0);
  const minDelay = Math.min(...delays);
  const maxExcess = Math.max(...delays) - minDelay;
  const useMicroseconds = maxExcess >= 1e-6;
  const scale = useMicroseconds ? 1e6 : 1e9;
  const unit = useMicroseconds ? "µs" : "ns";

  const rate = Number(sampleRate);
  const hasRate = Number.isFinite(rate) && rate > 0;
  const samplePeriodS = hasRate ? 1 / rate : null;

  const bins = new Map();

  paths.forEach((path, index) => {
    const delayS = Number(path.delay_s) || 0;
    const excessS = delayS - minDelay;
    const gain = Math.max(Math.abs(Number(path.gain) || 0), 1e-12);
    const bin = samplePeriodS ? Math.round(excessS / samplePeriodS) : index;
    const kind = path.kind || "los";

    const existing = bins.get(bin);
    if (existing) {
      existing.power += gain * gain;
      existing.count += 1;
      existing.indices.push(index);
      // The bin takes its color/label from its strongest tap.
      if (gain > existing.peakGain) {
        existing.peakGain = gain;
        existing.kind = kind;
        existing.index = index;
      }
    } else {
      bins.set(bin, { bin, power: gain * gain, count: 1, peakGain: gain, kind, index, indices: [index] });
    }
  });

  const items = Array.from(bins.values())
    .sort((a, b) => a.bin - b.bin)
    .map((b) => {
      const binExcessS = samplePeriodS ? b.bin * samplePeriodS : delays[b.index] - minDelay;
      const excess = binExcessS * scale;
      // `power` is the sum of the taps' squared amplitudes, so 10*log10 is the
      // bin power in dB; for a single tap it equals 20*log10(gain).
      const db = 10 * Math.log10(b.power);
      return {
        value: [Number(excess.toFixed(2)), Number(db.toFixed(2))],
        itemStyle: { color: pathHexColor(b.kind) },
        kind: b.kind,
        index: b.index,
        indices: b.indices,
        count: b.count
      };
    });

  // Tie the axis span to the widest of the true geometric delay spread and
  // the plotted sample-grid bin delays, so a rounded bin (e.g. a 6 ns excess
  // delay rounded to a 10 ns bin at 100 MHz) is never hidden off-axis, and a
  // fully collapsed low-rate PDP (every bin at excess 0) does not also
  // collapse the value axis. The 10% headroom keeps the last bar inside.
  const maxGeomScaled = maxExcess * scale;
  const maxBinScaled = items.length ? Math.max(...items.map((i) => i.value[0])) : 0;
  const spanScaled = Math.max(maxGeomScaled, maxBinScaled);
  const axisMax = spanScaled > 0 ? Number((spanScaled * 1.1).toFixed(2)) : null;
  const peakDb = items.length ? Math.max(...items.map((i) => i.value[1])) : 0;
  const yMax = items.length ? Math.ceil(peakDb + 6) : 6;

  let tauMean = 0;
  let meanTau2 = 0;
  const totalPowerTmp = items.reduce((s, i) => s + Math.pow(10, i.value[1] / 10), 0);
  if (totalPowerTmp > 0) {
    tauMean = items.reduce((s, i) => s + i.value[0] * Math.pow(10, i.value[1] / 10), 0) / totalPowerTmp;
    meanTau2 = items.reduce((s, i) => s + i.value[0] * i.value[0] * Math.pow(10, i.value[1] / 10), 0) / totalPowerTmp;
  }
  const rmsSpread = Math.sqrt(Math.max(0, meanTau2 - tauMean * tauMean));

  return { unit, items, axisMax, yMax, spread: spanScaled, rmsSpread };
}

// Coherence-bandwidth |H(f)| response. The server's path phase is not sent
// on the wire, so the phase is reconstructed from the raw delay: 128-point
// DFT over [-B/2, +B/2] with phi = wrap(-2*pi*fc*tau) + pi*(bounces % 2),
// then H(df) = sum(gain * exp(j*phi) * exp(-j*2*pi*df*tau)). The curve is
// normalized to its peak in dB and clamped at -40 dB. sigmaTau is the
// unbinned power-weighted RMS delay spread; bcHz = 1 / (5 * sigmaTau).
function wrapPhase(angle) {
  const twoPi = 2 * Math.PI;
  let wrapped = angle % twoPi;
  if (wrapped > Math.PI) wrapped -= twoPi;
  if (wrapped < -Math.PI) wrapped += twoPi;
  return wrapped === 0 ? 0 : wrapped;
}

export function buildHfData(paths, carrierHz, bandwidthHz) {
  const points = 128;
  const fc = Number(carrierHz) || 2.4e9;
  const bw = Number(bandwidthHz) || 48000;
  const list = Array.isArray(paths) ? paths : [];

  // Power-weighted RMS delay spread (unbinned): weights are |gain|^2.
  let totalPower = 0;
  let firstMoment = 0;
  let secondMoment = 0;
  for (const path of list) {
    const gainAbs = Math.abs(Number(path && path.gain) || 0);
    const power = gainAbs * gainAbs;
    if (power <= 0) continue;
    const tau = Number(path && path.delay_s) || 0;
    totalPower += power;
    firstMoment += power * tau;
    secondMoment += power * tau * tau;
  }
  let sigmaTau = 0;
  if (totalPower > 0) {
    const meanTau = firstMoment / totalPower;
    const meanTau2 = secondMoment / totalPower;
    sigmaTau = Math.sqrt(Math.max(0, meanTau2 - meanTau * meanTau));
  }
  const bcHz = sigmaTau > 0 ? 1 / (5 * sigmaTau) : Infinity;

  const taps = list.map((path) => {
    const gain = Number(path && path.gain) || 0;
    const tau = Number(path && path.delay_s) || 0;
    const bounces = Math.trunc(Number(path && path.bounces) || 0);
    const phi = wrapPhase(-2 * Math.PI * fc * tau) + Math.PI * (bounces % 2);
    return { gain, tau, phi };
  });

  const rawMagnitudes = [];
  for (let i = 0; i < points; i++) {
    const df = -bw / 2 + (bw * i) / (points - 1);
    let re = 0;
    let im = 0;
    for (const tap of taps) {
      const angle = tap.phi - 2 * Math.PI * df * tap.tau;
      re += tap.gain * Math.cos(angle);
      im += tap.gain * Math.sin(angle);
    }
    rawMagnitudes.push(Math.sqrt(re * re + im * im));
  }

  const peak = rawMagnitudes.length ? Math.max(...rawMagnitudes) : 0;
  const items = rawMagnitudes.map((mag, i) => {
    const df = -bw / 2 + (bw * i) / (points - 1);
    let db = -40;
    if (peak > 0 && mag > 0) {
      db = 20 * Math.log10(mag / peak);
      if (!Number.isFinite(db) || db < -40) db = -40;
      if (db > 0) db = 0;
    }
    return [df, Number(db.toFixed(2))];
  });

  let notch = null;
  if (!paths || paths.length === 0) {
    notch = null;
  } else if (items.length > 4) {
    let minDb = Infinity;
    let minIdx = -1;
    for (let i = 2; i <= items.length - 3; i++) {
      const db = items[i][1];
      if (!(db < items[i - 1][1] && db <= items[i + 1][1])) continue;
      if (!(db < -3.0)) continue;
      let maxLeft = items[i - 1][1];
      let maxRight = items[i + 1][1];
      for (let j = 0; j < i; j++) maxLeft = Math.max(maxLeft, items[j][1]);
      for (let j = i + 1; j < items.length; j++) maxRight = Math.max(maxRight, items[j][1]);
      if (!(maxLeft - db >= 1.5 && maxRight - db >= 1.5)) continue;
      if (db < minDb) {
        minDb = db;
        minIdx = i;
      }
    }
    if (minIdx >= 0 && minDb < -3.0) {
      notch = { dfHz: items[minIdx][0], db: minDb };
    }
  }

  return { items, bcHz, sigmaTau, notch };
}

const REQ_SNR_DB = 10.0;

export function linkHealth(frame) {
  const metrics = frame?.metrics || {};
  const radio = metrics.radio || {};
  const absolute = radio.power_unit === "dBm";
  const rxDbm = absolute ? radio.observed_block_power ?? null : null;
  const noise = absolute ? radio.expected_noise_power ?? null : null;
  const snrDb = radio.estimated_snr_db ?? null;
  const bandwidth = metrics.bandwidth_hz;

  const reqSnrDb = metrics.required_snr_db ?? REQ_SNR_DB;
  const marginDb = snrDb != null ? snrDb - reqSnrDb : null;
  const capacityMbps =
    absolute && bandwidth > 0 && snrDb != null
      ? (bandwidth / 1.0e6) * Math.log2(1.0 + Math.pow(10.0, snrDb / 10.0))
      : null;

  let status = "neutral";
  if (marginDb != null) {
    if (marginDb >= 10.0) status = "good";
    else if (marginDb >= 0.0) status = "warn";
    else status = "bad";
  }

  return {
    rx_dbm: rxDbm,
    noise_dbm: noise,
    snr_db: snrDb,
    margin_db: marginDb,
    capacity_mbps: capacityMbps,
    modulation_label: metrics.modulation_label || "QPSK",
    status
  };
}

const FONT = {
  // Tabular figures keep tooltip numbers from jittering as values change.
  fontFamily: "ui-monospace, SFMono-Regular, Menlo, monospace",
  fontVariantNumeric: "tabular-nums"
};

function fmtNum(value, digits) {
  const n = Number(value);
  return Number.isFinite(n) ? n.toFixed(digits) : String(value);
}

// Clean axis ticks across magnitudes: absolute-mode I/Q magnitudes are
// ~0.002..0.005, so a fixed toFixed would print "0.00"; 2 significant digits
// stay legible from 1e-5 up to the unit-scale AGC range.
function formatAxisValue(value) {
  const n = Number(value);
  if (!Number.isFinite(n)) return String(value);
  if (n === 0) return "0";
  const mag = Math.abs(n);
  if (mag < 0.01) return n.toPrecision(2);
  if (mag < 1) return n.toFixed(3);
  return n.toFixed(2);
}

// Real frequency of DFT bin i for an N-point transform: bin i (0 <= i <= N/2)
// sits at exactly i * sampleRate / N Hz, so bin N/2 is Nyquist (sampleRate/2).
// The server sends linear magnitudes; we plot them in dB to match the axis.
function spectrumHz(index, count, sampleRate) {
  const rate = Number(sampleRate) || 48000;
  if (!count) return 0;
  return (Number(index) * rate) / count;
}

function formatHz(hz) {
  const v = Math.abs(Number(hz)) || 0;
  if (v >= 1e6) return `${fmtNum(v / 1e6, 2)} MHz`;
  if (v >= 1e3) return `${fmtNum(v / 1e3, 2)} kHz`;
  return `${fmtNum(v, 0)} Hz`;
}

function formatSignedHz(hz) {
  const v = Number(hz);
  if (!Number.isFinite(v)) return "0 Hz";
  return v > 0 ? "+" + formatHz(v) : v < 0 ? "-" + formatHz(-v) : "0 Hz";
}

function decimateHistory(history, limit) {
  const max = limit || 200;
  if (!history || history.length <= max) return history || [];
  const step = Math.ceil(history.length / max);
  const out = [];
  for (let i = 0; i < history.length; i += step) out.push(history[i]);
  const last = history[history.length - 1];
  if (out[out.length - 1] !== last) out.push(last);
  return out;
}

function tooltipBase() {
  return {
    trigger: "item",
    backgroundColor: ECHARTS_THEME.tooltip.backgroundColor,
    borderColor: ECHARTS_THEME.tooltip.borderColor,
    borderWidth: 1,
    padding: [6, 10],
    textStyle: {
      color: ECHARTS_THEME.tooltip.textStyle.color,
      fontSize: Math.max(11, ECHARTS_THEME.tooltip.textStyle.fontSize || 11),
      ...FONT
    }
  };
}

export const DspCharts = {
  mounted() {
    this.charts = {};
    this.history = [];
    this.lastTick = -1;
    this.lastWaterfallTick = -1;
    this.pendingFrame = null;
    this.currentSampleRate = this.resolveSampleRate(null);
    this.raf = null;
    this.observer = null;
    this.observers = [];
    this._lastFrame = null;
    this._frozen = null;
    this.badges = {};
    this.el.querySelectorAll("[data-chart-badge]").forEach((badge) => {
      this.badges[badge.dataset.chartBadge] = badge;
    });
    this._boundPdpHover = null;
    this._boundPathHover = null;
    this._boundDockClick = null;
    this._highlightedPdpIdx = null;
    this._pdpKey = null;
    this._chartBars = {};
    this.waterfall = null;
    this.waterfallOn = false;
    try {
      this.waterfallOn = localStorage.getItem("chronos.waterfall") === "1";
    } catch (e) {
      this.waterfallOn = false;
    }

    const benchMode = Boolean(this.el.closest(".measurement-shell"));
    const palette = lightBenchPalette(this.el);
    if (palette) {
      Object.assign(ECHARTS_THEME.textStyle, { color: palette.ink });
      Object.assign(ECHARTS_THEME.axis, { line: palette.border, label: palette.muted, splitLine: palette.grid });
      Object.assign(ECHARTS_THEME.tooltip, { backgroundColor: palette.raised, borderColor: palette.border });
      ECHARTS_THEME.tooltip.textStyle.color = palette.ink;
      Object.assign(ECHARTS_THEME.series, {
        waveform: palette.signal, constellation: palette.signal, spectrum: palette.edge, ber: palette.warm
      });
      Object.assign(ECHARTS_THEME.area, {
        waveform: palette.signal + "16", constellation: palette.signal + "16",
        spectrum: palette.edge + "16", ber: palette.warm + "16"
      });
    }
    const storageKey = benchMode ? "chronos.benchTelemetryMode" : "chronos.telemetryMode";
    const validModes = ["overview", "all", "constellation", "waveform", "spectrum", "pdp", "ber", "hf"];
    let restoredMode = null;
    try {
      const stored = localStorage.getItem(storageKey);
      if (stored && validModes.includes(stored)) restoredMode = stored;
    } catch (e) {
      restoredMode = null;
    }
    if (restoredMode) {
      this.el.dataset.telemetryMode = restoredMode;
    } else {
      this.el.dataset.telemetryMode = benchMode ? "waveform" : this.el.dataset.telemetryMode || "overview";
    }

    this.resize = this.resize.bind(this);
    this.renderFrame = this.renderFrame.bind(this);
    this.resizeVisible = this.resizeVisible.bind(this);

    const telemetryRoot = this.el.closest(".telemetry") || this.el;
    this._telemetryRoot = telemetryRoot;
    if (benchMode) {
      telemetryRoot.querySelector("[data-evidence-title]").textContent = "Evidence";
      this.el.querySelector('[data-chart="waveform"] figcaption span').textContent = "Waveform · I (renderer amplitude)";
      telemetryRoot.querySelector("[data-evidence-receiver]").textContent = "RX · —";
      telemetryRoot.querySelector(".bench-plot-options").open = false;
      telemetryRoot.querySelector("[data-bench-walk-toggle]").hidden = false;
    }
    this.waveEvidence = this.el.closest(".measurement-shell") ? new BenchWaveEvidence(telemetryRoot, {
      showWaveform: () => telemetryRoot.querySelector('[data-telemetry-tab="waveform"]')?.click(),
      paint: () => this.paintBenchWaveform(),
      announce: (message) => window.toast?.(message)
    }) : null;
    const syncPlotTabs = (selectedMode) => {
      telemetryRoot.querySelectorAll("button[data-telemetry-tab]").forEach((btn) => {
        const isActive = btn.dataset.telemetryTab === selectedMode;
        btn.id = "plot-tab-" + btn.dataset.telemetryTab;
        btn.setAttribute("aria-controls", this.el.id);
        btn.setAttribute("aria-selected", String(isActive));
        btn.classList.toggle("is-active", isActive);
        btn.tabIndex = isActive ? 0 : -1;
        if (isActive) this.el.setAttribute("aria-labelledby", btn.id);
      });
    };
    this.el.setAttribute("role", "tabpanel");
    syncPlotTabs(this.el.dataset.telemetryMode);
    this.waveEvidence?.setMode(this.el.dataset.telemetryMode);
    this._boundPlotKeys = (event) => {
      const active = event.target.closest("button[data-telemetry-tab]");
      if (!active || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
      const tabs = Array.from(telemetryRoot.querySelectorAll("button[data-telemetry-tab]"));
      const index = tabs.indexOf(active);
      const destination = event.key === "Home" ? 0 : event.key === "End" ? tabs.length - 1 :
        (index + (event.key === "ArrowLeft" ? -1 : 1) + tabs.length) % tabs.length;
      event.preventDefault();
      tabs[destination].click();
      tabs[destination].focus();
    };
    telemetryRoot.addEventListener("keydown", this._boundPlotKeys);
    this._boundDockClick = (event) => {
      const tabBtn = event.target.closest("button[data-telemetry-tab]");
      if (tabBtn) {
        const tab = tabBtn.dataset.telemetryTab;
        this.el.dataset.telemetryMode = tab;
        this.waveEvidence?.setMode(tab);
        syncPlotTabs(tab);
        try {
          localStorage.setItem(storageKey, tab);
        } catch (e) {}
        requestAnimationFrame(() => this.resizeVisible());
        return;
      }
      const walkTools = event.target.closest("button[data-bench-walk-toggle]");
      if (walkTools) {
        const open = walkTools.getAttribute("aria-pressed") !== "true";
        walkTools.setAttribute("aria-pressed", String(open));
        telemetryRoot.classList.toggle("bench-walk-open", open);
        return;
      }
      const freezeBtn = event.target.closest("button[data-telemetry-freeze]");
      if (freezeBtn) {
        if (this.waveEvidence) {
          this.waveEvidence.toggleFreeze();
          return;
        }
        const isFrozen = freezeBtn.getAttribute("aria-pressed") === "true";
        if (!isFrozen) {
          const dspF = (this._lastFrame && this._lastFrame.dsp) || {};
          const srF = this.resolveSampleRate(this._lastFrame);
          const specRawF = dspF.spectrum || [];
          const nBinsF = specRawF.length;
          const halfF = Math.floor(nBinsF / 2) + 1;
          this._frozen = {
            constellation: (dspF.constellation || []).map((p) => [p[0], p[1]]),
            waveform: (dspF.waveform || []).map((v, i) => [i, v]),
            spectrum: specRawF.slice(0, halfF).map((v, i) => [spectrumHz(i, nBinsF, srF), 20 * Math.log10(Math.max(Number(v) || 0, 1e-6))]),
            hf: this._lastHf ? this._lastHf.points.slice() : []
          };
          const ghostC = this.charts.constellation;
          const ghostCE = document.getElementById("chart-constellation");
          if (ghostC && ghostCE && ghostCE.clientWidth >= 8) ghostC.setOption({ series: [{}, {}, {}, { data: this._frozen.constellation }] });
          const ghostW = this.charts.waveform;
          const ghostWE = document.getElementById("chart-waveform");
          if (ghostW && ghostWE && ghostWE.clientWidth >= 8) ghostW.setOption({ series: [{}, { data: this._frozen.waveform }] });
          const ghostS = this.charts.spectrum;
          const ghostSE = document.getElementById("chart-spectrum");
          if (ghostS && ghostSE && ghostSE.clientWidth >= 8) ghostS.setOption({ series: [{}, { data: this._frozen.spectrum }] });
          const ghostHf = this.charts.hf;
          const ghostHfE = document.getElementById("chart-hf");
          if (this._frozen.hf && ghostHf && ghostHfE && ghostHfE.clientWidth >= 8) ghostHf.setOption({ series: [{}, { data: this._frozen.hf }] });
          freezeBtn.setAttribute("aria-pressed", "true");
          freezeBtn.classList.add("is-active");
          freezeBtn.textContent = "Unfreeze";
        } else {
          this._frozen = null;
          const ghostC = this.charts.constellation;
          const ghostCE = document.getElementById("chart-constellation");
          if (ghostC && ghostCE && ghostCE.clientWidth >= 8) ghostC.setOption({ series: [{}, {}, {}, { data: [] }] });
          const ghostW = this.charts.waveform;
          const ghostWE = document.getElementById("chart-waveform");
          if (ghostW && ghostWE && ghostWE.clientWidth >= 8) ghostW.setOption({ series: [{}, { data: [] }] });
          const ghostS = this.charts.spectrum;
          const ghostSE = document.getElementById("chart-spectrum");
          if (ghostS && ghostSE && ghostSE.clientWidth >= 8) ghostS.setOption({ series: [{}, { data: [] }] });
          const ghostHf = this.charts.hf;
          const ghostHfE = document.getElementById("chart-hf");
          if (ghostHf && ghostHfE && ghostHfE.clientWidth >= 8) ghostHf.setOption({ series: [{}, { data: [] }] });
          freezeBtn.setAttribute("aria-pressed", "false");
          freezeBtn.classList.remove("is-active");
          freezeBtn.textContent = "Freeze";
        }
        return;
      }
      const waterfallBtn = event.target.closest("button[data-waterfall-toggle]");
      if (waterfallBtn) {
        this.waterfallOn = !this.waterfallOn;
        try {
          localStorage.setItem("chronos.waterfall", this.waterfallOn ? "1" : "0");
        } catch (e) {}
        waterfallBtn.setAttribute("aria-pressed", this.waterfallOn ? "true" : "false");
        waterfallBtn.classList.toggle("is-active", this.waterfallOn);
        const wfEl = document.getElementById("chart-spectrum-waterfall");
        const specEl = document.getElementById("chart-spectrum");
        if (wfEl) {
          wfEl.hidden = !this.waterfallOn;
          wfEl.style.visibility = this.waterfallOn ? "visible" : "hidden";
        }
        if (specEl) {
          specEl.hidden = this.waterfallOn;
          specEl.style.visibility = this.waterfallOn ? "hidden" : "visible";
        }
        if (this.waterfallOn) {
          this.ensureWaterfall();
          if (this.waterfall) this.waterfall.resize();
          requestAnimationFrame(() => {
            if (this.waterfall) this.waterfall.resize();
            this.resizeVisible();
          });
        } else {
          requestAnimationFrame(() => this.resizeVisible());
        }
        return;
      }
      const expandBtn = event.target.closest("button[data-telemetry-expand]");
      if (expandBtn) {
        const telemetryEl = this.el.closest(".telemetry") || telemetryRoot;
        const workspaceMain = document.querySelector(".workspace-main");
        const isExpanded = document.documentElement.getAttribute("data-dock") === "expanded";
        if (isExpanded) {
          telemetryEl.removeAttribute("data-dock");
          document.documentElement.removeAttribute("data-dock");
          if (workspaceMain) workspaceMain.removeAttribute("data-dock");
        } else {
          telemetryEl.setAttribute("data-dock", "expanded");
          document.documentElement.setAttribute("data-dock", "expanded");
          if (workspaceMain) workspaceMain.setAttribute("data-dock", "expanded");
        }
        expandBtn.textContent = isExpanded ? "Expand" : "Compact";
        expandBtn.setAttribute("aria-pressed", isExpanded ? "false" : "true");
        if (telemetryEl.closest(".measurement-shell")) window.dispatchEvent(new Event("resize"));
        requestAnimationFrame(() => this.resizeVisible());
      }
    };
    telemetryRoot.addEventListener("click", this._boundDockClick);

    this._boundPathHover = (event) => {
      if (!this.charts.pdp) return;
      const detail = event.detail || {};
      const idx = typeof detail.index === "number" ? detail.index : null;
      const key = detail.key != null ? String(detail.key) : null;
      if (this._highlightedPdpIdx === idx && this._pdpKey === key) return;
      this._highlightedPdpIdx = idx;
      this._pdpKey = key;
      const items = this._pdpItems || [];
      const nextItems = items.map((item) => {
        const isMatch =
          idx != null &&
          (item.index === idx || (item.indices && item.indices.includes(idx)));
        const base = { ...item, itemStyle: { ...(item.originalItemStyle || item.itemStyle || {}) } };
        if (isMatch) {
          const color =
            (item.itemStyle && item.itemStyle.color) ||
            (item.originalItemStyle && item.originalItemStyle.color);
          base.itemStyle = {
            ...(item.originalItemStyle || item.itemStyle || {}),
            color,
            borderColor: ECHARTS_THEME.tooltip.textStyle.color,
            borderWidth: 2
          };
        }
        return base;
      });
      const el = document.getElementById("chart-pdp");
      if (el && el.clientWidth >= 8) {
        this.charts.pdp.setOption({ series: [{ data: nextItems }] });
      }
    };
    window.addEventListener("chronos:path-hover", this._boundPathHover);

    this.handleEvent("sim_history_reset", () => {
      this.clearHistory();
      this.waveEvidence?.invalidate("missing");
    });
    this.handleEvent("bench_measurement_stale", () => this.waveEvidence?.invalidate());
    this.handleEvent("sim_frame", (frame) => {
      this.waveEvidence?.observe(frame);
      if (benchMode) telemetryRoot.querySelector("[data-evidence-receiver]").textContent = "RX · " + (frame.metrics?.rx_id || "—");
      this.onFrame(frame);
    });

    if (!window.echarts) {
      this.el.querySelectorAll(".chart").forEach((el) => {
        el.textContent = "Chart library failed to load.";
      });
      return;
    }

    ["constellation", "waveform", "spectrum", "ber", "pdp", "hf"].forEach((id) => {
      const el = document.getElementById(`chart-${id}`);
      if (!el) return;
      if (el.clientWidth < 8 || el.clientHeight < 8) {
        this.charts[id] = null;
        return;
      }
      const chart = window.echarts.init(el, null, { renderer: "canvas" });
      this.charts[id] = chart;
      chart.setOption(this.optionsFor(id), true);
    });

    // Restore the persisted waterfall toggle state (if any) on load.
    document.querySelectorAll("button[data-waterfall-toggle]").forEach((btn) => {
      btn.setAttribute("aria-pressed", this.waterfallOn ? "true" : "false");
      btn.classList.toggle("is-active", this.waterfallOn);
    });
    if (this.waterfallOn) {
      const wfEl = document.getElementById("chart-spectrum-waterfall");
      const specEl = document.getElementById("chart-spectrum");
      if (wfEl) {
        wfEl.hidden = false;
        wfEl.style.visibility = "visible";
      }
      if (specEl) {
        specEl.hidden = true;
        specEl.style.visibility = "hidden";
      }
    }
    this.ensureWaterfall();

    this._boundPdpHover = (params) => {
      const d = params && params.data;
      if (!d) return;
      const key = d.kind && d.index != null ? `${d.kind}:${d.index}` : null;
      window.dispatchEvent(
        new CustomEvent("chronos:pdp-hover", {
          detail: { origin: "pdp", key, index: d.index != null ? d.index : null, kind: d.kind || null, indices: d.indices || null, count: d.count != null ? d.count : null }
        })
      );
    };
    const pdpChart = this.charts.pdp;
    if (pdpChart) {
      pdpChart.__pdpBound = true;
      pdpChart.on("mouseover", this._boundPdpHover);
      pdpChart.on("mouseout", () => {
        window.dispatchEvent(new CustomEvent("chronos:pdp-hover", { detail: { origin: "pdp", key: null } }));
      });
    }
    if (pdpChart) {
      this._pdpMouseout = () => {};
    }

    if (typeof ResizeObserver !== "undefined") {
      this.observers = [];
      ["constellation", "waveform", "spectrum", "ber", "pdp", "hf"].forEach((id) => {
        const el = document.getElementById(`chart-${id}`);
        if (!el) return;
        const observer = new ResizeObserver((entries) => {
          for (const entry of entries) {
            const width = entry.contentRect ? entry.contentRect.width : entry.target.clientWidth;
            const height = entry.contentRect ? entry.contentRect.height : entry.target.clientHeight;
            if (width < 8 || height < 8) continue;
            const targetId = entry.target.id.replace("chart-", "");
            let chart = this.charts[targetId];
            if (!chart) {
              if (!window.echarts) continue;
              chart = window.echarts.init(entry.target, null, { renderer: "canvas" });
              this.charts[targetId] = chart;
              if (entry.target.clientWidth >= 8) chart.setOption(this.optionsFor(targetId), true);
              if (targetId === "pdp" && this._boundPdpHover && !chart.__pdpBound) {
                chart.__pdpBound = true;
                chart.on("mouseover", this._boundPdpHover);
                chart.on("mouseout", () => {
                  window.dispatchEvent(new CustomEvent("chronos:pdp-hover", { detail: { origin: "pdp", key: null } }));
                });
              }
            }
            chart.resize();
            if (this._lastFrame) this.renderFrame(this._lastFrame);
          }
        });
        observer.observe(el);
        this.observers.push(observer);
      });
      const wfCanvasEl = document.getElementById("chart-spectrum-waterfall");
      if (wfCanvasEl) {
        const wfObserver = new ResizeObserver((entries) => {
          for (const entry of entries) {
            const width = entry.contentRect ? entry.contentRect.width : entry.target.clientWidth;
            const height = entry.contentRect ? entry.contentRect.height : entry.target.clientHeight;
            if (width < 8 || height < 8) continue;
            if (this.waterfallOn) {
              if (!this.waterfall) this.ensureWaterfall();
              if (this.waterfall) this.waterfall.resize();
            }
          }
        });
        wfObserver.observe(wfCanvasEl);
        this.observers.push(wfObserver);
      }
    } else {
      window.addEventListener("resize", this.resize);
    }

    requestAnimationFrame(() => this.resizeVisible());
  },

  resizeVisible() {
    ["constellation", "waveform", "spectrum", "ber", "pdp", "hf"].forEach((id) => {
      const el = document.getElementById(`chart-${id}`);
      if (!el) return;
      if (el.clientWidth < 8 || el.clientHeight < 8) return;
      let chart = this.charts[id];
      if (!chart) {
        if (!window.echarts) return;
        chart = window.echarts.init(el, null, { renderer: "canvas" });
        this.charts[id] = chart;
        chart.setOption(this.optionsFor(id), true);
        if (id === "pdp" && this._boundPdpHover && !chart.__pdpBound) {
          chart.__pdpBound = true;
          chart.on("mouseover", this._boundPdpHover);
          chart.on("mouseout", () => {
            window.dispatchEvent(new CustomEvent("chronos:pdp-hover", { detail: { origin: "pdp", key: null } }));
          });
        }
      }
      chart.resize();
      if (this._lastFrame) this.renderFrame(this._lastFrame);
    });
    if (this.waterfallOn) {
      if (!this.waterfall) this.ensureWaterfall();
      if (this.waterfall) this.waterfall.resize();
    }
  },

  clearHistory() {
    this.history = [];
    this.lastTick = -1;
    this.lastWaterfallTick = -1;
    this.pendingFrame = null;
    this._pendingWaterfallPush = false;
    if (this.waterfall) this.waterfall.clear();
  },

  onFrame(frame) {
    if (!this.charts || !window.echarts) return;
    const tick = Number.isFinite(frame.tick) ? frame.tick : 0;
    if (tick < this.lastTick) this.clearHistory();

    const ber =
      frame.metrics && Number.isFinite(Number(frame.metrics.ber)) ? Number(frame.metrics.ber) : 0;
    const sample = { tick, ber };
    if (tick === this.lastTick) {
      this.history[this.history.length - 1] = sample;
    } else {
      this.history.push(sample);
    }
    this.lastTick = tick;
    this._pendingWaterfallPush = true;
    // Keep full history; decimation happens at render time (see decimateHistory)
    // so the trace stays complete without unbounded setOption payloads.
    if (this.history.length > 5000) this.history.splice(0, this.history.length - 5000);

    this.pendingFrame = frame;
    if (this.raf) return;
    this.raf = requestAnimationFrame(() => {
      this.raf = null;
      this.renderFrame(this.pendingFrame);
    });
  },

  renderFrame(frame) {
    if (!frame) return;

    const dsp = frame.dsp || {};
    const constellation = dsp.constellation || [];
    const waveform = this.waveEvidence
      ? this.waveEvidence.trace?.points || []
      : (dsp.waveform || []).map((value, index) => [index, value]);
    const spectrumRaw = dsp.spectrum || [];
    const sampleRate = this.resolveSampleRate(frame);
    // SimFrame.spectrum/2 returns a full N-point DFT in bin order (0..N-1);
    // only the nonnegative bins 0..N/2 are physically distinct, so plot those
    // at their exact frequencies, converted from linear magnitude to dB.
    const nBins = spectrumRaw.length;
    const halfCount = Math.floor(nBins / 2) + 1;
    const spectrum = spectrumRaw.slice(0, halfCount).map((value, index) => [
      spectrumHz(index, nBins, sampleRate),
      20 * Math.log10(Math.max(Number(value) || 0, 1e-6))
    ]);
    const ber = decimateHistory(this.history, 200).map((entry) => [entry.tick, entry.ber]);
    const pdp = buildPdpData(frame.paths || [], sampleRate);
    const metricsForHf = frame.metrics || {};
    const carrierHz = Number(metricsForHf.carrier_freq_hz) || 2.4e9;
    const bandwidthHz =
      Number.isFinite(Number(metricsForHf.bandwidth_hz)) && Number(metricsForHf.bandwidth_hz) > 0
        ? Number(metricsForHf.bandwidth_hz)
        : sampleRate;
    const hf = buildHfData(frame.paths || [], carrierHz, bandwidthHz);
    this._lastHf = { points: hf.items };
    this._sampleRate = sampleRate;
    this.currentSampleRate = sampleRate;
    this._pdpUnit = pdp.unit;
    this._lastFrame = frame;
    this._pdpItems = pdp.items;
    this._pdpSpread = pdp.spread;
    this._pdpUnitForBadge = pdp.unit;

    // Symmetric autoscale around the actual peak |I|,|Q| with 1.25x headroom.
    // In :absolute mode received amplitudes are ~0.002..0.005, so the floor
    // sits at 1e-5 (not 1.0): a unit floor would collapse QPSK clouds to a
    // dot at the origin. The 1.0 bound is only the fallback when there are
    // no non-zero samples; the 4.0 cap keeps a single outlier from flattening
    // the constellation. Tick interval equals the bound (3 ticks: -bound, 0,
    // +bound) so labels stay readable at any magnitude.
    let bound = 1.0;
    {
      let peak = 0;
      const consider = (points) => {
        if (!points || !points.length) return;
        for (const p of points) {
          const m = Math.max(Math.abs(Number(p && p[0]) || 0), Math.abs(Number(p && p[1]) || 0));
          if (m > peak) peak = m;
        }
      };
      consider(constellation);
      if (this._frozen && this._frozen.constellation && this._frozen.constellation.length) {
        consider(this._frozen.constellation);
      }
      if (Number.isFinite(peak) && peak > 0) bound = Math.min(Math.max(peak * 1.25, 1e-5), 4.0);
    }
    const tickInterval = bound;

    // Ideal QPSK target crosshairs from mean-square power.
    let meanSq = 0;
    if (constellation.length) {
      let sum = 0;
      for (const p of constellation) {
        const i = Number(p && p[0]) || 0;
        const q = Number(p && p[1]) || 0;
        sum += i * i + q * q;
      }
      meanSq = sum / constellation.length;
    }
    let a = meanSq > 0 ? Math.sqrt(meanSq / 2) : bound * 0.55;
    if (!Number.isFinite(a) || a <= 0) a = bound * 0.55;
    a = Math.min(Math.max(a, bound * 0.12), bound * 0.75);

    const modId = (frame && frame.metrics && frame.metrics.modulation) || "qpsk";
    const modLabel = (frame && frame.metrics && frame.metrics.modulation_label) || (modId === "bpsk" ? "BPSK" : modId === "qam16" ? "16-QAM" : modId === "qam64" ? "64-QAM" : "QPSK");
    const evmScale = a * Math.sqrt(2);
    const qam16Levels = [-3, -1, 1, 3].map((v) => v / Math.sqrt(10));
    const qam64Levels = [-7, -5, -3, -1, 1, 3, 5, 7].map((v) => v / Math.sqrt(42));
    const nearestLevel = (levels, value) => {
      let best = levels[0];
      let bestDist = Math.abs(value - best);
      for (let k = 1; k < levels.length; k++) {
        const dist = Math.abs(value - levels[k]);
        if (dist < bestDist) {
          bestDist = dist;
          best = levels[k];
        }
      }
      return best;
    };

    let meanErrSq = 0;
    if (constellation.length) {
      let errSum = 0;
      for (const p of constellation) {
        const i = Number(p && p[0]) || 0;
        const q = Number(p && p[1]) || 0;
        let refI;
        let refQ;
        if (modId === "bpsk") {
          refI = i >= 0 ? 1 : -1;
          refQ = 0;
        } else if (modId === "qam16") {
          const ui = evmScale > 0 ? i / evmScale : 0;
          const uq = evmScale > 0 ? q / evmScale : 0;
          refI = nearestLevel(qam16Levels, ui);
          refQ = nearestLevel(qam16Levels, uq);
        } else if (modId === "qam64") {
          const ui = evmScale > 0 ? i / evmScale : 0;
          const uq = evmScale > 0 ? q / evmScale : 0;
          refI = nearestLevel(qam64Levels, ui);
          refQ = nearestLevel(qam64Levels, uq);
        } else {
          refI = i >= 0 ? 1 / Math.sqrt(2) : -1 / Math.sqrt(2);
          refQ = q >= 0 ? 1 / Math.sqrt(2) : -1 / Math.sqrt(2);
        }
        const ti = refI * evmScale;
        const tq = refQ * evmScale;
        errSum += (i - ti) * (i - ti) + (q - tq) * (q - tq);
      }
      meanErrSq = errSum / constellation.length;
    }
    const evmPct = a > 1e-9 ? Math.sqrt(meanErrSq / (2 * a * a)) * 100 : null;

    const constellationTargets =
      modId === "bpsk"
        ? [[-evmScale, 0], [evmScale, 0]]
        : modId === "qam16"
          ? qam16Levels.flatMap((i) => qam16Levels.map((q) => [i * evmScale, q * evmScale]))
          : modId === "qam64"
            ? qam64Levels.flatMap((i) => qam64Levels.map((q) => [i * evmScale, q * evmScale]))
            : [[-a, -a], [-a, a], [a, -a], [a, a]];

    const constellationEl = document.getElementById("chart-constellation");
    if (this.charts.constellation && constellationEl && constellationEl.clientWidth >= 8) {
      this.charts.constellation.setOption({
        xAxis: { min: -bound, max: bound, interval: tickInterval },
        yAxis: { min: -bound, max: bound, interval: tickInterval },
        series: [
          { data: constellation },
          { data: constellationTargets },
          { data: constellation },
          { data: this._frozen ? this._frozen.constellation : [] }
        ]
      });
    }
    const waveformEl = document.getElementById("chart-waveform");
    if (this.waveEvidence) {
      this.paintBenchWaveform();
    } else if (this.charts.waveform && waveformEl && waveformEl.clientWidth >= 8) {
      this.charts.waveform.setOption({ series: [{ data: waveform }, { data: this._frozen ? this._frozen.waveform : [] }] });
    }
    // Spectrum peak for markPoint and badge.
    let peak = null;
    let peakHz = null;
    let peakDb = null;
    if (spectrum.length) {
      let bestIdx = 0;
      let bestVal = -Infinity;
      for (let i = 0; i < spectrum.length; i++) {
        const v = spectrum[i][1];
        if (v > bestVal) {
          bestVal = v;
          bestIdx = i;
        }
      }
      peakHz = spectrum[bestIdx][0];
      peakDb = spectrum[bestIdx][1];
      peak = [peakHz, peakDb];
    }
    if (this.waterfallOn && this._pendingWaterfallPush && this.pendingFrame === frame) {
      // Waterfall mode: stream the half-spectrum dB row straight into the
      // spectrogram only on newly arrived frames (never on resize/tab redraws)
      // and keep live updates running even when a comparison trace is pinned.
      this._pendingWaterfallPush = false;
      if (!this.waterfall) this.ensureWaterfall();
      if (this.waterfall && spectrum.length) {
        this.waterfall.push(spectrum.map((pt) => pt[1]), frame.tick === this.lastWaterfallTick);
        this.lastWaterfallTick = frame.tick;
      }
    }
    const spectrumEl = document.getElementById("chart-spectrum");
    if (!this.waterfallOn && this.charts.spectrum && spectrumEl && spectrumEl.clientWidth >= 8) {
      const fMax = sampleRate / 2;
      this.charts.spectrum.setOption({
        xAxis: {
          name: formatHz(fMax).split(" ").pop(),
          max: fMax
        },
        series: [
          {
            data: spectrum,
            markPoint: {
              symbol: "circle",
              symbolSize: 7,
              label: {
                show: true,
                position: "top",
                distance: 6,
                fontSize: 11,
                color: ECHARTS_THEME.tooltip.textStyle.color,
                formatter: (params) => {
                  const c = params && params.data && params.data.coord;
                  if (!c) return "";
                  return `${formatHz(c[0])} · ${fmtNum(c[1], 1)} dB`;
                }
              },
              data: peak ? [{ name: "peak", coord: peak }] : []
            }
          },
          { data: this._frozen ? this._frozen.spectrum : [] }
        ]
      });
    }
    const berEl = document.getElementById("chart-ber");
    if (this.charts.ber && berEl && berEl.clientWidth >= 8) {
      this.charts.ber.setOption({ series: [{ data: ber }] });
    }
    if (this.charts.pdp) {
      const xAxis = { name: pdp.unit };
      if (pdp.axisMax != null) xAxis.max = pdp.axisMax;
      const pdpEl = document.getElementById("chart-pdp");
      const itemsWithStyle = pdp.items.map((item) => ({
        ...item,
        itemStyle: { ...(item.itemStyle || {}) },
        originalItemStyle: { ...(item.itemStyle || {}) }
      }));
      this._pdpItems = itemsWithStyle;
      if (pdpEl && pdpEl.clientWidth >= 8) {
        this.charts.pdp.setOption({
          xAxis,
          yAxis: { min: undefined, max: pdp.yMax },
          series: [{ data: itemsWithStyle }]
        });
      }
    }
    const hfEl = document.getElementById("chart-hf");
    if (this.charts.hf && hfEl && hfEl.clientWidth >= 8) {
      this.charts.hf.setOption({
        xAxis: { min: -bandwidthHz / 2, max: bandwidthHz / 2 },
        series: [
          {
            data: hf.items,
            markPoint: {
              data: hf.notch ? [{ name: "Notch", coord: [hf.notch.dfHz, hf.notch.db] }] : []
            }
          },
          { data: this._frozen ? this._frozen.hf : [] }
        ]
      });
    }
    // Floating Link-Health HUD patch (SSR values are replaced per frame).
    {
      const hudHealth = linkHealth(frame);
      const hud = document.querySelector("[data-link-hud]");
      if (hud) {
        const dot = hud.querySelector("[data-hud-dot]");
        if (dot) {
          dot.dataset.hudStatus = hudHealth.status;
          dot.setAttribute("data-status", hudHealth.status);
          dot.dataset.status = hudHealth.status;
          dot.className = "link-hud-dot is-" + hudHealth.status;
        }
        const snrEl = hud.querySelector("[data-hud-snr]");
        if (snrEl) {
          snrEl.textContent =
            hudHealth.snr_db != null ? `${hudHealth.snr_db.toFixed(2)} dB` : "— dB";
        }
        const marginEl = hud.querySelector("[data-hud-margin]");
        if (marginEl) {
          marginEl.textContent =
            hudHealth.margin_db != null ? `${hudHealth.margin_db.toFixed(2)} dB` : "— dB";
        }
        const capEl = hud.querySelector("[data-hud-capacity]");
        if (capEl) {
          capEl.textContent =
            hudHealth.capacity_mbps != null
              ? `${hudHealth.capacity_mbps.toFixed(2)} Mbps`
              : "— Mbps";
        }
        const modEl = hud.querySelector("[data-hud-mod]");
        if (modEl) modEl.textContent = hudHealth.modulation_label;
      }
    }
    // Live badges.
    if (this.badges) {
      if (this.badges.constellation) this.badges.constellation.textContent = evmPct != null ? `${modLabel} \u00b7 EVM ${evmPct.toFixed(1)}%` : modLabel;
      if (this.badges.waveform) {
        let maxAbs = 0;
        for (const w of waveform) {
          const v = Math.abs(Number(w[1]) || 0);
          if (v > maxAbs) maxAbs = v;
        }
        this.badges.waveform.textContent = `±${fmtNum(maxAbs, 3)}`;
      }
      if (this.badges.spectrum) {
        this.badges.spectrum.textContent =
          peakHz != null && peakDb != null ? `${formatHz(peakHz)} · ${fmtNum(peakDb, 1)} dB` : "";
      }
      if (this.badges.ber) {
        let lastBer = null;
        if (ber.length) lastBer = ber[ber.length - 1][1];
        this.badges.ber.textContent = lastBer != null ? `BER ${fmtNum(lastBer, 4)}` : "";
      }
      if (this.badges.pdp) {
        const pathsLen = (frame.paths || []).length;
        this.badges.pdp.textContent = "\u03c3\u03c4 " + pdp.rmsSpread.toFixed(1) + " " + pdp.unit + " \u00b7 " + pathsLen + " paths";
      }
      if (this.badges.hf) {
        const bcLabel =
          hf.bcHz != null && Number.isFinite(hf.bcHz) ? formatHz(hf.bcHz) : "—";
        this.badges.hf.textContent = hf.notch
          ? `Bc ${bcLabel} · Fade ${hf.notch.db.toFixed(1)} dB`
          : `Bc ${bcLabel} · Flat`;
      }
    }
  },

  // The sample rate used to bin the PDP. The server pushes it on the frame
  // (SimServer.render_frame/1); the #sample-rate select is the live fallback —
  // a paused rate change pushes a fresh sim_frame and the rAF-deferred redraw
  // runs after LiveView patches the select to the same value.
  ensureWaterfall() {
    if (this.waterfall) return this.waterfall;
    const el = document.getElementById("chart-spectrum-waterfall");
    if (!el || typeof el.getContext !== "function") return null;
    try {
      this.waterfall = mountWaterfall(el);
    } catch (e) {
      this.waterfall = null;
      return null;
    }
    if (this.waterfall && this.waterfall.resize) this.waterfall.resize();
    return this.waterfall;
  },

  resolveSampleRate(frame) {
    const fromFrame = Number(frame && frame.sample_rate);
    if (Number.isFinite(fromFrame) && fromFrame > 0) return fromFrame;

    if (typeof document !== "undefined") {
      const select = document.getElementById("sample-rate");
      const fromDom = select ? Number(select.value) : NaN;
      if (Number.isFinite(fromDom) && fromDom > 0) return fromDom;
    }

    return 48000;
  },

  paintBenchWaveform() {
    const evidence = this.waveEvidence;
    const chart = this.charts?.waveform;
    const element = document.getElementById("chart-waveform");
    if (!evidence || !chart || !element || element.clientWidth < 8) return;
    chart.setOption({
      xAxis: {max: evidence.trace ? evidence.trace.points.length - 1 : null},
      series: [
        {
          name: "V · Displayed",
          smooth: false,
          data: evidence.trace?.points || [],
          markLine: {
            silent: true,
            symbol: "none",
            label: { show: false },
            lineStyle: { color: ECHARTS_THEME.axis.label, type: "dotted" },
            data: evidence.trace ? [{ xAxis: evidence.index }] : []
          }
        },
        { name: "B · Pinned", smooth: false, lineStyle: { opacity: 0.75 }, data: evidence.reference?.points || [] }
      ]
    });
  },

  disconnected() {
    this.waveEvidence?.invalidate();
  },

  optionsFor(id) {
    const base = {
      animation: 0,
      backgroundColor: "transparent",
      grid: { left: 48, right: 16, top: 14, bottom: 24, containLabel: true },
      textStyle: { ...ECHARTS_THEME.textStyle, ...FONT, fontSize: 11 }
    };

    if (id === "constellation") {
      return {
        ...base,
        grid: { left: 48, right: 18, top: 14, bottom: 24, containLabel: true },
        tooltip: {
          ...tooltipBase(),
          formatter: (params) => {
            const d = params && params.data;
            if (!d) return "";
            return `I ${fmtNum(d[0], 3)}<br/>Q ${fmtNum(d[1], 3)}`;
          }
        },
        xAxis: {
          type: "value",
          min: -1.6,
          max: 1.6,
          interval: 1.6,
          splitNumber: 2,
          name: "I",
          nameLocation: "middle",
          nameGap: 18,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          axisLine: { lineStyle: { color: ECHARTS_THEME.axis.line } },
          axisLabel: {
            color: ECHARTS_THEME.axis.label,
            fontSize: 11,
            hideOverlap: true,
            ...FONT,
            formatter: (v) => (Math.abs(v) < 1e-6 ? "0" : Number(v.toPrecision(2)).toString())
          },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        yAxis: {
          type: "value",
          min: -1.6,
          max: 1.6,
          interval: 1.6,
          splitNumber: 2,
          name: "Q",
          nameLocation: "middle",
          nameGap: 28,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          axisLine: { lineStyle: { color: ECHARTS_THEME.axis.line } },
          axisLabel: {
            color: ECHARTS_THEME.axis.label,
            fontSize: 11,
            ...FONT,
            formatter: (v) => (Math.abs(v) < 1e-6 ? "0" : Number(v.toPrecision(2)).toString())
          },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        series: [
          {
            type: "scatter",
            data: [],
            symbolSize: 9,
            itemStyle: { color: ECHARTS_THEME.area.constellation, opacity: 0.55 },
            silent: true,
            tooltip: { show: false },
            z: 2
          },
          {
            type: "scatter",
            data: [],
            symbol: "path://M-5,0 L5,0 M0,-5 L0,5",
            symbolSize: 10,
            itemStyle: { color: ECHARTS_THEME.axis.label, borderColor: ECHARTS_THEME.axis.label, borderWidth: 1 },
            silent: true,
            tooltip: { show: false },
            z: 2
          },
          {
            type: "scatter",
            data: [],
            symbolSize: 5,
            itemStyle: { color: ECHARTS_THEME.series.constellation, opacity: 0.9 },
            z: 3,
            markLine: {
              silent: true,
              symbol: "none",
              data: [{ xAxis: 0 }, { yAxis: 0 }],
              lineStyle: { color: ECHARTS_THEME.axis.line, width: 1 }
            }
          },
          {
            type: "scatter",
            data: [],
            symbolSize: 4,
            itemStyle: { color: ECHARTS_THEME.axis.label, opacity: 0.35 },
            silent: true,
            tooltip: { show: false },
            z: 1
          }
        ]
      };
    }

    if (id === "waveform") {
      const sampleRateW = this.resolveSampleRate(null);
      return {
        ...base,
        grid: { left: 48, right: 16, top: 14, bottom: this.waveEvidence ? 34 : 24, containLabel: true },
        tooltip: {
          ...tooltipBase(),
          trigger: "item",
          axisPointer: { type: "line" },
          formatter: (params) => {
            const d = params && params.data;
            if (!d) return "";
            const pair = Array.isArray(d) ? d : params.value;
            const x = pair ? pair[0] : null;
            const y = pair ? pair[1] : null;
            const liveRate = this.waveEvidence?.trace?.rate || this.currentSampleRate;
            const timeMs = x != null && liveRate ? (Number(x) / liveRate) * 1000 : null;
            const head = timeMs != null && Number.isFinite(timeMs) ? `t ${fmtNum(timeMs, 3)} ms<br/>` : "";
            return `${head}amp ${fmtNum(y, 4)}`;
          }
        },
        xAxis: {
          type: "value",
          name: this.waveEvidence ? "Sample index" : "",
          nameLocation: this.waveEvidence ? "middle" : "end",
          nameGap: this.waveEvidence ? 20 : 8,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitNumber: 3,
          axisLabel: {
            color: ECHARTS_THEME.axis.label,
            fontSize: 11,
            hideOverlap: true,
            ...FONT
          },
          splitLine: { show: false }
        },
        yAxis: {
          type: "value",
          scale: true,
          name: "",
          splitNumber: 2,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11, ...FONT },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        series: [
          {
            type: "line",
            data: [],
            showSymbol: false,
            smooth: true,
            lineStyle: { color: ECHARTS_THEME.series.waveform, width: 1.5 },
            areaStyle: {
              color: {
                type: "linear",
                x: 0,
                y: 0,
                x2: 0,
                y2: 1,
                colorStops: [
                  { offset: 0, color: ECHARTS_THEME.area.waveform },
                  { offset: 1, color: "transparent" }
                ]
              }
            }
          },
          {
            type: "line",
            data: [],
            showSymbol: false,
            smooth: true,
            silent: true,
            lineStyle: { color: ECHARTS_THEME.axis.label, width: 1, type: "dashed", opacity: 0.4 }
          }
        ]
      };
    }

    if (id === "ber") {
      return {
        ...base,
        grid: { left: 48, right: 16, top: 14, bottom: 24, containLabel: true },
        tooltip: {
          ...tooltipBase(),
          trigger: "axis",
          axisPointer: { type: "line" },
          formatter: (params) => {
            const point = params && params[0];
            return point
              ? `tick ${fmtNum(point.data[0], 0)}<br/>BER ${fmtNum(point.data[1], 4)}`
              : "";
          }
        },
        xAxis: {
          type: "value",
          splitNumber: 3,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitLine: { show: false }
        },
        yAxis: {
          type: "value",
          min: 0,
          max: 0.5,
          splitNumber: 4,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        series: [
          {
            type: "line",
            data: [],
            showSymbol: false,
            smooth: false,
            step: "middle",
            lineStyle: { color: ECHARTS_THEME.series.ber, width: 1.5 },
            areaStyle: {
              color: {
                type: "linear",
                x: 0,
                y: 0,
                x2: 0,
                y2: 1,
                colorStops: [
                  { offset: 0, color: ECHARTS_THEME.area.ber },
                  { offset: 1, color: "transparent" }
                ]
              }
            },
            markLine: {
              silent: true,
              symbol: "none",
              data: [{ yAxis: 0.05, name: "BER 0.05" }],
              lineStyle: { color: ECHARTS_THEME.axis.label, width: 1, type: "dashed" },
              label: { show: true, position: "insideEndTop", fontSize: 11, color: ECHARTS_THEME.axis.label, formatter: "BER 0.05" }
            }
          }
        ]
      };
    }

    if (id === "hf") {
      return {
        ...base,
        grid: { left: 48, right: 16, top: 14, bottom: 24, containLabel: true },
        tooltip: {
          ...tooltipBase(),
          trigger: "axis",
          axisPointer: { type: "line" },
          formatter: (params) => {
            const point = params && params[0];
            if (!point || !point.data) return "";
            const pair = Array.isArray(point.data) ? point.data : point.value;
            if (!pair) return "";
            return `Δf ${formatSignedHz(pair[0])}<br/>${fmtNum(pair[1], 1)} dB`;
          }
        },
        xAxis: {
          type: "value",
          name: "Δf",
          nameLocation: "end",
          nameGap: 8,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitNumber: 4,
          axisLabel: {
            color: ECHARTS_THEME.axis.label,
            fontSize: 11,
            hideOverlap: true,
            ...FONT,
            formatter: (v) => formatSignedHz(v)
          },
          splitLine: { show: false }
        },
        yAxis: {
          type: "value",
          min: -40,
          max: 0,
          splitNumber: 4,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11, formatter: "{value} dB", ...FONT },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        series: [
          {
            type: "line",
            data: [],
            showSymbol: false,
            smooth: true,
            lineStyle: { color: ECHARTS_THEME.series.spectrum, width: 1.5 },
            areaStyle: {
              color: {
                type: "linear",
                x: 0,
                y: 0,
                x2: 0,
                y2: 1,
                colorStops: [
                  { offset: 0, color: ECHARTS_THEME.area.spectrum },
                  { offset: 1, color: "transparent" }
                ]
              }
            },
            markPoint: {
              symbol: "circle",
              symbolSize: 7,
              itemStyle: { color: ECHARTS_THEME.series.ber },
              label: {
                show: true,
                position: "top",
                distance: 6,
                fontSize: 11,
                color: ECHARTS_THEME.tooltip.textStyle.color,
                formatter: (params) => {
                  const c = params && params.data && params.data.coord;
                  if (!c) return "";
                  return `${formatSignedHz(c[0])} · ${Number(c[1]).toFixed(1)} dB`;
                }
              },
              data: []
            }
          },
          {
            type: "line",
            data: [],
            showSymbol: false,
            smooth: true,
            silent: true,
            lineStyle: { color: ECHARTS_THEME.axis.label, width: 1, type: "dashed", opacity: 0.4 }
          }
        ]
      };
    }

    if (id === "pdp") {
      return {
        ...base,
        grid: { left: 56, right: 24, top: 26, bottom: 30, containLabel: true },
        tooltip: {
          ...tooltipBase(),
          formatter: (params) => {
            const d = params && params.data;
            if (!d) return "";
            const unit = (this._pdpUnit || "ns").replace("µs", "µs");
            return `${d.kind} #${d.index}<br/>+${fmtNum(d.value[0], 2)} ${unit} · ${fmtNum(d.value[1], 2)} dB`;
          }
        },
        xAxis: {
          type: "value",
          name: "ns",
          nameLocation: "end",
          nameGap: 6,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        yAxis: {
          type: "value",
          scale: true,
          splitNumber: 4,
          max: 6,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11, formatter: "{value} dB", ...FONT },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        series: [
          {
            type: "bar",
            barWidth: 5,
            data: [],
            itemStyle: { borderRadius: [3, 3, 0, 0] },
            emphasis: {
              focus: "self",
              itemStyle: { borderColor: ECHARTS_THEME.tooltip.textStyle.color, borderWidth: 1.5 }
            }
          }
        ]
      };
    }

    const isSpectrum = id === "spectrum";
    const sampleRate0 = this.resolveSampleRate(null);
    return {
      ...base,
      // Extra right pad keeps end labels ("24.00 kHz", "Samples") from
      // clipping/colliding at the chart edge; containLabel reserves label room.
      grid: { left: 48, right: 32, top: 28, bottom: 24, containLabel: true },
      tooltip: {
        ...tooltipBase(),
        trigger: isSpectrum ? "axis" : "item",
        axisPointer: { type: "line" },
        formatter: isSpectrum
          ? (params) => {
              const p = params && params[0];
              if (!p || !p.data) return "";
              const mag = Array.isArray(p.data) ? p.data[1] : p.value;
              const freq = Array.isArray(p.data) ? p.data[0] : p.axisValue;
              return `${formatHz(freq)}<br/>${fmtNum(mag, 3)} dB`;
            }
          : (params) => {
              const d = params && params.data;
              if (!d) return "";
              const pair = Array.isArray(d) ? d : params.value;
              const x = pair ? pair[0] : null;
              const y = pair ? pair[1] : null;
              const liveRate = this.currentSampleRate;
              const timeMs = x != null && liveRate ? (Number(x) / liveRate) * 1000 : null;
              const head = timeMs != null && Number.isFinite(timeMs) ? `t ${fmtNum(timeMs, 3)} ms<br/>` : "";
              return `${head}amp ${fmtNum(y, 4)}`;
            }
      },
      xAxis: isSpectrum
        ? {
            type: "value",
            name: formatHz(sampleRate0 / 2).split(" ").pop(),
            nameLocation: "end",
            nameGap: 8,
            nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
            min: 0,
            max: sampleRate0 / 2,
            splitNumber: 3,
            axisLabel: {
              color: ECHARTS_THEME.axis.label,
              fontSize: 11,
              hideOverlap: true,
              ...FONT,
              formatter: (v) => formatHz(v)
            },
            splitLine: { show: false }
          }
        : {
            type: "value",
            name: "",
            nameLocation: "end",
            nameGap: 8,
            nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
            splitNumber: 3,
            axisLabel: {
              color: ECHARTS_THEME.axis.label,
              fontSize: 11,
              hideOverlap: true,
              ...FONT
            },
            splitLine: { show: false }
          },
      yAxis: {
        type: "value",
        scale: true,
        name: isSpectrum ? "dB" : "",
        splitNumber: isSpectrum ? 3 : 2,
        axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11, ...FONT },
        splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
      },
      series: [
        {
          type: "line",
          data: [],
          showSymbol: false,
          smooth: true,
          lineStyle: {
            color: ECHARTS_THEME.series.spectrum,
            width: 1.5
          },
          areaStyle: {
            color: {
              type: "linear",
              x: 0,
              y: 0,
              x2: 0,
              y2: 1,
              colorStops: [
                { offset: 0, color: ECHARTS_THEME.area.spectrum },
                { offset: 1, color: "transparent" }
              ]
            }
          },
          markPoint: {
            symbol: "circle",
            symbolSize: 7,
            label: {
              show: true,
              position: "top",
              distance: 6,
              fontSize: 11,
              color: ECHARTS_THEME.tooltip.textStyle.color,
              formatter: (params) => {
                const c = params && params.data && params.data.coord;
                if (!c) return "";
                return `${formatHz(c[0])} · ${fmtNum(c[1], 1)} dB`;
              }
            },
            data: []
          }
        },
        {
          type: "line",
          data: [],
          showSymbol: false,
          smooth: true,
          silent: true,
          lineStyle: { color: ECHARTS_THEME.axis.label, width: 1, type: "dashed", opacity: 0.4 }
        }
      ]
    };
  },

  resize() {
    this.resizeVisible();
  },

  destroyed() {
    this.waveEvidence?.destroy();
    this.waveEvidence = null;
    if (this._boundPlotKeys) this._telemetryRoot?.removeEventListener("keydown", this._boundPlotKeys);
    this._boundPlotKeys = null;
    this._frozen = null;
    if (this.observers && this.observers.length) {
      this.observers.forEach((obs) => obs.disconnect());
      this.observers = [];
    }
    if (this.observer) {
      this.observer.disconnect();
      this.observer = null;
    } else if (typeof window !== "undefined") {
      window.removeEventListener("resize", this.resize);
    }
    if (this._boundPathHover) {
      window.removeEventListener("chronos:path-hover", this._boundPathHover);
      this._boundPathHover = null;
    }
    if (this._boundDockClick && this._telemetryRoot) {
      this._telemetryRoot.removeEventListener("click", this._boundDockClick);
      this._boundDockClick = null;
    }
    if (this.charts && this.charts.pdp && this._boundPdpHover) {
      this.charts.pdp.off("mouseover", this._boundPdpHover);
      this._boundPdpHover = null;
    }
    if (this.raf) cancelAnimationFrame(this.raf);
    if (this.waterfall) {
      this.waterfall.destroy();
      this.waterfall = null;
    }
    Object.values(this.charts || {}).forEach((chart) => {
      if (chart) chart.dispose();
    });
    this.charts = {};
  }
};
