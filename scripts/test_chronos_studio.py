#!/usr/bin/env python3
"""Exercise the shipped Unix launcher on a copied release, with no real browser."""

import http.client
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import urlencode, urlsplit


def request(port, path, method="GET", headers=None, body=None):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        client.request(method, path, body=body, headers=headers or {})
        result = client.getresponse()
        return result.status, dict(result.getheaders()), result.read().decode()
    finally:
        client.close()


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def listening(port):
    with socket.socket() as probe:
        probe.settimeout(1)
        return probe.connect_ex(("127.0.0.1", port)) == 0


def assert_mode(path, mode):
    assert stat.S_IMODE(path.stat().st_mode) == mode, "incorrect private file permissions"


def check_upgrade(port, path, origin, cookie=None):
    headers = {
        "Connection": "Upgrade",
        "Upgrade": "websocket",
        "Sec-WebSocket-Version": "13",
        "Sec-WebSocket-Key": "MDEyMzQ1Njc4OWFiY2RlZg==",
        "Origin": origin,
    }
    if cookie:
        headers["Cookie"] = cookie

    status, _, _ = request(port, path, headers=headers)
    return status


def smoke(original, root):
    staged = root / "Relocated Chronos Studio"
    shutil.copytree(original, staged, symlinks=True)

    data, home, temp = [root / x for x in ("Private Data", "Clean Home", "System Temp")]
    home.mkdir()
    temp.mkdir(mode=0o700)

    opened = root / "Opener Capture"
    opener = root / "Browser Opener Stub"
    opener.write_text('#!/bin/sh\n[ "$#" -eq 1 ] || exit 1\nprintf "%s\\n" "$1" >> "$OPENER_CAPTURE"\n')
    opener.chmod(0o700)
    env = {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": str(home),
        "TMPDIR": str(temp),
        "CHRONOS_DESKTOP_DATA_DIR": str(data),
        "CHRONOS_DESKTOP_BROWSER": str(opener),
        "OPENER_CAPTURE": str(opened),
        # The desktop launcher must ignore deploy/headless configuration.
        "SCENE_DIR": str(root / "Wrong Scene Folder"),
        "CHRONOS_HEADLESS": "1",
        "SECRET_KEY_BASE": "intentionally invalid",
        "PORT": "invalid",
        "PHX_HOST": "0.0.0.0",
        "RELEASE_DISTRIBUTION": "name",
    }
    launcher = [str(staged / "bin/chronos-studio")]
    port = free_port()
    origin = f"http://127.0.0.1:{port}"
    command = launcher + ["--port", str(port)]

    check = subprocess.run(command + ["--check"], env=env, capture_output=True, text=True, timeout=15)
    assert check.returncode == 0 and "(new)" in check.stdout, check.stdout + check.stderr
    assert not listening(port) and not opened.exists()
    assert_mode(data, 0o700)
    assert_mode(data / "scenes", 0o700)
    assert_mode(data / "projects", 0o700)
    assert_mode(data / "launch.key", 0o600)
    assert not (root / "Wrong Scene Folder").exists()
    assert not any(temp.iterdir()), "check left temporary release state"

    # A different service listening on an ephemeral port is not our instance.
    # Serve a harmless HTTP response so the test does not rely on a timeout.
    with socket.socket() as busy:
        busy.bind(("127.0.0.1", 0))
        busy.listen()
        occupied_port = busy.getsockname()[1]

        def serve_once():
            peer, _ = busy.accept()
            with peer:
                peer.settimeout(3)
                peer.recv(4096)
                peer.sendall(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nnot this studio")

        service = threading.Thread(target=serve_once, daemon=True)
        service.start()
        wrong = subprocess.run(
            launcher + ["--port", str(occupied_port)], env=env, capture_output=True, text=True, timeout=15
        )
        service.join(4)
        assert wrong.returncode != 0 and "unverified process" in wrong.stderr, wrong.stdout + wrong.stderr
        assert not opened.exists()

    stdout_path = root / "Studio Output"
    with stdout_path.open("w") as stdout:
        studio = subprocess.Popen(command, env=env, stdout=stdout, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 15
            while "native DSP" not in stdout_path.read_text() and time.monotonic() < deadline and studio.poll() is None:
                time.sleep(0.05)
            assert "native DSP" in stdout_path.read_text(), stdout_path.read_text()
            assert studio.poll() is None

            if sys.platform == "darwin":
                ps = subprocess.check_output(
                    ["/usr/bin/pgrep", "-P", str(studio.pid), "-x", "beam.smp"], text=True
                ).strip()
                listeners = subprocess.check_output(
                    ["/usr/sbin/lsof", "-nP", "-a", "-p", ps, "-iTCP", "-sTCP:LISTEN", "-Fn"], text=True
                )
                assert [line[1:] for line in listeners.splitlines() if line.startswith("n")] == [f"127.0.0.1:{port}"]

            (url,) = opened.read_text().splitlines()
            parts = urlsplit(url)
            assert (parts.scheme, parts.netloc, parts.path, parts.query) == ("http", f"127.0.0.1:{port}", "/desktop", "")
            grant = parts.fragment
            assert grant and grant not in stdout_path.read_text()

            for path in ("/", "/readyz", "/api/scenes", "/studio/projects"):
                assert request(port, path)[0] == 403, f"anonymous access to {path}"
            assert request(port, "/desktop", headers={"Host": f"localhost:{port}"})[0] == 403
            assert check_upgrade(port, "/live/websocket", origin) == 403
            assert check_upgrade(port, "/api/socket/websocket", origin) == 403
            status, _, launch_page = request(port, "/desktop")
            assert status == 200 and "/assets/js/desktop_bootstrap.js" in launch_page
            assert request(port, "/assets/js/desktop_bootstrap.js")[0] == 200

            post_headers = {"Origin": origin, "Content-Type": "text/plain"}
            assert request(port, "/desktop/session", "POST", post_headers, grant)[0] == 204
            # Reopen through the launcher to acquire a new grant; the process should not be replaced.
            again = subprocess.run(command, env=env, capture_output=True, text=True, timeout=15)
            assert again.returncode == 0 and "already running" in again.stdout, again.stdout + again.stderr
            assert studio.poll() is None
            _, next_url = opened.read_text().splitlines()
            next_grant = urlsplit(next_url).fragment
            assert next_grant and next_grant != grant
            assert next_grant not in again.stdout + again.stderr
            assert request(port, "/desktop/session", "POST", post_headers, grant)[0] == 403

            status, headers, _ = request(port, "/desktop/session", "POST", post_headers, next_grant)
            assert status == 204
            cookie_header = headers["set-cookie"]
            assert all(attr in cookie_header for attr in ("HttpOnly", "SameSite=Strict"))
            cookie = cookie_header.split(";", 1)[0]
            status, headers, html = request(port, "/", headers={"Cookie": cookie})
            assert status == 200 and '/assets/app.js' in html
            status, _, start = request(port, "/studio", headers={"Cookie": cookie})
            assert status == 200 and 'id="open-local-projects"' in start, start
            status, private_headers, projects = request(port, "/studio/projects", headers={"Cookie": cookie})
            assert status == 200 and 'id="project-new"' in projects, projects
            assert private_headers["cache-control"] == "no-store"
            assert request(port, "/readyz", headers={"Cookie": cookie})[0] == 200
            assert request(port, "/api/scenes", headers={"Cookie": cookie})[0] == 200
            assert request(port, "/api/scenes", "POST", {"Cookie": cookie, "Origin": "https://example.test"}, "{}")[0] == 403
            token = re.search(r'<meta name="csrf-token" content="([^"]+)"', html)[1]
            web_cookie = headers["set-cookie"].split(";", 1)[0]
            query = urlencode({"_csrf_token": token, "vsn": "2.0.0"})
            assert check_upgrade(port, f"/live/websocket?{query}", origin, web_cookie) == 101

            check = subprocess.run(command + ["--check"], env=env, capture_output=True, text=True, timeout=15)
            assert check.returncode == 0 and "(existing)" in check.stdout and studio.poll() is None
            assert len(opened.read_text().splitlines()) == 2
            studio.send_signal(signal.SIGTERM)
            status = studio.wait(timeout=10)
            assert status == 0, (status, stdout_path.read_text())
        finally:
            if studio.poll() is None:
                studio.send_signal(signal.SIGTERM)
                studio.wait(timeout=10)
        assert not listening(port)
        assert not any(temp.iterdir()), "studio left temporary release state"

    # No-browser mode uses the same native/loopback startup path without the opener.
    quiet = subprocess.Popen(command + ["--no-browser"], env=env, stdout=subprocess.PIPE, text=True)
    try:
        deadline = time.monotonic() + 15
        while not listening(port) and time.monotonic() < deadline and quiet.poll() is None:
            time.sleep(0.05)
        assert listening(port) and quiet.poll() is None
        assert len(opened.read_text().splitlines()) == 2
        assert request(port, "/", headers={"Cookie": cookie})[0] == 403
    finally:
        quiet.send_signal(signal.SIGTERM)
        stdout, _ = quiet.communicate(timeout=10)
    assert "native DSP" in stdout and quiet.returncode == 0, stdout
    assert not listening(port) and not any(temp.iterdir())


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/test_chronos_studio.py RELEASE_DIR")
    with tempfile.TemporaryDirectory(prefix="chronos-desktop-test-") as scratch:
        smoke(Path(sys.argv[1]).resolve(), Path(scratch))
    print("PASS: relocated native launch, browser session, busy port, second launch and clean shutdown.")
