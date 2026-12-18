#!/usr/bin/env python3
"""Check a pair of native one-wall replay exports. Python 3 standard library only."""

import argparse
import csv
import hashlib
import json
import math
from pathlib import Path

PROJECT_SHA = "67e721ccb4eb140ed3c22f520956a3c8fc8010f0af3de76b5b42b2526c6277e9"
TICKS = list(range(7, 18))
NATIVE = {"app_version": "3.2.0", "engine": "native", "engine_version": "0.1.0"}
MODEL = "chronos-propagation-1"
EXPECTED_CASES = ["baseline", "concrete-wall"]
PATH_KINDS = {"baseline": ["los"], "concrete-wall": ["diffraction", "transmission"]}
IDENTITY_COLUMNS = (
    "project_sha256", "case_id_json", "receiver_id_json", "tick", "base_seed", "effective_noise_seed",
    "engine", "engine_version", "model_version",
)


def require(ok, what):
    if not ok:
        raise ValueError(what)


def near(a, b, tolerance):
    return math.isclose(a, b, rel_tol=0, abs_tol=tolerance)


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def read_csv(path):
    with path.open(encoding="utf-8", newline="") as handle:
        return list(csv.DictReader(handle))


def read_trace(output, case, digest, precision, *, compatibility):
    name = case["id"]
    result = read_json(output / f"{name}.json")
    project = result["project"]
    block = result["case"]
    require(result["schema_version"] == project["schema_version"] == 1, f"{name}: schema")
    require(result["model_version"] == MODEL, f"{name}: model")
    require(project["sha256"] == digest and project["case_ids"] == EXPECTED_CASES, f"{name}: project")
    require(block["id"] == name and block["checkpoint_tick"] == 7, f"{name}: checkpoint")
    settings = block["settings"]
    durable = {key: value for key, value in settings.items() if key != "inactive_fields"}
    require(durable == case["settings"] and block["provenance"] == NATIVE, f"{name}: saved settings/provenance")
    if "inactive_fields" in settings:
        require(settings["inactive_fields"] == ["delay_scale"], f"{name}: inactive settings")
    require(result["units"]["sample_amplitude"] == "renderer_amplitude", f"{name}: sample unit")
    runs = result["observations"]
    report = (output / f"{name}.md").read_text(encoding="utf-8")
    require(all(term in report for term in (digest, "Path power sum", "Noisy block power", "| 7 |")),
            f"{name}: missing report identity or readings")
    metrics_csv = read_csv(output / f"{name}-metrics.csv")
    samples_csv = read_csv(output / f"{name}-iq.csv")
    require([run["tick"] for run in runs] == TICKS, f"{name}: JSON tick order")
    require([int(row["tick"]) for row in metrics_csv] == TICKS, f"{name}: metrics CSV tick order")
    require(len(samples_csv) == 128 * len(TICKS), f"{name}: CSV sample count")
    max_delta = 0.0
    for run_index, (run, row) in enumerate(zip(runs, metrics_csv)):
        tick = run["tick"]
        tag = f"{name} tick {tick}"
        frame = run["frame"]
        metrics = frame["metrics"]
        radio = metrics["radio"]
        raw = run["samples"]
        require(run["engine"] == NATIVE and run["source_ids"] == ["tx1"], f"{tag}: engine/source")
        require(run["receiver_id"] == "rx1" and run["effective_noise_seed"] == 1 + tick, f"{tag}: receiver/seed")
        require(frame["tick"] == tick and near(frame["time_s"], tick / 10, 1e-12), f"{tag}: frame clock")
        require(len(raw) == radio["sample_count"] == 128, f"{tag}: JSON sample count")
        require(radio["power_unit"] == row["power_unit"] == "dBm", f"{tag}: power unit")
        for key in ("path_power_sum", "observed_block_power"):
            require(float(row[key]) == radio[key], f"{tag}: {key} differs between CSV and JSON")
        if not compatibility:
            dsp = metrics["dsp_path_set"]
            require(json.loads(row["dsp_path_set_json"]) == dsp, f"{tag}: DSP attribution differs across exports")
            if tick == 7:
                require([path["kind"] for path in dsp["paths"]] == PATH_KINDS[name], f"{tag}: DSP path kinds")
        identity = (digest, json.dumps(name), '"rx1"', str(tick), "1", str(1 + tick), "native", "0.1.0", MODEL)
        require(tuple(row[key] for key in IDENTITY_COLUMNS) == identity, f"{tag}: metrics identity")
        start = run_index * 128
        for i, (iq, sample) in enumerate(zip(raw, samples_csv[start : start + 128])):
            require(tuple(sample[key] for key in IDENTITY_COLUMNS) == identity, f"{tag}: sample {i} identity")
            require(int(sample["sample_index"]) == i, f"{tag}: sample {i} index")
            require(sample["amplitude_unit"] == "renderer_amplitude", f"{tag}: sample {i} unit")
            require(iq == [float(sample["re"]), float(sample["im"])], f"{tag}: sample {i} differs between CSV and JSON")

        mean = math.fsum(re * re + im * im for re, im in raw) / len(raw)
        require(near(mean, metrics["received_power"], precision["sample_power_abs_tolerance"]), f"{tag}: raw block mean")
        require(near(10 + 10 * math.log10(mean), radio["observed_block_power"], precision["metric_abs_tolerance"]),
                f"{tag}: calibrated noisy block")
        if tick == 7:
            expected = case["expected"]
            world = case["checkpoint"]["world"]
            expected_nodes = [{**node, "id": node["id"]["builtin"]} for node in world["nodes"]]
            require(frame["nodes"] == expected_nodes and frame["bounds"] == case["checkpoint"]["bounds"],
                    f"{tag}: saved node state/bounds")
            wall_keys = ("id", "material", "vertices", "normal", "attenuation_db")
            actual_walls = [{key: wall[key] for key in wall_keys} for wall in frame["walls"]]
            require(actual_walls == world["walls"], f"{tag}: saved wall geometry")
            require([path["kind"] for path in frame["paths"]] == PATH_KINDS[name], f"{tag}: display path kinds")
            require(near(mean, expected["metrics"]["sample_power_linear"], precision["sample_power_abs_tolerance"]),
                    f"{tag}: saved noisy block")
            require(near(radio["path_power_sum"], expected["metrics"]["path_sum_dbm"], precision["metric_abs_tolerance"]),
                    f"{tag}: saved path sum")
            for iq, saved in zip(raw, expected["samples"]):
                max_delta = max(max_delta, *(abs(a - b) for a, b in zip(iq, saved)))
            require(max_delta <= precision["sample_abs_tolerance"], f"{tag}: saved raw I/Q delta {max_delta:.3g}")
    return max_delta


