const PLOTS = {
  constellation: ["Constellation", "I (renderer amplitude)", "Q (renderer amplitude)", "Raw preview constellation points"],
  spectrum: ["Spectrum", "Frequency (Hz)", "Magnitude (dB, renderer reference)", "One-sided raw spectrum bins"],
  ber: ["BER history", "Tick", "Block BER (fraction)", "Displayed raw block estimates, not an error probability"],
  pdp: ["Power delay profile", "Excess delay", "Path power (dB, renderer reference)", "Modeled paths binned at the sample interval"],
  hf: ["Channel response", "Frequency offset (Hz)", "Relative magnitude (dB)", "Modeled response, normalized to its peak"]
};
const csvCell = (value) => {
  const text = String(value ?? "");
  return /[",\r\n]/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text;
};

export class BenchPlotEvidence {
  constructor(root, { chart, repaint, announce }) {
    this.root = root;
    this.chart = chart;
    this.repaint = repaint;
    this.announce = announce;
    this.controls = root.querySelector("[data-bench-plot-controls]");
    this.readout = root.querySelector("[data-plot-readout]");
    this.cursor = root.querySelector("#bench-plot-cursor");
    this.panel = root.querySelector("#bench-plot-numerical");
    this.freeze = root.querySelector("[data-plot-freeze]");
    this.toggle = root.querySelector("[data-plot-table]");
    this.export = root.querySelector("[data-plot-export]");
    this.measurements = new Map();
    this.views = new Map();
    this.mode = "";
    this.waterfall = false;
    this.stale = false;
    this.onClick = (event) => this.activate(event.target.closest("button")?.dataset.plotAction);
    this.onInput = () => {
      this.state.index = Number(this.cursor.value);
      this.sync();
      const chart = this.chart(this.mode);
      chart?.dispatchAction({ type: "showTip", seriesIndex: 0, dataIndex: this.state.index });
    };
    this.controls.addEventListener("click", this.onClick);
    this.cursor.addEventListener("input", this.onInput);
  }

  get state() {
    if (!this.views.has(this.mode)) this.views.set(this.mode, { index: 0, zoom: 100, table: false, held: null });
    return this.views.get(this.mode);
  }

  get trace() {
    return this.state.held ?? this.measurements.get(this.mode);
  }

  setMode(mode, waterfall) {
    this.mode = mode;
    this.waterfall = waterfall;
    const card = this.root.querySelector('[data-chart="' + mode + '"]');
    if (PLOTS[mode] && card) card.append(this.panel);
    this.sync();
    this.applyZoom();
  }

  offer(id, frame, options, columns) {
    const rows = options.series[0].data;
    const trace = frame.metrics?.rx_id && rows.length ? {
      tick: frame.tick,
      revision: frame.frame_revision,
      seed: frame.effective_seed,
      receiver: String(frame.metrics.rx_id),
      options, columns: columns ?? PLOTS[id].slice(1, 3),
      rows: rows.map((item) => Array.isArray(item) ? item : item.value)
    } : null;
    this.stale = false;
    this.measurements.set(id, trace);
    if (this.mode === id) this.sync();
    return this.views.get(id)?.held?.options ?? options;
  }

  invalidate() {
    this.measurements.clear();
    this.stale = true;
    this.sync();
  }

  activate(action) {
    if (action === "freeze") {
      this.state.held = this.state.held ? null : this.trace || null;
      this.repaint();
    } else if (action === "table") {
      this.state.table = !this.state.table;
      this.repaint();
    } else if (action === "export") {
      this.download();
    } else if (action === "zoom-in" || action === "zoom-out" || action === "zoom-reset") {
      const old = this.state.zoom;
      this.state.zoom = action === "zoom-reset" ? 100 : Math.max(12.5, Math.min(100, old * (action === "zoom-in" ? 0.5 : 2)));
      this.applyZoom();
    }
    this.sync();
  }

  applyZoom() {
    const chart = this.chart(this.mode);
    if (!chart) return;
    const zoom = this.state.zoom;
    if (zoom === 100 && !chart.getOption().dataZoom?.length) return;
    const axis = this.mode === "constellation" ? [{ xAxisIndex: 0 }, { yAxisIndex: 0 }] : [{ xAxisIndex: 0 }];
    chart.setOption({ dataZoom: axis.map((dimension, i) => ({
      id: "bench-zoom-" + i, type: "inside", ...dimension,
      start: (100 - zoom) / 2, end: (100 + zoom) / 2, filterMode: "none",
      zoomOnMouseWheel: false, moveOnMouseMove: false, moveOnMouseWheel: false, disabled: true
    })) });
  }

  sync() {
    const plot = PLOTS[this.mode];
    const showZoom = Boolean(plot || this.mode === "waveform") && !this.waterfall;
    const showData = Boolean(plot) && !this.waterfall;
    const held = Boolean(this.state.held);
    const trace = showData ? this.trace : null;
    const size = trace?.rows.length || 0;
    this.controls.hidden = !showData && !showZoom && !this.waterfall;
    this.controls.querySelector("[data-plot-zoom-controls]").hidden = !showZoom;
    const zoomOutput = this.controls.querySelector("[data-plot-zoom]");
    zoomOutput.textContent = String(100 / this.state.zoom) + "×";
    this.controls.querySelector("[data-plot-action=zoom-in]").disabled = this.state.zoom <= 12.5;
    this.controls.querySelector("[data-plot-action=zoom-out]").disabled = this.state.zoom >= 100;
    this.controls.querySelector("[data-plot-action=zoom-reset]").disabled = this.state.zoom === 100;
    this.controls.querySelector("[data-plot-row-controls]").hidden = !showData;
    this.readout.hidden = !showData && !this.waterfall;
    const description = !showData ? "Turn off Waterfall to inspect and export the single spectrum." : trace
      ? (held ? "Frozen · " : "") + plot[0] + " · " + trace.receiver + " · tick " + trace.tick + " · " + plot[3]
      : this.stale ? "Stale plot · waiting for a current frame" : "No plot rows for the selected frame";
    if (description !== this.readout.textContent) this.readout.textContent = description;
    this.freeze.textContent = held ? "Resume plot" : "Freeze plot";
    this.freeze.setAttribute("aria-pressed", String(held));
    this.freeze.disabled = !trace;
    this.toggle.setAttribute("aria-pressed", String(this.state.table));
    this.export.disabled = !trace;
    this.cursor.disabled = !size;
    this.state.index = Math.min(this.state.index, Math.max(0, size - 1));
    this.cursor.max = String(Math.max(0, size - 1));
    this.cursor.value = String(this.state.index);
    const row = trace?.rows[this.state.index];
    const columns = trace?.columns ?? plot?.slice(1, 3) ?? [];
    const cursorText = row ? columns.map((column, i) => column + ": " + row[i]).join("; ") : "No row";
    this.cursor.setAttribute("aria-valuetext", cursorText);
    this.controls.querySelector("[data-plot-value]").textContent = row ? cursorText : "—";

    const expanded = showData && this.state.table;
    for (const card of this.root.querySelectorAll(".chart-card[data-numerical]")) delete card.dataset.numerical;
    this.panel.hidden = !expanded;
    if (!expanded) return;
    this.panel.closest(".chart-card").dataset.numerical = "";
    this.panel.querySelector("caption").textContent = description;
    const headings = this.panel.querySelectorAll("th");
    headings[1].textContent = columns[0];
    headings[2].textContent = columns[1];
    const tableRevision = JSON.stringify([this.mode, trace?.tick, trace?.revision, this.state.index, held, size]);
    if (this.tableRevision === tableRevision) return;
    this.tableRevision = tableRevision;
    const tbody = this.panel.querySelector("tbody");
    const fragment = document.createDocumentFragment();
    for (let index = 0; index < size; index++) {
      const tr = document.createElement("tr");
      tr.toggleAttribute("data-current-sample", index === this.state.index);
      for (const value of [index, ...trace.rows[index]]) tr.insertCell().textContent = String(value);
      fragment.append(tr);
    }
    tbody.replaceChildren(fragment);
  }

  download() {
    const trace = this.trace;
    if (!trace) return;
    const columns = ["display_tick", "frame_revision", "effective_seed", "receiver_id_json", "row", ...trace.columns];
    const rows = trace.rows.map((row, index) =>
      [trace.tick, trace.revision, trace.seed, JSON.stringify(trace.receiver), index, ...row].map(csvCell).join(",")
    );
    const url = URL.createObjectURL(new Blob([[columns.map(csvCell).join(","), ...rows].join("\r\n") + "\r\n"], { type: "text/csv;charset=utf-8" }));
    const link = document.createElement("a");
    link.href = url;
    link.download = `chronos-${this.mode}-tick-${trace.tick}.csv`;
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
    this.announce("Downloaded " + PLOTS[this.mode][0] + " at tick " + trace.tick + ".");
  }

  destroy() {
    this.controls.removeEventListener("click", this.onClick);
    this.cursor.removeEventListener("input", this.onInput);
  }
}
