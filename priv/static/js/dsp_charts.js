"use strict";

import { pathHexColor } from "./shared.js";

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
  if (!paths || !paths.length) return { unit: "ns", items: [], axisMax: null, yMax: 6 };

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
      // The bin takes its color/label from its strongest tap.
      if (gain > existing.peakGain) {
        existing.peakGain = gain;
        existing.kind = kind;
        existing.index = index;
      }
    } else {
      bins.set(bin, { bin, power: gain * gain, count: 1, peakGain: gain, kind, index });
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

  return { unit, items, axisMax, yMax };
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
    this.pendingFrame = null;
    this.currentSampleRate = this.resolveSampleRate(null);
    this.raf = null;
    this.observer = null;

    this.resize = this.resize.bind(this);
    this.renderFrame = this.renderFrame.bind(this);

    if (!window.echarts) {
      this.el.querySelectorAll(".chart").forEach((el) => {
        el.textContent = "Chart library failed to load.";
      });
      return;
    }

    ["constellation", "waveform", "spectrum", "ber", "pdp"].forEach((id) => {
      const el = document.getElementById(`chart-${id}`);
      if (!el) return;
      const chart = window.echarts.init(el, null, { renderer: "canvas" });
      this.charts[id] = chart;
      chart.setOption(this.optionsFor(id), true);
    });

    this.handleEvent("sim_frame", (frame) => this.onFrame(frame));

    if (typeof ResizeObserver !== "undefined") {
      this.observer = new ResizeObserver(this.resize);
      this.observer.observe(this.el);
    } else {
      window.addEventListener("resize", this.resize);
    }

    requestAnimationFrame(this.resize);
  },

  onFrame(frame) {
    if (!this.charts.constellation) return;

    if (typeof frame.tick === "number" && frame.tick <= this.lastTick) {
      this.history = [];
    }
    if (typeof frame.tick === "number") {
      this.lastTick = frame.tick;
    }

    const ber =
      frame.metrics && Number.isFinite(Number(frame.metrics.ber)) ? Number(frame.metrics.ber) : 0;
    this.history.push({ tick: frame.tick || 0, ber });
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
    const waveform = (dsp.waveform || []).map((value, index) => [index, value]);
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
    this._sampleRate = sampleRate;
    this.currentSampleRate = sampleRate;
    this._pdpUnit = pdp.unit;

    // Symmetric autoscale around the actual peak |I|,|Q| with 1.25x headroom.
    // In :absolute mode received amplitudes are ~0.002..0.005, so the floor
    // sits at 1e-5 (not 1.0): a unit floor would collapse QPSK clouds to a
    // dot at the origin. The 1.0 bound is only the fallback when there are
    // no non-zero samples; the 4.0 cap keeps a single outlier from flattening
    // the constellation. Tick interval scales with the bound (5 ticks) so
    // labels stay readable at any magnitude.
    let bound = 1.0;
    if (constellation.length) {
      let peak = 0;
      for (const p of constellation) {
        const m = Math.max(Math.abs(Number(p && p[0]) || 0), Math.abs(Number(p && p[1]) || 0));
        if (m > peak) peak = m;
      }
      if (Number.isFinite(peak) && peak > 0) bound = Math.min(Math.max(peak * 1.25, 1e-5), 4.0);
    }
    const tickInterval = bound / 2.5;

    if (this.charts.constellation) {
      this.charts.constellation.setOption({
        xAxis: { min: -bound, max: bound, interval: tickInterval },
        yAxis: { min: -bound, max: bound, interval: tickInterval },
        series: [{ data: constellation }]
      });
    }
    this.charts.waveform && this.charts.waveform.setOption({ series: [{ data: waveform }] });
    if (this.charts.spectrum) {
      const fMax = sampleRate / 2;
      this.charts.spectrum.setOption({
        xAxis: {
          name: formatHz(fMax).split(" ").pop(),
          max: fMax
        },
        series: [{ data: spectrum }]
      });
    }
    this.charts.ber && this.charts.ber.setOption({ series: [{ data: ber }] });
    if (this.charts.pdp) {
      const xAxis = { name: pdp.unit };
      if (pdp.axisMax != null) xAxis.max = pdp.axisMax;
      this.charts.pdp.setOption({
        xAxis,
        yAxis: { min: undefined, max: pdp.yMax },
        series: [{ data: pdp.items }]
      });
    }
  },

  // The sample rate used to bin the PDP. The server pushes it on the frame
  // (SimServer.render_frame/1); the #sample-rate select is the live fallback —
  // a paused rate change pushes a fresh sim_frame and the rAF-deferred redraw
  // runs after LiveView patches the select to the same value.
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
        grid: { left: 48, right: 16, top: 14, bottom: 24, containLabel: true },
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
          interval: 0.8,
          name: "I",
          nameLocation: "middle",
          nameGap: 18,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          axisLine: { lineStyle: { color: ECHARTS_THEME.axis.line } },
          axisLabel: {
            color: ECHARTS_THEME.axis.label,
            fontSize: 11,
            ...FONT,
            formatter: (v) => formatAxisValue(v)
          },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        yAxis: {
          type: "value",
          min: -1.6,
          max: 1.6,
          interval: 0.8,
          name: "Q",
          nameLocation: "middle",
          nameGap: 28,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          axisLine: { lineStyle: { color: ECHARTS_THEME.axis.line } },
          axisLabel: {
            color: ECHARTS_THEME.axis.label,
            fontSize: 11,
            ...FONT,
            formatter: (v) => formatAxisValue(v)
          },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine, type: "dashed" } }
        },
        series: [
          {
            type: "scatter",
            data: [],
            symbolSize: 5,
            itemStyle: { color: ECHARTS_THEME.series.constellation, opacity: 0.85 }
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
            lineStyle: { color: ECHARTS_THEME.series.ber, width: 1.5 }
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
            data: []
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
      grid: { left: 48, right: 32, top: 14, bottom: 24, containLabel: true },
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
            name: "sample",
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
        splitNumber: 4,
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
            color: id === "waveform" ? ECHARTS_THEME.series.waveform : ECHARTS_THEME.series.spectrum,
            width: 1.5
          }
        }
      ]
    };
  },

  resize() {
    Object.values(this.charts).forEach((chart) => chart.resize());
  },

  destroyed() {
    if (this.observer) this.observer.disconnect();
    else window.removeEventListener("resize", this.resize);
    if (this.raf) cancelAnimationFrame(this.raf);
    Object.values(this.charts).forEach((chart) => chart.dispose());
    this.charts = {};
  }
};
