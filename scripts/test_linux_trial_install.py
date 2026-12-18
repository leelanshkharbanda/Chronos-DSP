#!/usr/bin/env python3
"""Run the unsigned staged-install lifecycle on real local Linux releases."""
import argparse
from contextlib import contextmanager
import hashlib
import http.client
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import tempfile
import time
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
INSTALLER = ROOT / "bin/chronos-linux-trial"
DOC_SHA = "b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d"
SYNTHETIC_SCENE = {
    "name": "linux-trial-user-data", "description": "Synthetic offline lifecycle evidence",
    "nodes": [{"id": "tx1", "type": "tx", "pos": [0, 0, 0], "vel": [0, 0, 0]},
              {"id": "rx1", "type": "rx", "pos": [4, 0, 0], "vel": [0, 0, 0]}],
    "walls": [],
}


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def request(port, path, method="GET", headers=None, content=None):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=4)
    try:
        client.request(method, path, body=content, headers=headers or {})
        response = client.getresponse()
        return response.status, dict(response.getheaders()), response.read()
    finally:
        client.close()


@contextmanager
def studio(release, env, capture):
    capture.unlink(missing_ok=True)
    with socket.socket() as socket_:
        socket_.bind(("127.0.0.1", 0))
        port = socket_.getsockname()[1]
    origin = f"http://127.0.0.1:{port}"
    proc = subprocess.Popen([str(release / "bin/chronos-studio"), "--port", str(port)],
                            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        deadline = time.monotonic() + 12
        while not capture.is_file() and time.monotonic() < deadline and proc.poll() is None:
            time.sleep(.04)
        assert capture.is_file(), "Installed launcher did not start"
        parts = urlsplit(capture.read_text().strip())
        assert (parts.scheme, parts.netloc, parts.path) == ("http", f"127.0.0.1:{port}", "/desktop")
        assert parts.fragment
        listeners = [row.split()[1] for protocol in ("tcp", "tcp6")
                     for row in Path("/proc/net", protocol).read_text().splitlines()[1:] if row.split()[3] == "0A"]
        assert listeners == [f"0100007F:{port:04X}"], listeners
        assert request(port, "/readyz")[0] == 403
        assert request(port, "/api/scenes")[0] == 403
        status, headers, _ = request(port, "/desktop/session", "POST",
                                     {"Origin": origin, "Content-Type": "text/plain"}, parts.fragment)
        assert status == 204
        authorization = {"Cookie": headers["set-cookie"].split(";", 1)[0], "Origin": origin}
        code, _, body = request(port, "/readyz", headers=authorization)
        assert code == 200
        data = json.loads(body)
        assert data["status"] == "ready" and data["nif_loaded"] and data["require_nif"]
        yield port, authorization
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
        output, _ = proc.communicate(timeout=10)
        assert proc.returncode == 0 and "native DSP" in output
        capture.unlink(missing_ok=True)
    with socket.socket() as test:
        assert test.connect_ex(("127.0.0.1", port)) != 0


def trial(args, working):
    # The commands themselves use no network except the isolated loopback.
    assert os.getuid() != 0
    data, home, tmp = (working / item for item in ("App Data", "Clean Home", "Runtime Files"))
    home.mkdir(mode=0o700)
    tmp.mkdir(mode=0o700)
    capture, opener = working / "Browser Call", working / "Fake Browser"
    opener.write_text('#!/bin/sh\n[ "$#" -eq 1 ] || exit 1\nprintf "%s\\n" "$1" > "$CAPTURE"\n')
    opener.chmod(0o700)
    env = {"PATH": "/usr/bin:/bin", "LANG": "C.UTF-8", "HOME": str(home), "TMPDIR": str(tmp),
           "CHRONOS_DESKTOP_DATA_DIR": str(data), "CHRONOS_DESKTOP_BROWSER": str(opener), "CAPTURE": str(capture)}
    prefix = working / "Private Installed Programs"
    base = [str(INSTALLER), "--prefix", str(prefix)]

    def installer(*command, error=None):
        res = subprocess.run([*base, *map(str, command)], env=env, text=True, capture_output=True, timeout=40)
        if error is None:
            assert res.returncode == 0, res.stdout + res.stderr
        else:
            assert res.returncode != 0 and error in res.stderr, res.stdout + res.stderr
        return res.stdout.strip()

    def state(current, previous):
        assert json.loads(installer("status")) == {"current": current, "previous": previous}
        assert not list((prefix / "versions").glob(".stage-*"))

    def compare_cli(release, app_version):
        import struct
        aggregate = hashlib.sha256()
        for case in ("baseline", "concrete-wall"):
            res = subprocess.run([str(release / "bin/chronos-run"), str(args.fixture), "--variant", case,
                                  "--receiver", "rx1", "--range", "7:17"], env=env,
                                 capture_output=True, check=True, timeout=15)
            observations = json.loads(res.stdout)["observations"]
            assert len(observations) == 11 and all(len(obs["samples"]) == 128 for obs in observations)
            for observation in observations:
                provenance = observation["engine"]
                assert provenance["app_version"] == app_version and provenance["engine"] == "native"
                for re, im in observation["samples"]:
                    aggregate.update(struct.pack("<ff", re, im))
        assert aggregate.hexdigest() == DOC_SHA

    def read_scene(port, headers):
        code, _, raw = request(port, "/api/scenes/" + SYNTHETIC_SCENE["name"], headers=headers)
        assert code == 200
        return json.loads(raw)

    print(f"Lifecycle installer/launch runs unprivileged as UID {os.geteuid()}", flush=True)
    state(None, None)
    installer("install", args.v1, "--sha256", "0" * 64, error="SHA-256 mismatch")
    state(None, None)
    installer("install", args.v1, "--sha256", sha(args.v1))
    state("trial-v1", None)
    first = Path(installer("release-path"))
    with studio(first, env, capture) as (port, headers):
        code, _, raw = request(port, "/api/scenes", "POST", headers | {"Content-Type": "application/json"},
                               json.dumps(SYNTHETIC_SCENE))
        assert code == 201, raw
        saved = json.loads(raw)["scene"]
        assert saved == read_scene(port, headers)
    compare_cli(first, "3.2.0")
    saved_file = data / "scenes" / (SYNTHETIC_SCENE["name"] + ".json")
    old_sha = sha(saved_file)
    key_sha = sha(data / "launch.key")
    print("PASS first install, private launcher, native replay, and application-created synthetic scene", flush=True)

    installer("install", args.v2, "--sha256", sha(args.v2))
    state("trial-v2", "trial-v1")
    second = Path(installer("release-path"))
    assert second != first
    compare_cli(second, "3.2.0-trial.2")
    with studio(second, env, capture) as (port, headers):
        assert saved == read_scene(port, headers)
    assert sha(saved_file) == old_sha and sha(data / "launch.key") == key_sha
    print("PASS staged upgrade to a distinct app version; scene and private launch identity retained", flush=True)

    # Deliberately damage only a laboratory copy, then repackage it so all
    # archive checksums are internally valid but the native startup must fail.
    bad_bundle, bad = working / "bad.tar.gz", working / "Incomplete Runtime"
    shutil.copytree(second, bad)
    nif, = (bad / "lib").glob("chronos-*/priv/native/chronos_dsp.so")
    nif.write_bytes(b"synthetic invalid native library for the staged failure test\n")
    installer("bundle", bad, bad_bundle, "--id", "trial-broken", "--source", "0" * 40)
    installer("install", bad_bundle, "--sha256", sha(bad_bundle), error="Staged private native startup failed")
    state("trial-v2", "trial-v1")
    assert not (prefix / "versions" / "trial-broken").exists()
    assert sha(saved_file) == old_sha and sha(data / "launch.key") == key_sha
    compare_cli(second, "3.2.0-trial.2")
    print("PASS integrity-valid archive with broken NIF was rejected before activation", flush=True)

    installer("rollback")
    state("trial-v1", "trial-v2")
    assert Path(installer("release-path")) == first
    compare_cli(first, "3.2.0")
    with studio(first, env, capture) as (port, headers):
        assert saved == read_scene(port, headers)
    print("PASS explicit rollback to the first release with the same native IQ and saved scene", flush=True)

    installer("uninstall")
    state(None, None)
    installer("release-path", error="No installed release")
    assert not first.exists() and not second.exists()
    assert sha(saved_file) == old_sha and sha(data / "launch.key") == key_sha
    assert not any(tmp.iterdir())
    print("PASS uninstall removed both versions; scene and private data retained byte for byte", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for item in ("v1", "v2", "fixture"):
        parser.add_argument(item, type=lambda value: Path(value).resolve(strict=True))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="chronos-linux trial ") as directory:
        trial(args, Path(directory))
