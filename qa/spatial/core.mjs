import test from "node:test";
import assert from "node:assert/strict";
import { coverageModel, coverageGrid, coveragePixelIndex, floorPoint } from "../../priv/static/js/spatial_coverage.js";

const frame = {
  bounds: { min: [-2, -3], max: [2, 3] },
  nodes: [{ id: "tx-west", type: "tx", pos: [-1, -1, 1] }, { id: "tx-east", type: "tx", pos: [1, -1, 1] }],
  metrics: { link_budget_mode: "absolute", tx_power_dbm: 10, tx_gain_dbi: 0, rx_gain_dbi: 0, cable_loss_db: 2, carrier_freq_hz: 2.4e9, noise_power_dbm: -90 },
  walls: []
};
const wall = (low, high, loss = 25) => ({ id: "wall", material: "wood", transmission_loss_db: loss,
  vertices: [[0, -2, low], [0, 0, low], [0, 0, high], [0, -2, high]] });
const policy = (mode, serving = "west", eastPhase = 0) => ({ mode, serving_source_key: serving,
  sources: [{ key: "east", node_id: "tx-east", tx_power_dbm: 10, tx_gain_dbi: 0, phase_rad: eastPhase },
    { key: "west", node_id: "tx-west", tx_power_dbm: 10, tx_gain_dbi: 0, phase_rad: 0 }] });
const point = (f, x, y, z = 0) => floorPoint(coverageModel(f), [x, y, z]);
const close = (actual, expected, tolerance = 1e-8) => assert.ok(Math.abs(actual - expected) <= tolerance, `${actual} vs ${expected}`);

test("endpoint grid expands to actual scene and Canvas flips presentation only", () => {
  const outside = { ...frame, walls: [...frame.walls, { ...wall(0, 1), vertices: [[3, -1, 0], [3, 1, 0], [3, 1, 1]] }] };
  const model = coverageModel(outside);
  const grid = coverageGrid(model, "rssi", "nominal");
  assert.deepEqual(grid.bounds, { minX: -2, minY: -3, maxX: 3, maxY: 3 });
  assert.equal(grid.values.length, 4096);
  assert.equal(grid.values[0], point(outside, -2, -3).rssi);
  assert.equal(grid.values[4095], point(outside, 3, 3).rssi);
  assert.notEqual(grid.values[0], grid.values[4032]);
  assert.equal(coveragePixelIndex(0, "canvas"), 4032);
  assert.equal(coveragePixelIndex(0, "three"), 0);
});

test("crossing uses interpolated ray height and actual polygon boundary", () => {
  const f = { ...frame, spatial_source_policy: policy("independent"), walls: [wall(0.45, 0.55)] };
  assert.equal(point(f, 1, -1).serving.wallCount, 1);
  assert.equal(point(f, 1, -1).serving.wallLoss, 25);
  assert.equal(point(f, 1, -1, 1).serving.wallLoss, 0);
  assert.equal(point({ ...f, walls: [wall(0.5, 0.55)] }, 1, -1).serving.wallCount, 1);
  assert.equal(point({ ...f, walls: [wall(0.50001, 0.55)] }, 1, -1).serving.wallCount, 0);
  assert.equal(point(f, 1, 1.0001).serving.wallCount, 0);
  const altered = { ...f, walls: [{ ...f.walls[0], material: "metal", transmission_loss_db: 40 }] };
  close(point(f, 1, -1).rssi - point(altered, 1, -1).rssi, 15);
  assert.notEqual(coverageModel(f).key, coverageModel(altered).key);
});

test("explicit serving is independent from strongest source; ratios use distinct denominators", () => {
  const f = { ...frame, spatial_source_policy: policy("independent") };
  const p = point(f, 1, -1, 0);
  assert.equal(p.serving.id, "tx-west");
  assert.equal(p.strongest.id, "tx-east");
  assert.ok(p.snrDb > p.sinrDb);
  assert.equal(p.unit, "dBm");
  const changed = point({ ...f, spatial_source_policy: policy("independent", "east") }, 1, -1);
  assert.equal(changed.strongest.id, p.strongest.id);
  assert.ok(changed.rssi > p.rssi);
  assert.equal(point({ ...f, nodes: f.nodes.toReversed() }, 0, -1).strongest.id, "tx-east");
});

test("synchronized fields combine coherently and ignore the serving label for desired power", () => {
  const singleDbm = point({ ...frame, nodes: frame.nodes.slice(0, 1) }, 0, -1).rssi;
  const dual = point({ ...frame, spatial_source_policy: policy("synchronized_shared") }, 0, -1);
  close(dual.rssi - singleDbm, 20 * Math.log10(2));
  close(dual.snrDb, dual.sinrDb);
  const nullPoint = point({ ...frame, spatial_source_policy: policy("synchronized_shared", "east", Math.PI) }, 0, -1);
  assert.equal(nullPoint.rssi, null);
  assert.equal(nullPoint.snrState, "no_desired_signal");
});

test("relative and incompatible profiles never invent thermal power or absolute coverage", () => {
  const relative = { ...frame, metrics: { ...frame.metrics, link_budget_mode: "physical" }, spatial_source_policy: policy("independent"), spatial_noise_power: 0 };
  const model = coverageModel(relative);
  const r = floorPoint(model, [0, -1, 0]);
  assert.equal(r.unit, "relative_linear");
  assert.equal(r.noiseModel, "configured_awgn_no_thermal_floor");
  assert.equal(r.snrDb, null);
  assert.equal(r.snrState, "no_noise");
  close(r.sinrDb, 0);
  assert.equal(coverageGrid(model, "rssi").coverage, null);
  assert.equal(coverageModel({ ...relative, spatial_channel_model: "statistical" }).available, false);
});
