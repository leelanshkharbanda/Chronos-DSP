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
    label: "#64748b",
    splitLine: "rgba(148, 163, 184, 0.09)"
  },
  tooltip: {
    backgroundColor: "#111827",
    borderColor: "#1f2937",
    textStyle: { color: "#cbd5e1", fontSize: 11 }
  },
  series: {
    constellation: "#22d3ee",
    waveform: "#22d3ee",
    spectrum: "#818cf8",
    ber: "#fb923c"
  },
  area: {
    constellation: "rgba(34, 211, 238, 0.1)",
    waveform: "rgba(34, 211, 238, 0.1)",
    spectrum: "rgba(129, 140, 248, 0.1)",
    ber: "rgba(251, 146, 60, 0.12)"
  }
};
// </generated: tokens>

function buildPdpData(paths) {
  if (!paths || !paths.length) return { unit: "ns", items: [] };
  const delays = paths.map((p) => Number(p.delay_s) || 0);
  const minDelay = Math.min(...delays);
  const maxExcess = Math.max(...delays) - minDelay;
  const useMicroseconds = maxExcess >= 1e-6;
  const scale = useMicroseconds ? 1e6 : 1e9;
  const unit = useMicroseconds ? "µs" : "ns";

  const items = paths.map((path, index) => {
    const excess = ((Number(path.delay_s) || 0) - minDelay) * scale;
    const gain = Math.max(Math.abs(Number(path.gain) || 0), 1e-12);
    const db = 20 * Math.log10(gain);
    const kind = path.kind || "los";
    return {
      value: [Number(excess.toFixed(2)), Number(db.toFixed(2))],
      itemStyle: { color: pathHexColor(kind) },
      kind,
      index
    };
  });

  return { unit, items };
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
    const pdp = buildPdpData(frame.paths || []);

    this.charts.constellation &&
      this.charts.constellation.setOption({ series: [{ data: constellation }] });
    this.charts.waveform && this.charts.waveform.setOption({ series: [{ data: waveform }] });
    this.charts.spectrum && this.charts.spectrum.setOption({ series: [{ data: spectrum }] });
    this.charts.ber && this.charts.ber.setOption({ series: [{ data: ber }] });
    if (this.charts.pdp) {
      this.charts.pdp.setOption({
        xAxis: { name: pdp.unit },
        series: [{ data: pdp.items }]
      });
    }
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
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
        },
        yAxis: {
          type: "value",
          min: -1.6,
          max: 1.6,
          interval: 1.6,
          axisLine: { lineStyle: { color: ECHARTS_THEME.axis.line } },
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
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
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
          splitLine: { show: false }
        },
        yAxis: {
          type: "value",
          min: 0,
          max: 0.5,
          splitNumber: 2,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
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
          nameTextStyle: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
          splitLine: { lineStyle: { color: ECHARTS_THEME.axis.splitLine } }
        },
        yAxis: {
          type: "value",
          scale: true,
          splitNumber: 3,
          axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9, formatter: "{value} dB" },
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
        axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
        splitLine: { show: false }
      },
      yAxis: {
        type: "value",
        scale: true,
        splitNumber: 2,
        axisLabel: { color: ECHARTS_THEME.axis.label, fontSize: 9 },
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
