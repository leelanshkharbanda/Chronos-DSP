"use strict";

import { pathHexColor } from "./shared.js";

// ECharts theme, generated from scripts/tokens.json by `mix tokens`.
// <generated: tokens>
export const ECHARTS_THEME = {
  backgroundColor: "transparent",
  textStyle: {
    color: "#cbd5e1",
    fontFamily: "ui-monospace, SFMono-Regular, monospace"
  },
  axis: {
    line: "rgba(148, 163, 184, 0.18)",
    label: "#8392aa",
    splitLine: "rgba(148, 163, 184, 0.09)"
  },
  tooltip: {
    backgroundColor: "#1c2331",
    borderColor: "#667694",
    textStyle: { color: "#cbd5e1", fontSize: 11 }
  },
  series: {
    constellation: "#38bdf8",
    waveform: "#38bdf8",
    spectrum: "#818cf8",
    ber: "#fb923c"
  },
  area: {
    constellation: "rgba(56, 189, 248, 0.1)",
    waveform: "rgba(56, 189, 248, 0.1)",
    spectrum: "rgba(129, 140, 248, 0.1)",
    ber: "rgba(251, 146, 60, 0.12)"
  }
};
// </generated: tokens>

// Builds the PDP bar data. `sampleRate` (Hz) bins the geometric paths into the
// delay resolution the receiver actually has: taps closer together than one
// sample period are unresolved and merge into a single bin whose power is the
// incoherent sum of its taps. Without a positive rate the chart falls back to
// one bar per geometric path (the historic behavior).
function buildPdpData(paths, sampleRate) {
  if (!paths || !paths.length) return { unit: "ns", items: [], axisMax: null };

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

  // Tie the axis span to the true geometric delay spread so a fully collapsed
  // low-rate PDP (every bin at excess 0) does not also collapse the value axis.
  const axisMax = maxExcess > 0 ? Number((maxExcess * scale * 1.05).toFixed(2)) : null;

  return { unit, items, axisMax };
}

export const DspCharts = {
  mounted() {
    this.charts = {};
    this.history = [];
    this.lastTick = -1;
    this.pendingFrame = null;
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
    if (this.history.length > 120) this.history.shift();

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
    const spectrum = (dsp.spectrum || []).map((value, index) => [index, value]);
    const ber = this.history.map((entry) => [entry.tick, entry.ber]);
    const pdp = buildPdpData(frame.paths || [], this.currentSampleRate(frame));

    this.charts.constellation &&
      this.charts.constellation.setOption({ series: [{ data: constellation }] });
    this.charts.waveform && this.charts.waveform.setOption({ series: [{ data: waveform }] });
    this.charts.spectrum && this.charts.spectrum.setOption({ series: [{ data: spectrum }] });
    this.charts.ber && this.charts.ber.setOption({ series: [{ data: ber }] });
    if (this.charts.pdp) {
      const xAxis = { name: pdp.unit };
      if (pdp.axisMax != null) xAxis.max = pdp.axisMax;
      this.charts.pdp.setOption({
        xAxis,
        series: [{ data: pdp.items }]
      });
    }
  },

  // The sample rate used to bin the PDP. The server pushes it on the frame
  // (SimServer.render_frame/1); the #sample-rate select is the live fallback —
  // a paused rate change pushes a fresh sim_frame and the rAF-deferred redraw
  // runs after LiveView patches the select to the same value.
  currentSampleRate(frame) {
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
      animation: false,
      backgroundColor: ECHARTS_THEME.backgroundColor,
      grid: { left: 32, right: 10, top: 10, bottom: 20 },
      textStyle: { ...ECHARTS_THEME.textStyle }
    };

    if (id === "constellation") {
      return {
        ...base,
        grid: { left: 26, right: 10, top: 10, bottom: 18 },
        tooltip: { show: false },
        xAxis: {
          type: "value",
          min: -1.6,
          max: 1.6,
          interval: 1.6,
          axisLine: { lineStyle: { color: ECHARTS_THEME.axis.line } },
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
        },
        yAxis: {
          type: "value",
          min: -1.6,
          max: 1.6,
          interval: 1.6,
          axisLine: { lineStyle: { color: ECHARTS_THEME.axis.line } },
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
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
        tooltip: {
          trigger: "axis",
          backgroundColor: ECHARTS_THEME.tooltip.backgroundColor,
          borderColor: ECHARTS_THEME.tooltip.borderColor,
          textStyle: { color: ECHARTS_THEME.tooltip.textStyle.color, fontSize: ECHARTS_THEME.tooltip.textStyle.fontSize },
          formatter: (params) => {
            const point = params && params[0];
            return point ? `tick ${point.data[0]}<br/>BER ${Number(point.data[1]).toFixed(4)}` : "";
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
          splitNumber: 2,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
        },
        series: [
          {
            type: "line",
            data: [],
            showSymbol: false,
            smooth: false,
            lineStyle: { color: ECHARTS_THEME.series.ber, width: 2 },
            areaStyle: { color: ECHARTS_THEME.area.ber }
          }
        ]
      };
    }

    if (id === "pdp") {
      return {
        ...base,
        grid: { left: 42, right: 26, top: 12, bottom: 22 },
        tooltip: {
          trigger: "item",
          backgroundColor: ECHARTS_THEME.tooltip.backgroundColor,
          borderColor: ECHARTS_THEME.tooltip.borderColor,
          textStyle: { color: ECHARTS_THEME.tooltip.textStyle.color, fontSize: ECHARTS_THEME.tooltip.textStyle.fontSize },
          formatter: (params) => {
            const d = params && params.data;
            return d ? `${d.kind} #${d.index}<br/>+${d.value[0]} · ${d.value[1]} dB` : "";
          }
        },
        xAxis: {
          type: "value",
          name: "ns",
          nameLocation: "end",
          nameGap: 6,
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
        },
        yAxis: {
          type: "value",
          scale: true,
          splitNumber: 3,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11, formatter: "{value} dB" },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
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

    return {
      ...base,
      tooltip: { show: false },
      xAxis: {
        type: "value",
        splitNumber: 3,
        axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
        splitLine: { show: false }
      },
      yAxis: {
        type: "value",
        scale: true,
        splitNumber: 2,
        axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 11 },
        splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
      },
      series: [
        {
          type: "line",
          data: [],
          showSymbol: false,
          smooth: true,
          lineStyle: {
            color: id === "waveform" ? ECHARTS_THEME.series.waveform : ECHARTS_THEME.series.spectrum,
            width: 2
          },
          areaStyle: {
            color: id === "waveform" ? ECHARTS_THEME.area.waveform : ECHARTS_THEME.area.spectrum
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
