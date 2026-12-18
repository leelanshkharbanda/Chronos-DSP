"use strict";

const UNIT = "renderer_amplitude";

function waveform(frame) {
  const samples = frame?.dsp?.waveform;
  const radio = frame?.metrics?.radio;
  if (!frame?.metrics?.rx_id || !radio?.engine || !Array.isArray(samples) || samples.length === 0) return null;
  if (!samples.every(Number.isFinite)) return null;
  return {
    tick: frame.tick,
    revision: frame.frame_revision,
    receiver: String(frame.metrics.rx_id),
    rate: radio.sample_rate_hz,
    seed: frame.effective_seed,
    powerUnit: radio.power_unit,
    engine: radio.engine,
    model: frame.model_version,
    points: samples.map((value, index) => [index, value])
  };
}

function aligned(left, right) {
  return left && right && ["tick", "receiver", "rate", "seed", "powerUnit", "engine", "model"].every(
    (key) => left[key] === right[key]
  );
}

function csvCell(value) {
  const text = String(value ?? "");
  return /[",\r\n]/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text;
}

function display(value) {
  return typeof value === "number" ? value.toFixed(6) : "—";
}

export class BenchWaveEvidence {
  constructor(root, {showWaveform, paint, announce}) {
    this.root = root;
    this.controls = root.querySelector("[data-bench-wave-controls]");
    this.chartGrid = root.querySelector("#dsp-charts");
    this.status = root.querySelector("[data-bench-wave-status]");
    this.baselineStatus = root.querySelector("[data-bench-wave-baseline]");
    this.cursor = root.querySelector("#bench-wave-cursor");
    this.value = root.querySelector("[data-bench-wave-value]");
    this.panel = root.querySelector("#bench-wave-numerical");
    this.rows = root.querySelector("#bench-wave-numerical tbody");
    this.tableButton = root.querySelector("[data-bench-wave-table]");
    this.exportButton = root.querySelector("[data-bench-wave-export]");
    this.freezeButton = root.querySelector("[data-telemetry-freeze]");
    this.current = null;
    this.frozen = null;
    this.baseline = null;
    this.state = "missing";
    this.index = 0;
    this.tableOpen = false;
    this.mode = "";
    this.showWaveform = showWaveform;
    this.paint = paint;
    this.announce = announce;
    this.onInput = () => {
      this.index = Number(this.cursor.value);
      this.refresh();
      this.paint();
    };
    this.onClick = (event) => {
      if (event.target.closest("[data-bench-wave-table]")) {
        this.tableOpen = !this.tableOpen;
        if (this.tableOpen) this.showWaveform();
        this.refresh();
        this.paint();
      } else if (event.target.closest("[data-bench-wave-export]")) {
        this.download();
      }
    };
    this.onBaseline = ({detail}) => {
      this.baseline = waveform(detail);
      this.refresh();
      this.paint();
    };
    this.onOffline = () => this.invalidate();
    window.addEventListener("offline", this.onOffline);
    this.cursor.addEventListener("input", this.onInput);
    this.controls.addEventListener("click", this.onClick);
    window.addEventListener("chronos:bench-baseline", this.onBaseline);
    this.controls.hidden = false;
    this.freezeButton.title = "Hold the current waveform and its tick";
    this.freezeButton.setAttribute("aria-label", "Freeze waveform");
    this.refresh();
  }

  observe(frame) {
    this.current = waveform(frame);
    this.state = this.current ? "current" : frame?.metrics?.rx_id ? "missing" : "unsupported";
    this.refresh();
  }

  invalidate(state = "stale") {
    this.current = null;
    this.state = state;
    this.refresh();
    this.paint();
  }

  setMode(mode) {
    this.mode = mode;
    this.refresh();
  }

  get trace() {
    return this.frozen || this.current;
  }

  get reference() {
    return aligned(this.baseline, this.trace) ? this.baseline : null;
  }

  toggleFreeze() {
    if (this.frozen) {
      this.frozen = null;
      this.announce("Waveform returned to the selected frame.");
    } else if (this.current) {
      this.frozen = this.current;
      this.showWaveform();
      this.announce("Waveform held at tick " + this.frozen.tick + ".");
    }
    this.refresh();
    this.paint();
  }

  refresh() {
    const trace = this.trace;
    const reference = this.reference;
    const pointCount = trace?.points?.length || 0;
    this.index = Math.min(this.index, Math.max(0, pointCount - 1));
    this.cursor.max = String(Math.max(0, pointCount - 1));
    this.cursor.value = String(this.index);
    this.cursor.disabled = !trace;
    this.exportButton.disabled = !trace;
    const waveSelected = ["waveform", "overview", "all"].includes(this.mode);
    this.freezeButton.hidden = !waveSelected;
    this.controls.hidden = !waveSelected;
    this.freezeButton.disabled = !trace;
    this.freezeButton.setAttribute("aria-label", this.frozen ? "Unfreeze waveform" : "Freeze waveform");
    this.freezeButton.textContent = this.frozen ? "Unfreeze" : "Freeze";
    this.freezeButton.setAttribute("aria-pressed", String(Boolean(this.frozen)));
    this.freezeButton.classList.toggle("is-active", Boolean(this.frozen));
    this.controls.dataset.waveState = this.frozen ? "frozen" : this.state;
    this.status.textContent = trace
      ? (this.frozen ? "Frozen waveform" : "Waveform") + " · " + trace.receiver + " · tick " + trace.tick
      : {
          stale: "Stale waveform · waiting for a current frame",
          unsupported: "Unsupported · no receiver selected",
          missing: "Missing waveform · no usable samples"
        }[this.state];
    this.baselineStatus.textContent = reference ? "B · pinned (dashed) / V · displayed (solid)" : "";
    this.value.textContent = "[" + this.index + "] " + display(trace?.points[this.index]?.[1]);
    const tableShown = this.tableOpen && this.mode === "waveform";
    this.chartGrid.dataset.benchWaveTable = String(tableShown);
    this.panel.hidden = !tableShown;
    this.tableButton.setAttribute("aria-pressed", String(tableShown));
    if (!tableShown) return;
    const caption = this.panel.querySelector("caption");
    caption.textContent = trace
      ? "I samples · " + trace.receiver + " · tick " + trace.tick + " · renderer amplitude"
      : "No current I samples";
    while (this.rows.children.length < pointCount) {
      const row = this.rows.insertRow();
      row.insertCell();
      row.insertCell();
      row.insertCell();
    }
    while (this.rows.children.length > pointCount) this.rows.deleteRow(-1);
    for (let i = 0; i < pointCount; i++) {
      const row = this.rows.rows[i];
      row.cells[0].textContent = String(i);
      row.cells[1].textContent = display(trace.points[i][1]);
      row.cells[2].textContent = display(reference?.points[i]?.[1]);
      row.toggleAttribute("data-current-sample", i === this.index);
    }
  }

  download() {
    const trace = this.trace;
    if (!trace) return;
    const columns = ["tick", "frame_revision", "receiver_id_json", "sample_index", "in_phase", "amplitude_unit"];
    const body = trace.points.map(([index, value]) =>
      [trace.tick, trace.revision, JSON.stringify(trace.receiver), index, value, UNIT].map(csvCell).join(",")
    );
    const link = document.createElement("a");
    const href = URL.createObjectURL(new Blob([[columns.join(","), ...body].join("\r\n") + "\r\n"], {
      type: "text/csv;charset=utf-8"
    }));
    link.href = href;
    link.download = "chronos-waveform-tick-" + trace.tick + ".csv";
    link.click();
    setTimeout(() => URL.revokeObjectURL(href), 1000);
    this.announce("Downloaded waveform tick " + trace.tick + ".");
  }

  destroy() {
    window.removeEventListener("offline", this.onOffline);
    this.cursor.removeEventListener("input", this.onInput);
    this.controls.removeEventListener("click", this.onClick);
    window.removeEventListener("chronos:bench-baseline", this.onBaseline);
  }
}
