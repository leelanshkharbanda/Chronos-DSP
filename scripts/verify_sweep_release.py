#!/usr/bin/env python3
"""Exercise the actual offline sweep binary with independent packaged processes."""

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

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "examples/projects/open-field-wall.chronos.json"
EXAMPLE = ROOT / "examples/sweeps/wall-material-carrier.json"


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and sys.argv[2] != "--tx-power"):
        raise SystemExit("Usage: verify_sweep_release.py CHRONOS_RUN [--tx-power]")
    runner = Path(sys.argv[1]).resolve()
    power = len(sys.argv) == 3
    env = {**os.environ, "PATH": "/usr/bin:/bin", "ERL_FLAGS": "+S 2:2"}

    with tempfile.TemporaryDirectory(prefix="chronos-sweep-evidence-") as tmp:
        tmp = Path(tmp)
        source = tmp / "study.chronos.json"
        source.write_bytes(FIXTURE.read_bytes())
        project_hash = sha256(source)

        spec = json.loads(EXAMPLE.read_text())
        spec["seeds"] = list(range(1, 17 if power else 33))
        if power:
            spec["tx_power_dbm"] = [0, 20]
        plan = tmp / "plan.json"
        plan.write_text(json.dumps(spec))
        spec_hash = sha256(plan)
        checkpoint = tmp / "sweep-state"
        destination = tmp / "result.json"
        args = [str(runner), "sweep", str(source), "--plan", str(plan)]
        resume_args = ["--checkpoint", str(checkpoint), "--resume"]

        def release(*options, status=0):
            result = subprocess.run(
                [*args, *options], cwd=tmp, env=env, capture_output=True, text=True, timeout=60
            )
            assert result.returncode == status, (options, result.returncode, result.stderr)
            return result.stdout, result.stderr

        preview = json.loads(release("--dry-run")[0])
        assert preview["case_count"] == 256
        assert preview["estimate"]["world_tick_steps"] == 128
        if power:
            assert preview["units"]["tx_power_dbm"] == "dBm"
            assert preview["power_target"] == {"saved_dbm": 10, "source_key": None, "transmitter_id": None}
        assert not checkpoint.exists()
        destination.write_text("previous export")

        interrupt = subprocess.Popen(
            [*args, "--checkpoint", str(checkpoint), "--output", str(destination)],
            cwd=tmp,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

        try:
            deadline = time.monotonic() + 25
            while len(list(checkpoint.glob("case-*.json"))) < 4 and interrupt.poll() is None:
                assert time.monotonic() < deadline, "No rows committed before the deadline"
                time.sleep(0.01)

            assert interrupt.poll() is None, "Sweep finished before it could be interrupted"
            interrupt.terminate()
            _, interrupted_stderr = interrupt.communicate(timeout=30)
            assert interrupt.returncode == 130, (interrupt.returncode, interrupted_stderr)
        finally:
            if interrupt.poll() is None:
                interrupt.kill()
                interrupt.communicate(timeout=10)

        assert destination.read_text() == "previous export"
        partial = json.loads(release("--checkpoint", str(checkpoint), "--inspect")[0])
        assert partial["status"] == "partial"
        assert partial["engine"]["engine"] == "native"
        partial_count = partial["progress"]["completed"]
        assert 4 <= partial_count < 256
        assert partial["plan"]["plan_id"] == preview["plan_id"]
        committed = {f.name: sha256(f) for f in checkpoint.glob("case-*.json")}

        # A resumed run can finish its cases before final export fails. Rows must
        # survive, including rows written by the terminated process.
        _, error = release(*resume_args, "--output", str(tmp / "absent-parent/out.json"), status=4)
        assert "output_failed" in error
        assert len(list(checkpoint.glob("case-*.json"))) == 256
        assert {name: sha256(checkpoint / name) for name in committed} == committed

        release(*resume_args, "--output", str(destination))
        resumed = json.loads(destination.read_text())
        assert resumed["status"] == "completed"
        assert resumed["engine"]["engine"] == "native"
        assert resumed["progress"] == {"completed": 256, "failed": 0, "succeeded": 256, "total": 256}
        assert resumed["rows"][:partial_count] == partial["rows"]
        assert [row["index"] for row in resumed["rows"]] == list(range(1, 257))
        assert len({row["id"] for row in resumed["rows"]}) == 256
        assert resumed == json.loads(release()[0])

        for export, size in [("rows-csv", 256), ("summary-csv", 16 if power else 8)]:
            output, _ = release("--checkpoint", str(checkpoint), "--inspect", "--format", export)
            rows = list(csv.DictReader(io.StringIO(output)))
            assert len(rows) == size, (export, len(rows))
            assert {row["engine"] for row in rows} == {"native"}
            if power:
                assert {row["tx_power_dbm"] for row in rows} == {"0", "20"}
                assert all(row["tx_source_key_json"] == "null" for row in rows)
            else:
                assert "tx_power_dbm" not in rows[0]

        if power:
            verify_power_reruns(runner, source, tmp, env, resumed["rows"])

        assert sha256(source) == project_hash and sha256(plan) == spec_hash
        print(
            f"Native release: SIGTERM retained {partial_count} rows; a failed export retained "
            "all 256; cold resume exactly matched the uninterrupted study and CSV counts."
        )


def verify_power_reruns(runner, source, tmp, env, rows):
    points = [row for row in rows if row["seed"] == 1 and row["tick"] == 7]
    assert {(p["material"], p["carrier_hz"], p["tx_power_dbm"]) for p in points} == {
        (material, hz, dbm)
        for material in ("concrete", "glass")
        for hz in (2_400_000_000, 5_800_000_000)
        for dbm in (0, 20)
    }
    path = tmp / "single.chronos.json"
    for row in points:
        document = json.loads(source.read_bytes())
        [variant] = document["variants"]
        variant["settings"]["values"]["tx_power"] = row["tx_power_dbm"]
        variant["settings"]["values"]["carrier_freq_hz"] = row["carrier_hz"]
        variant["checkpoint"]["world"]["walls"][0]["material"] = row["material"]
        path.write_text(json.dumps(document))
        outcome = subprocess.run(
            [runner, path, "--variant", "concrete-wall", "--receiver", "rx1", "--tick", "7"],
            cwd=tmp, env=env, capture_output=True, text=True, timeout=45
        )
        assert outcome.returncode == 0, outcome.stderr
        [observed] = json.loads(outcome.stdout)["observations"]
        assert observed["engine"]["engine"] == "native"
        assert row["samples"] == observed["samples"]
        assert row["effective_noise_seed"] == observed["effective_noise_seed"]
        assert row["measurement"]["sample_power_linear"] == observed["frame"]["metrics"]["received_power"]

    print("Eight material × carrier × power points matched actual standalone native I/Q and power.")


if __name__ == "__main__":
    main()
