const LEGACY = "legacy_shared_block";
const finite = (x) => Number.isFinite(x) ? x : null;
const average = (xs) => xs.length ? xs.reduce((total, value) => total + value, 0) / xs.length : null;

export function walkPosition(frame, receiverId) {
  const receiver = frame?.nodes?.find((n) => n.type === "rx" && String(n.id) === String(receiverId));
  return receiver?.pos?.length === 3 && receiver.pos.every(Number.isFinite) ? receiver.pos : null;
}

function observation(frame) {
  const m = frame?.metrics ?? {};
  const exact = frame?.spatial_observation;
  if (!exact && (frame?.spatial_source_policy || (frame?.spatial_receiver_id && frame.spatial_receiver_id !== m.rx_id))) return null;
  const radio = m.radio ?? {};
  const source = exact?.source_mode ?? LEGACY;
  const receiver = exact?.receiver_id ?? m.rx_id ?? null;
  const position = walkPosition(frame, receiver);
  if (!position) return null;
  const mode = m.link_budget_mode ?? "normalized";
  const unit = exact?.power_unit ?? radio.power_unit ?? (mode === "absolute" ? "dBm" : "relative_linear");
  const value = exact ? finite(exact.observed_block_power) : finite(radio.observed_block_power);
  const serving = exact?.serving_transmitter_id ?? null;
  return {
    tick: frame.tick, t_s: frame.time_s, frame_revision: frame.frame_revision, timeline_id: frame.sim_timeline_id,
    receiver_id: receiver, receiver_key: exact?.receiver_key ?? receiver,
    source_mode: source, serving_transmitter_id: serving, serving_source_key: exact?.serving_source_key ?? null,
    source_policy: frame.spatial_source_policy ?? null, link_budget_mode: mode,
    rssi: value, rssi_dbm: unit === "dBm" ? value : null, rssi_unit: unit, rssi_quantity: "observed_block_power",
    snr_db: exact ? finite(exact.snr_db) : finite(radio.estimated_snr_db),
    snr_state: exact ? exact.snr_state ?? "unavailable" : radio.snr_state ?? "unavailable",
    sinr_db: exact ? finite(exact.sinr_db) : null,
    sinr_state: exact?.sinr_state ?? "no_interference_policy", ratio_unit: "dB",
    rx_x: position[0], rx_y: position[1], rx_z: position[2], has_pos: true,
    ber: exact ? finite(exact.ber) : finite(m.ber),
    path_count: exact ? finite(exact.path_count) : finite(m.path_count),
    dsp_path_cap: exact?.dsp_path_cap ?? m.dsp_path_set?.cap ?? null,
    display_path_cap: exact?.display_path_cap ?? 64,
    path_truncation: exact?.path_truncation ?? m.dsp_path_set?.truncation ?? null,
    carrier_freq_hz: exact?.carrier_freq_hz ?? finite(m.carrier_freq_hz),
    run_seed: exact?.run_seed ?? finite(frame.spatial_run_seed),
    noise_seed: exact ? finite(exact.noise_seed) : finite(radio.noise_seed),
    engine: exact?.engine ?? radio.engine ?? null,
    estimator: exact?.estimator ?? radio.estimator ?? null,
    channel_model: radio.channel_model?.name ?? frame.spatial_channel_model ?? null,
    propagation_model_version: frame.spatial_model_revision ?? null,
    noise_model: exact?.noise_model ?? radio.noise_model ?? null,
    scenario: frame.spatial_scenario ?? null
  };
}

function signature(s) {
  return JSON.stringify([s.timeline_id, s.link_budget_mode, s.rssi_unit, s.receiver_id, s.receiver_key,
    s.source_mode, s.serving_source_key, s.serving_transmitter_id, s.source_policy, s.carrier_freq_hz,
    s.run_seed, s.engine, s.estimator, s.channel_model, s.propagation_model_version, s.noise_model]);
}

