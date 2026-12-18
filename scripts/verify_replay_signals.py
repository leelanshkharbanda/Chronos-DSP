#!/usr/bin/env python3
"""Check cancellation of a real packaged replay without replacing its output."""

import argparse
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time


def verify(runner, project, scratch, shutdown):
    output = scratch / "existing.json"
    original = b'{"previous_result":true}\n'
    output.write_bytes(original)
    home = scratch / "home"
    home.mkdir(exist_ok=True)
    env = {"PATH": os.defpath, "HOME": str(home), "TMPDIR": str(scratch), "PORT": "disabled"}
    command = [str(runner), str(project), "--range", "99937:100000", "--output", str(output)]
    with subprocess.Popen(
        command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, start_new_session=True
    ) as run:
        try:
            deadline = time.monotonic() + 10
            while not any(scratch.glob("chronos-run.*")) and run.poll() is None:
                if time.monotonic() >= deadline:
                    raise RuntimeError("Chronos did not create its isolated runtime directory")
                time.sleep(0.01)
            # Let the wrapper launch BEAM before requesting an interruption.
            time.sleep(0.25)
            if run.poll() is not None:
                raise RuntimeError("Replay stopped before it could be interrupted")
            run.send_signal(shutdown)
            stdout, stderr = run.communicate(timeout=15)
        finally:
            if run.poll() is None:
                os.killpg(run.pid, signal.SIGKILL)
                run.communicate()
    assert (run.returncode, stdout) == (130, b""), (run.returncode, stdout, stderr)
    assert b"cancelled" in stderr, stderr
    assert output.read_bytes() == original, "Cancelling replaced the previous export"
    assert not list(scratch.glob(".chronos-run-*")), "A partial export was left behind"
    assert not list(scratch.glob("chronos-run.*")), "The isolated runtime was not removed"
    print(f"PASS {shutdown.name}: exit 130, old output kept, no partial output or runtime left")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runner", type=Path)
    parser.add_argument("project", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="chronos replay signals ") as name:
        for kind in (signal.SIGINT, signal.SIGTERM):
            verify(args.runner.resolve(strict=True), args.project.resolve(strict=True), Path(name), kind)


if __name__ == "__main__":
    main()
