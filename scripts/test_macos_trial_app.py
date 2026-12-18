#!/usr/bin/env python3
"""Verify a local .app in a disposable home and a loopback-only test sandbox."""

import argparse
from contextlib import contextmanager
import errno
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit

from test_chronos_studio import free_port, listening, request, smoke
from verify_wall_replay import verify

ROOT = Path(__file__).resolve().parents[1]
PROFILE = """(version 1)
(allow default)
(deny network*)
(allow network-inbound (local ip "localhost:*"))
(allow network-outbound (remote ip "localhost:*"))
(allow network-bind (local ip "localhost:*"))
"""
IQ_SHA = "b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d"
FIXTURE = ROOT / "examples/projects/open-field-wall.chronos.json"
PAYLOAD = Path("Contents/Resources/chronos")
LAUNCHER = Path("Contents/MacOS/ChronosStudio")
INFO = Path("Contents/Info.plist")


def native_check(app, env, expected=0):
    port = free_port()
    result = subprocess.run([app / LAUNCHER, "--check", "--port", str(port)], env=env,
                            text=True, capture_output=True, timeout=20)
    assert result.returncode == expected, result.stdout + result.stderr
    assert not listening(port)
    return result.stdout + result.stderr


@contextmanager
def session(app, env, capture):
    capture.unlink(missing_ok=True)
    port = free_port()
    origin = f"http://127.0.0.1:{port}"
    proc = subprocess.Popen([app / PAYLOAD / "bin/chronos-studio", "--port", str(port)],
                            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        end = time.monotonic() + 15
        while not capture.is_file() and time.monotonic() < end and proc.poll() is None:
            time.sleep(0.04)
        assert capture.is_file(), "bundled launcher never invoked the browser stub"
        address = urlsplit(capture.read_text().strip())
        assert (address.scheme, address.netloc, address.path) == ("http", f"127.0.0.1:{port}", "/desktop")
        assert request(port, "/readyz")[0] == 403
        code, headers, _ = request(port, "/desktop/session", "POST",
                                   {"Origin": origin, "Content-Type": "text/plain"}, address.fragment)
        assert code == 204
        cookie = headers["set-cookie"].split(";", 1)[0]
        code, _, body = request(port, "/readyz", headers={"Cookie": cookie})
        assert code == 200 and all(json.loads(body)[field] for field in ("nif_loaded", "require_nif"))
        yield port, origin, cookie
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
        try:
            output, _ = proc.communicate(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.communicate()
            raise
        capture.unlink(missing_ok=True)
        assert not listening(port)
        if sys.exc_info()[0] is None:
            assert proc.returncode == 0 and "native DSP" in output, output


def save_project(port, origin, cookie):
    code, headers, body = request(port, "/studio/projects", headers={"Cookie": cookie})
    assert code == 200
    csrf = re.search(r'<meta name="csrf-token" content="([^"]+)"', body)[1]
    cookie = headers.get("set-cookie", cookie).split(";", 1)[0]
    boundary = "chronos-macos-fixture"
    parts = [f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"\r\n\r\n{value}\r\n'
             for key, value in (("_csrf_token", csrf), ("name", "Offline Mac Trial"))]
    parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="wall.json"\r\n'
                 f'Content-Type: application/json\r\n\r\n{FIXTURE.read_text()}\r\n--{boundary}--\r\n')
    code, headers, _ = request(port, "/studio/projects/import", "POST",
                               {"Origin": origin, "Cookie": cookie,
                                "Content-Type": f"multipart/form-data; boundary={boundary}"},
                               "".join(parts).encode())
    assert code == 303
    return headers["location"]


def saved_project(port, cookie, project):
    code, _, body = request(port, project + "/export?revision=1", headers={"Cookie": cookie})
    assert code == 200
    assert json.loads(body) == json.loads(FIXTURE.read_text())
    return json.loads(body)


def wall_replay(payload, env, output):
    formats = {"json": ".json", "metrics-csv": "-metrics.csv",
               "samples-csv": "-iq.csv", "markdown": ".md"}
    output.mkdir()
    for case in ("baseline", "concrete-wall"):
        for format_, suffix in formats.items():
            subprocess.run([payload / "bin/chronos-run", FIXTURE, "--variant", case,
                            "--receiver", "rx1", "--range", "7:17", "--format", format_,
                            "--output", output / (case + suffix)],
                           env=env, capture_output=True, check=True, timeout=25)
    verify(FIXTURE, output, compatibility=False)
    raw = b"".join(struct.pack("<ff", re_, im) for case in ("baseline", "concrete-wall")
                   for obs in json.loads((output / (case + ".json")).read_bytes())["observations"]
                   for re_, im in obs["samples"])
    assert len(raw) == 2816 * 8 and hashlib.sha256(raw).hexdigest() == IQ_SHA
    print(f"PASS: 2816 binary32 I/Q pairs, SHA-256 {IQ_SHA}")


def trial(app, scratch, upgrade=None):
    with socket.socket() as probe:
        probe.settimeout(1)
        assert probe.connect_ex(("192.0.2.1", 443)) in (errno.EACCES, errno.EPERM), "egress not denied"
    launch_test = scratch / "Packaged Launcher"
    launch_test.mkdir()
    smoke(app / PAYLOAD, launch_test)
    if upgrade:
        upgrade_test = scratch / "Updated Packaged Launcher"
        upgrade_test.mkdir()
        smoke(upgrade / PAYLOAD, upgrade_test)
    print("PASS: offline launcher, busy port, authenticated second launch, native readiness and shutdown.")

    home, tmp = (scratch / name for name in ("Isolated Home", "Runtime Files"))
    programs = home / "Applications"
    programs.mkdir(parents=True, mode=0o700)
    tmp.mkdir(mode=0o700)
    opener, capture = scratch / "Browser Stub", scratch / "URI Capture"
    opener.write_text('#!/bin/sh\n[ "$#" -eq 1 ] && printf "%s\\n" "$1" > "$URI_CAPTURE"\n')
    opener.chmod(0o700)
    data = home / "Library/Application Support/Chronos DSP"
    env = {"HOME": str(home), "TMPDIR": str(tmp), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
           "CHRONOS_DESKTOP_BROWSER": str(opener), "URI_CAPTURE": str(capture),
           "RELEASE_DISTRIBUTION": "none"}
    active, previous, stage = (programs / (name + ".app") for name in ("Chronos Studio", "Previous", "Stage"))
    shutil.copytree(app, stage)
    assert "(new)" in native_check(stage, env)
    stage.rename(active)
    with session(active, env, capture) as (port, origin, cookie):
        project = save_project(port, origin, cookie)
        saved = saved_project(port, cookie, project)
    def ledger():
        return {file.relative_to(data): file.read_bytes() for file in data.rglob("*") if file.is_file()}

    before = ledger()
    assert before[Path("launch.key")] and any(path.parts[0] == "projects" for path in before)
    wall_replay(active / PAYLOAD, env, scratch / "Wall Replay")

    shutil.copytree(upgrade or app, stage)
    if upgrade:
        assert (stage / "Contents/Resources/Trial.txt").read_bytes() != (
            active / "Contents/Resources/Trial.txt").read_bytes()
        with (active / INFO).open("rb") as first, (stage / INFO).open("rb") as second:
            assert plistlib.load(first)["CFBundleVersion"] != plistlib.load(second)["CFBundleVersion"]
    else:
        with (stage / INFO).open("rb") as source:
            metadata = plistlib.load(source)
        metadata["CFBundleVersion"] = "2"
        with (stage / INFO).open("wb") as target:
            plistlib.dump(metadata, target)
    assert "(new)" in native_check(stage, env)
    active.rename(previous)
    stage.rename(active)
    with session(active, env, capture) as (port, _, cookie):
        assert saved_project(port, cookie, project) == saved
    assert before == ledger()
    if upgrade:
        wall_replay(active / PAYLOAD, env, scratch / "Updated Wall Replay")
    print("PASS: staged candidate with a distinct bundle build number reopened the same saved project.")

    shutil.copytree(app, stage)
    nif, = (stage / PAYLOAD / "lib").glob("chronos-*/priv/native/chronos_dsp.so")
    nif.unlink()
    assert "native DSP did not start" in native_check(stage, env, 1)
    shutil.rmtree(stage)
    with session(active, env, capture) as (port, _, cookie):
        assert saved_project(port, cookie, project) == saved
    print("PASS: missing NIF rejected before activation; current candidate still reopened the project.")

    assert "(new)" in native_check(previous, env)
    active.rename(stage)
    previous.rename(active)
    with session(active, env, capture) as (port, _, cookie):
        assert saved_project(port, cookie, project) == saved
    assert before == ledger()
    shutil.rmtree(stage)
    shutil.rmtree(active)
    assert not any(programs.iterdir()) and before == ledger()
    print("PASS: rollback retained the project; program-only removal retained all private project bytes.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=lambda value: Path(value).resolve(strict=True))
    parser.add_argument("--upgrade", type=lambda value: Path(value).resolve(strict=True))
    args = parser.parse_args()
    if sys.platform != "darwin" or os.geteuid() == 0:
        parser.error("Run as a standard user on an Apple silicon Mac.")
    if os.environ.get("CHRONOS_TEST_LOOPBACK") != "1":
        command = ["/usr/bin/sandbox-exec", "-p", PROFILE, "/usr/bin/env",
                   "CHRONOS_TEST_LOOPBACK=1", sys.executable, __file__, args.app]
        if args.upgrade:
            command += ["--upgrade", args.upgrade]
        subprocess.run(command, check=True)
        return
    with tempfile.TemporaryDirectory(prefix="Chronos app trial ") as scratch:
        trial(args.app, Path(scratch), args.upgrade)


if __name__ == "__main__":
    main()