export function createWalkRecorder(capacity = 6000) {
  let samples = [], recording = false, segmentId = 0, totalDistance = 0, segmentDistance = 0;
  let previous = null, lastRevision = -1, highTick = -1, timeline = null, segmentPending = true;
  const position = (s) => [s.rx_x, s.rx_y, s.rx_z];
  return {
    get samples() { return samples; },
    get distance() { return totalDistance; },
    setRecording(next, frame) {
      const wasRecording = recording;
      recording = Boolean(next);
      if (recording && !wasRecording) {
        // Seed the clock and anchor from the selected frame without observing it.
        previous = observation(frame);
        timeline = frame?.sim_timeline_id ?? null;
        highTick = frame?.tick ?? -1;
        lastRevision = Math.max(lastRevision, frame?.frame_revision ?? -1);
        segmentPending = true;
      }
    },
    resetTimeline() {
      timeline = null;
      highTick = -1;
      previous = null;
      segmentPending = true;
    },
    clear() {
      samples = [];
      totalDistance = 0;
      segmentDistance = 0;
      segmentId = 0;
      segmentPending = true;
    },
    accept(frame) {
      if (!recording || !Number.isSafeInteger(frame?.tick) || !Number.isFinite(frame?.time_s) ||
          !Number.isSafeInteger(frame?.frame_revision) || frame.frame_revision <= lastRevision ||
          frame.sim_timeline_id == null) return false;
      lastRevision = frame.frame_revision;
      if (timeline !== frame.sim_timeline_id) {
        timeline = frame.sim_timeline_id;
        highTick = -1;
        previous = null;
        segmentPending = true;
      }
      if (frame.tick < highTick) return false;
      const current = observation(frame);
      if (!current) {
        highTick = Math.max(highTick, frame.tick);
        segmentPending = true;
        previous = null;
        return false;
      }

      const changed = previous && signature(current) !== signature(previous);
      const delta = previous ? Math.hypot(...position(current).map((value, i) => value - position(previous)[i])) : 0;
      const advancing = frame.sim_clock_event === "advance" && frame.tick > highTick &&
        (!previous || frame.time_s > previous.t_s);
      highTick = Math.max(highTick, frame.tick);
      if (!advancing) {
        if (changed || delta > 0) segmentPending = true;
        previous = current;
        return false;
      }
      const newSegment = segmentPending || changed;
      if (newSegment) {
        segmentId += 1;
        segmentDistance = 0;
        segmentPending = false;
      }
      if ((!newSegment || (!changed && !samples.length)) && previous) {
        segmentDistance += delta;
        totalDistance += delta;
      }
      samples.push({ ...current, segment_id: segmentId, segment: segmentId, segment_distance_m: segmentDistance, dist_m: totalDistance });
      if (samples.length > capacity) samples.splice(0, samples.length - capacity);
      previous = current;
      return true;
    }
  };
}

function numericStats(values) {
  const xs = values.filter(Number.isFinite);
  return { count: xs.length, min: xs.length ? Math.min(...xs) : null, mean: average(xs),
    max: xs.length ? Math.max(...xs) : null };
}

export function walkSegments(samples) {
  const groups = new Map();
  for (const sample of samples) {
    if (!groups.has(sample.segment_id)) groups.set(sample.segment_id, []);
    groups.get(sample.segment_id).push(sample);
  }
  return [...groups].map(([segment_id, rows]) => {
    const last = rows.at(-1);
    const first = rows[0];
    return {
      segment_id, count: rows.length, first_tick: first.tick, last_tick: last.tick,
      link_budget_mode: last.link_budget_mode, power_unit: last.rssi_unit, rssi_quantity: last.rssi_quantity,
      receiver_id: last.receiver_id, receiver_key: last.receiver_key, source_mode: last.source_mode,
      serving_transmitter_id: last.serving_transmitter_id, serving_source_key: last.serving_source_key,
      engine: last.engine, estimator: last.estimator, noise_model: last.noise_model, ratio_unit: last.ratio_unit,
      channel_model: last.channel_model, propagation_model_version: last.propagation_model_version,
      timeline_id: last.timeline_id, carrier_freq_hz: last.carrier_freq_hz, run_seed: last.run_seed,
      source_policy: last.source_policy,
      rssi: numericStats(rows.map((s) => s.rssi)),
      snr_db: numericStats(rows.map((s) => s.snr_db)),
      sinr_db: numericStats(rows.map((s) => s.sinr_db)),
      segment_distance_m: last.segment_distance_m,
      outage_snr_10db_pct: rows.some((s) => s.snr_db !== null)
        ? 100 * rows.filter((s) => s.snr_db !== null && s.snr_db < 10).length / rows.filter((s) => s.snr_db !== null).length : null
    };
  });
}

const csvFields = [
  "segment_id", "tick", "t_s", "rx_x", "rx_y", "rx_z", "rssi", "rssi_unit", "rssi_quantity",
  "snr_db", "snr_state", "sinr_db", "sinr_state", "ratio_unit", "ber", "path_count", "dsp_path_cap",
  "display_path_cap", "path_truncation", "dist_m", "segment_distance_m", "link_budget_mode", "receiver_id",
  "receiver_key", "source_mode", "serving_transmitter_id", "serving_source_key", "source_policy",
  "carrier_freq_hz", "scenario", "timeline_id", "frame_revision", "run_seed", "noise_seed", "engine",
  "estimator", "channel_model", "propagation_model_version", "noise_model"
];

export function walkCsv(samples) {
  const field = (value) => {
    if (value == null) return "";
    const text = typeof value === "object" ? JSON.stringify(value) : String(value);
    return /[,"\r\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
  };
  return [csvFields.join(","), ...samples.map((row) => csvFields.map((key) => field(row[key])).join(","))].join("\r\n") + "\r\n";
}


// Per-segment relative normalization for spatial trails. An absolute dBm
// threshold never becomes a relative sample's scale.
export function walkPowerRanges(samples) {
  const ranges = new Map();
  for (const sample of samples) {
    const key = sample.segment_id ?? sample.segment;
    if (!Number.isFinite(sample.rssi)) continue;
    const range = ranges.get(key) ?? { minVal: Infinity, maxVal: -Infinity };
    range.minVal = Math.min(range.minVal, sample.rssi);
    range.maxVal = Math.max(range.maxVal, sample.rssi);
    ranges.set(key, range);
  }
  return ranges;
}
