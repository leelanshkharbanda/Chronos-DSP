import test from "node:test";
import assert from "node:assert/strict";
import { csvCell } from "../../priv/static/js/csv_cell.js";
import { createWalkRecorder, walkCsv, walkSegments } from "../../priv/static/js/spatial_walk.js";

function frame(tick, revision, overrides = {}) {
  const receiver = overrides.receiver ?? "rx-west";
  const kind = overrides.kind ?? "advance";
  const mode = overrides.mode ?? "absolute";
  const unit = overrides.unit ?? (mode === "absolute" ? "dBm" : "relative_linear");
  const position = overrides.position ?? [tick, 0, 0];
  return {
    tick, time_s: tick / 10, frame_revision: revision, sim_timeline_id: overrides.timeline ?? 11, sim_clock_event: kind,
    nodes: [{ id: "rx-other", type: "rx", pos: [-9, 0, 0] }, { id: receiver, type: "rx", pos: position }],
    metrics: { rx_id: receiver, link_budget_mode: mode, path_count: 3, received_power: 1e9,
      radio: { power_unit: unit, observed_block_power: overrides.power ?? -60, estimated_snr_db: null,
        engine: "native", estimator: "finite_block_iid_v1", snr_state: "no_noise", noise_seed: 200 + tick } },
    spatial_run_seed: 200, spatial_observation: overrides.exact, spatial_source_policy: overrides.policy
  };
}

test("record only real new ticks, never paused edits, repaints or out-of-order events", () => {
  const r = createWalkRecorder();
  r.setRecording(true, frame(7, 11, { kind: "refresh" }));
  assert.equal(r.accept(frame(7, 12)), false);
  assert.equal(r.accept(frame(8, 13)), true);
  assert.equal(r.accept(frame(9, 14, { kind: "refresh" })), false);
  assert.equal(r.accept(frame(9, 15)), false);
  assert.equal(r.accept(frame(10, 12)), false);
  assert.equal(r.accept(frame(10, 16)), true);
  assert.deepEqual(r.samples.map((s) => [s.tick, s.rx_x, s.receiver_id]), [[8, 8, "rx-west"], [10, 10, "rx-west"]]);
  assert.equal(r.samples[0].snr_db, null);
  assert.equal(r.samples[0].rssi, -60);
});

test("export each segment separately by mode, unit, receiver, source and timeline", () => {
  const r = createWalkRecorder();
  r.setRecording(true, frame(0, 1));
  r.accept(frame(1, 2));
  r.accept(frame(2, 3));
  r.accept(frame(2, 4, { kind: "refresh", mode: "normalized", power: 0.2 }));
  r.accept(frame(3, 5, { mode: "normalized", power: 0.3 }));
  r.accept(frame(4, 6, { mode: "normalized", power: 0.5 }));
  r.accept(frame(5, 7, { mode: "normalized", unit: "alternate", power: 0.5 }));
  r.accept(frame(6, 8, { mode: "normalized", receiver: "rx-east", power: 0.7 }));
  r.accept(frame(7, 9, { policy: { mode: "independent" } }));
  const independent = { receiver_id: "rx-east", receiver_key: "east", serving_source_key: "west",
    serving_transmitter_id: "tx-west", source_mode: "independent", power_unit: "dBm", observed_block_power: -50,
    snr_db: 35, snr_state: "finite", sinr_db: 4, sinr_state: "finite", engine: "reference", estimator: "finite_block_iid_v1" };
  r.accept(frame(8, 10, { receiver: "rx-east", exact: independent, policy: { mode: "independent" } }));
  r.accept(frame(9, 11, { receiver: "rx-east", exact: { ...independent, serving_source_key: "east" }, policy: { mode: "independent" } }));
  r.resetTimeline();
  r.accept(frame(0, 12, { kind: "refresh", timeline: 12 }));
  r.accept(frame(1, 13, { timeline: 12 }));
  const groups = walkSegments(r.samples);
  assert.deepEqual(groups.map((x) => [x.segment_id, x.power_unit, x.rssi.mean, x.count]),
    [[1, "dBm", -60, 2], [2, "relative_linear", 0.4, 2], [3, "alternate", 0.5, 1],
      [4, "relative_linear", 0.7, 1], [5, "dBm", -50, 1], [6, "dBm", -50, 1], [7, "dBm", -60, 1]]);
  assert.equal(groups[4].snr_db.mean, 35);
  assert.equal(groups[4].sinr_db.mean, 4);
  assert.equal(groups[4].engine, "reference");
  const csv = walkCsv(r.samples);
  assert.match(csv, /segment_id,tick,t_s.*rssi_unit.*source_policy.*noise_seed,engine,estimator/);
  assert.match(csv, /2,3,0.3,3,0,0,0.3,relative_linear/);
  assert.match(csv, /5,8,0.8,8,0,0,-50,dBm,observed_block_power,35,finite,4/);
  assert.doesNotMatch(csv, /(^|\r\n)\d+,7,/);
});

test("position edits and a resume start separated paths without teleport distance", () => {
  const r = createWalkRecorder(2);
  r.setRecording(true, frame(0, 1));
  r.accept(frame(1, 2));
  r.accept(frame(1, 3, { kind: "refresh", position: [100, 0, 0] }));
  r.accept(frame(2, 4, { position: [101, 0, 0] }));
  r.setRecording(false);
  r.setRecording(true, frame(2, 5, { position: [101, 0, 0] }));
  r.accept(frame(3, 6, { position: [102, 0, 0] }));
  assert.deepEqual(r.samples.map((s) => [s.segment_id, s.segment_distance_m, s.dist_m]), [[2, 0, 1], [3, 0, 1]]);
});

test("protect text labels in spreadsheet CSV without altering measurements or JSON identity", () => {
  const recorder = createWalkRecorder();
  const receiver = " -west receiver";
  recorder.setRecording(true, frame(0, 1, { receiver }));
  assert.equal(recorder.accept(frame(1, 2, { receiver, power: -53.75, position: [-1.25, 0, 0] })), true);

  const [header, data] = walkCsv(recorder.samples).split("\r\n");
  const fields = Object.fromEntries(header.split(",").map((key, index) => [key, data.split(",")[index]]));
  assert.equal(fields.receiver_id, "'" + receiver);
  assert.equal(fields.receiver_key, "'" + receiver);
  assert.equal(fields.rx_x, "-1.25");
  assert.equal(fields.rssi, "-53.75");
  assert.equal(fields.rssi_unit, "dBm");
  assert.equal(JSON.parse(JSON.stringify(recorder.samples))[0].receiver_id, receiver);
  assert.equal(walkSegments(recorder.samples)[0].receiver_id, receiver);
});

test("keep signed scientific numbers, JSON objects, missing values and CSV quoting distinct", () => {
  assert.equal(csvCell(-0.125), "-0.125");
  assert.equal(csvCell(-2e-12), "-2e-12");
  assert.equal(csvCell(null), "");
  assert.equal(csvCell(NaN), "");
  assert.equal(csvCell("West, 2"), '"West, 2"');
  assert.equal(csvCell(' -west, "desk"'), `"' -west, ""desk"""`);
  assert.equal(csvCell({ receiver: "-west" }), '"{""receiver"":""-west""}"');
  assert.equal(csvCell(JSON.stringify("-west")), '"""-west"""');
});
