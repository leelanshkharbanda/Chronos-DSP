#!/usr/bin/env python3
"""Compare native packaged sweep rows with individual CLI replays and cold resume."""

import csv
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

PROJECT = Path("examples/sweeps/configured-rf.chronos.json").resolve()
PLAN = Path("examples/sweeps/configured-rf.json").resolve()
ENV = {**os.environ, "PATH": "/usr/bin:/bin", "ERL_FLAGS": "+S 2:2"}


def saved_rows(checkpoint):
    return {f.name: hashlib.sha256(f.read_bytes()).hexdigest() for f in checkpoint.glob("case-*.json")}


def main(runner, tmp, legacy_runner=None):
    def command(operands, status=0, binary=runner):
        result = subprocess.run(
            [binary, *map(str, operands)], capture_output=True, text=True, env=ENV, timeout=45
        )
        assert result.returncode == status, (operands, result.returncode, result.stderr)
        return result.stdout

    original = PROJECT.read_bytes()
    spec_bytes = PLAN.read_bytes()
    args = ["sweep", PROJECT, "--plan", PLAN]
    checkpoint = tmp / "configured-checkpoint"

    preview = json.loads(command([*args, "--dry-run"]))
    assert preview["case_count"] == 32 and preview["schema_version"] == 2
    assert preview["estimate"]["complex_samples"] == 32 * 336
    assert preview["estimate"]["dsp_render_sample_bound"] == 3 * 32 * 336
    assert not checkpoint.exists()
    destination = tmp / "result.json"
    destination.write_text("keep previous output")
    job = subprocess.Popen(
        [runner, *map(str, args), "--checkpoint", checkpoint, "--output", destination],
        env=ENV, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    try:
        deadline = time.monotonic() + 20
        while len(saved_rows(checkpoint)) < 3 and job.poll() is None:
            assert time.monotonic() < deadline, "No checkpoint rows"
            time.sleep(0.003)
        assert job.poll() is None, "Sweep finished before interruption"
        job.terminate()
        _, stderr = job.communicate(timeout=20)
        assert job.returncode == 130, stderr
    finally:
        if job.poll() is None:
            job.kill()
            job.communicate(timeout=10)

    assert destination.read_text() == "keep previous output"
    existing = saved_rows(checkpoint)
    assert 3 <= len(existing) < 32
    partial = json.loads(command([*args, "--checkpoint", checkpoint, "--inspect"]))
    assert partial["progress"]["completed"] == len(existing)
    args_resume = [*args, "--checkpoint", checkpoint, "--resume"]
    resumed = json.loads(command(args_resume))
    assert len(saved_rows(checkpoint)) == 32
    assert {name: saved_rows(checkpoint)[name] for name in existing} == existing
    assert resumed == json.loads(command(args))
    assert resumed["rows"][:len(existing)] == partial["rows"]
    assert len({row["id"] for row in resumed["rows"]}) == 32
    assert resumed["engine"]["engine"] == "native"
    manifest = json.loads((checkpoint / "manifest.json").read_text())
    assert manifest["version"] == 2
    assert manifest["experiment_sha256"] == preview["experiment"]["sha256"]

    altered_path = tmp / "altered.chronos.json"
    altered = json.loads(original)
    altered["variants"][0]["experiment"]["source_policy"]["serving_source_key"] = "east"
    altered["variants"][0].pop("experiment_evidence", None)
    altered_path.write_text(json.dumps(altered))
    command(["sweep", altered_path, "--plan", PLAN, "--checkpoint", checkpoint, "--resume"], status=4)

    scored = [row for row in resumed["rows"] if row["measurement"]["sync_status"] == "acquired"]
    missed = [row for row in resumed["rows"] if row["measurement"]["sync_status"] == "failed"]
    assert scored and missed
    assert all(row["measurement"]["ber"] is None for row in missed)
    assert all(row["measurement"]["bits_evaluated"] == 0 for row in missed)
    assert all(row["measurement"]["bits_discarded"] == 128 for row in missed)
    assert all(row["measurement"]["snr_db"] is None for row in resumed["rows"])
    assert any(row["measurement"]["sinr_db"] is not None for row in resumed["rows"])

    verified = []
    modified_path = tmp / "rerun.chronos.json"
    for row in (scored[0], missed[0], resumed["rows"][-1]):
        modified = json.loads(original)
        selected = modified["variants"][0]
        selected.pop("experiment_evidence", None)
        selected["settings"]["values"]["carrier_freq_hz"] = row["carrier_hz"]
        selected["settings"]["values"]["seed"] = row["seed"]
        selected["expected"]["effective_seed"] = row["seed"] + selected["settings"]["values"]["tick"]
        wall = selected["checkpoint"]["world"]["walls"][0]
        assert wall["attenuation_db"] == 13.0
        wall["material"] = row["material"]
        modified_path.write_text(json.dumps(modified))

        one = json.loads(command([modified_path, "--receiver", row["receiver_id"], "--tick", row["tick"]]))
        [observation] = one["observations"]
        assert one["experiment"]["sha256"] == row["experiment_sha256"]
        assert one["propagation_model"] == preview["model_version"]
        assert len(observation["samples"]) == 336
        for field in ("samples", "aligned_samples", "receiver_report", "receiver_key",
                      "serving_source_key", "serving_transmitter_id", "time_s"):
            assert row[field] == observation[field], field
        assert row["effective_noise_seed"] == observation["noise_seed"]
        assert row["source_metrics"] == observation["metrics"]
        verified.append(row["index"])

    for flavor, size in (("rows-csv", 32), ("summary-csv", 16)):
        table = list(csv.DictReader(io.StringIO(command(
            [*args, "--checkpoint", checkpoint, "--inspect", "--format", flavor]
        ))))
        assert len(table) == size
        assert all(row["experiment_sha256"] == manifest["experiment_sha256"] for row in table)
    assert original == PROJECT.read_bytes() and spec_bytes == PLAN.read_bytes()

    if legacy_runner:
        wall = Path("examples/projects/open-field-wall.chronos.json")
        wall_plan = Path("examples/sweeps/wall-material-carrier.json")
        cli = ["sweep", wall, "--plan", wall_plan]
        for choice in (["--dry-run"], []):
            # JSON object-key ordering is not an identity (e.g. BEAM atom maps).
            assert json.loads(command([*cli, *choice])) == json.loads(
                command([*cli, *choice], binary=legacy_runner)
            ), choice
        for flavor in ("rows-csv", "summary-csv"):
            choice = ["--format", flavor]
            assert command([*cli, *choice]) == command([*cli, *choice], binary=legacy_runner), choice
        old, new = tmp / "old", tmp / "new"
        command([*cli, "--checkpoint", old], binary=legacy_runner)
        command([*cli, "--checkpoint", new])
        assert (old / "manifest.json").read_bytes() == (new / "manifest.json").read_bytes()
        assert saved_rows(old) == saved_rows(new)
        assert json.loads(command([*cli, "--checkpoint", old, "--resume"])) == json.loads(command(cli))
        print("Unconfigured v1 plan ID and JSON data unchanged; CSVs, manifest and all checkpoint rows byte-identical")

    print(f"Configured native: {len(existing)} retained / {32 - len(existing)} added after SIGTERM; "
          f"{len(scored)} acquired, {len(missed)} failed; native individual rows {verified} matched "
          "every raw/corrected I/Q pair, metrics, report, stable physical IDs and seed.")


if __name__ == "__main__":
    if not 2 <= len(sys.argv) <= 3:
        raise SystemExit("usage: verify_configured_sweep_release.py CHRONOS_RUN [OLD_CHRONOS_RUN]")
    with tempfile.TemporaryDirectory(prefix="chronos-configured-test-") as root:
        binaries = [Path(arg).resolve() for arg in sys.argv[1:]]
        main(binaries[0], Path(root), *binaries[1:])