def verify(project_path, output, *, compatibility):
    digest = hashlib.sha256(project_path.read_bytes()).hexdigest()
    require(digest == PROJECT_SHA, f"project SHA-256 differs: {digest}")
    project = read_json(project_path)
    require(project["format"] == "chronos-project" and project["version"] == 1, "fixture schema")
    require(project["model_version"] == MODEL and project["step_s"] == 0.1, "fixture model/step")
    baseline, wall = project["baseline"], project["variants"][0]
    require(baseline["settings"] == wall["settings"], "fixture settings changed")
    base_world = baseline["checkpoint"]["world"]
    wall_world = wall["checkpoint"]["world"]
    require(base_world == {**wall_world, "walls": []}, "fixture nodes or time changed")
    [concrete] = wall_world["walls"]
    require(concrete["material"] == "concrete" and concrete["attenuation_db"] is None, "fixture material")
    corners = {(round(x, 12), y, z) for x, y, z in concrete["vertices"]}
    require(corners == {(0.7, y, z) for y in (-0.5, 0.5) for z in (-0.5, 0.5)}, "fixture wall dimensions")
    for case in (baseline, wall):
        delta = read_trace(output, case, digest, project["precision"], compatibility=compatibility)
        print(f'{case["id"]}: 11 ticks, 1,408 complex samples matched CSV/JSON; max saved tick 7 I/Q delta {delta:.3g}')
    mode = "prior CLI compatibility (no DSP attribution check)" if compatibility else "with DSP path attribution"
    print(f"PASS: native geometry, both power measures and ordered 7:17 replay {mode}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--compatibility", action="store_true", help="accept earlier schema-1 exports without DSP attribution")
    args = parser.parse_args()
    try:
        verify(args.project, args.output, compatibility=args.compatibility)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"FAIL: {error}\n")


if __name__ == "__main__":
    main()
