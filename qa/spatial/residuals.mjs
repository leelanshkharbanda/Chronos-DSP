import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { coverageModel, floorPoint } from "../../priv/static/js/spatial_coverage.js";

const input = JSON.parse(readFileSync(process.argv[2], "utf8"));
const number = (n) => Number.isFinite(n) ? n.toFixed(4) : "—";
const power = (n, unit) => unit === "relative_linear" && Number.isFinite(n) ? n.toExponential(5) : number(n);
console.log("| Case | Z (m) | Unit | Direct expected | Full expected | Full observed | Full − direct (dB) | Serving / strongest | SNR / SINR (dB), full | Native − reference (dB), observed |");
console.log("|---|---:|---|---:|---:|---:|---:|---|---:|---:|");
let min = Infinity, max = -Infinity;
for (const { id, point_m, frame, native: full, reference } of input) {
  assert.equal(full.engine, "native", id);
  assert.equal(reference.engine, "reference", id);
  const point = floorPoint(coverageModel(frame), point_m);
  const dbRatio = (a, b) => full.power_unit === "dBm" ? a - b : 10 * Math.log10(a / b);
  const residual = dbRatio(full.expected_signal_power, point.rssi);
  const parity = dbRatio(full.observed_block_power, reference.observed_block_power);
  min = Math.min(min, residual);
  max = Math.max(max, residual);
  assert.ok(Number.isFinite(residual), id + " omitted an expected residual");
  assert.ok(Math.abs(parity) < 0.001, id + ": renderer drift > 0.001 dB");
  if (id === "free-space") assert.ok(Math.abs(residual) < 0.06, "one path: 1/128 block edge plus small interpolation allowance");
  if (id === "independent-serving-not-strongest") assert.notEqual(full.serving_transmitter_id, point.strongest.id);
  if (id === "relative-independent-no-noise") {
    assert.equal(full.power_unit, "relative_linear");
    assert.equal(full.snr_state, "no_noise");
    assert.equal(full.snr_db, null);
    assert.equal(point.noiseModel, "configured_awgn_no_thermal_floor");
  }
  console.log("| " + [id, point_m[2], full.power_unit, power(point.rssi, full.power_unit), power(full.expected_signal_power, full.power_unit),
    power(full.observed_block_power, full.power_unit), number(residual), (full.serving_transmitter_id ?? "none") + " / " + point.strongest.id,
    number(full.snr_db) + " / " + number(full.sinr_db), number(parity)].join(" | ") + " |");
}
console.log("\nFixed illustrative probes: min/max full-expected residual " + number(min) + " / " + number(max) + " dB; not a coverage accuracy interval.");
