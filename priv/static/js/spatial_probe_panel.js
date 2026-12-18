import { coverageModel, floorPoint, formatCoverage } from "./spatial_coverage.js";

function describe(value, unit, state = "unavailable") {
  return Number.isFinite(value) ? formatCoverage(value, unit) + " " + unit : state.replaceAll("_", " ");
}

export function clearStaleProbe(frame) {
  const result = document.getElementById("spatial-probe-result");
  if (!result?.dataset.frameRevision || result.dataset.frameRevision === String(frame?.frame_revision)) return;
  delete result.dataset.frameRevision;
  result.textContent = "The selected frame changed. Calculate again for this tick.";
}

export function renderSpatialProbe(payload, frame) {
  const output = document.getElementById("spatial-probe-result");
  if (!output) return;
  output.replaceChildren();
  delete output.dataset.frameRevision;
  if (payload.error) {
    output.textContent = payload.error;
    return;
  }
  if (payload.frame_revision !== frame?.frame_revision) {
    output.textContent = "The selected frame changed. Calculate again.";
    return;
  }
  const full = payload.result;
  const direct = floorPoint(coverageModel(frame), full.point_m);
  output.dataset.frameRevision = String(payload.frame_revision);
  const intro = document.createElement("p");
  intro.textContent = "Tick " + full.tick + " · receiver " + full.receiver_id +
    " · serving " + (full.serving_transmitter_id ?? "not explicitly assigned") +
    " · " + full.point_m.join(", ") + " m";
  output.appendChild(intro);

  const summary = document.createElement("dl");
  const add = (key, value) => {
    const dt = document.createElement("dt"), dd = document.createElement("dd");
    dt.textContent = key; dd.textContent = value; summary.append(dt, dd);
  };
  const unit = full.power_unit;
  const desired = describe(full.expected_signal_power, unit);
  add("Full receiver · expected desired signal", desired);
  add("Full receiver · measured noisy block", describe(full.observed_block_power, unit));
  const emptyInterference = full.source_mode === "synchronized_shared" ? "none (shared waveform)"
    : full.source_mode === "independent" ? "no independent interference in retained paths" : "no explicit interference policy";
  add("Full receiver · expected interference", describe(full.expected_interference_power, unit, emptyInterference));
  add("Full receiver · expected noise", describe(full.expected_noise_power, unit) +
    (full.noise_model === "configured_awgn" ? " (configured AWGN; no absolute thermal floor)" : " (illustrative thermal model)"));
  add("Full receiver · SNR / SINR", describe(full.snr_db, "dB", full.snr_state) + " / " +
    describe(full.sinr_db, "dB", full.sinr_state));
  add("Renderer / path limits", (full.engine ?? "none") + " · used " + full.path_count +
    " / " + full.dsp_path_cap + " DSP (" + (full.path_truncation ?? "unknown") +
    "); separate display cap " + full.display_path_cap);
  if (direct) {
    const comparison = full.point_m[2] === 0 ? "Floor estimate" : "Direct estimate at selected Z (the floor map stays at Z = 0)";
    add(comparison + " · desired/direct power", describe(direct.rssi, direct.unit, direct.snrState));
    add(comparison + " · SNR / SINR", describe(direct.snrDb, "dB", direct.snrState) + " / " +
      describe(direct.sinrDb, "dB", direct.sinrState));
    add(comparison + " · strongest source", direct.strongest.id + " (not an automatic serving assignment)");
    if (direct.unit === unit && Number.isFinite(direct.rssi) && Number.isFinite(full.expected_signal_power) &&
        (full.source_mode !== "legacy_shared_block" || !direct.serving && coverageModel(frame).sources.length === 1)) {
      const residual = unit === "dBm" ? full.expected_signal_power - direct.rssi
        : direct.rssi > 0 && full.expected_signal_power > 0 ? 10 * Math.log10(full.expected_signal_power / direct.rssi) : null;
      add("Residual: full expected minus direct", describe(residual, "dB", "not finite"));
    }
  }
  output.appendChild(summary);
  const limits = document.createElement("p");
  limits.textContent = "The fast estimate uses direct fields and wall transmission only. The full receiver includes retained reflected and diffracted paths, finite-block delay, path phase and noise. An estimate is not a field measurement.";
  output.appendChild(limits);
}
