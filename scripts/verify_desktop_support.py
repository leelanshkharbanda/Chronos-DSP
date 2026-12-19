#!/usr/bin/env python3
"""Check the installed-style, privacy-bounded support interface."""

import hashlib
import json
import os
from pathlib import Path
import resource
import shutil
import signal
import stat
import subprocess
import sys
import tempfile


def snapshot(directory):
    return sorted(str(path.relative_to(directory)) for path in directory.rglob("*"))


def limit_child_file_writes():
    # Only the synthetic report child hits a normal file-size error.
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))


def main():
    source = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="chronos-support-evidence-") as temp:
        root = Path(temp)
        release = root / "Relocated (read only) Studio"
        shutil.copytree(source, release, symlinks=True)
        home = root / "Home-should-not-be-read"
        home.mkdir()
        scene = home / "Project-Example-Must-Not-Appear.json"
        scene.write_text("Project-Content-Must-Not-Appear")
        log = home / "private.log"
        log.write_text("Private-Log-Is-Not-Support-Data")
        env = {
            "PATH": "/usr/bin:/bin",
            "HOME": str(home),
            "SCENE_DIR": str(home),
            "CHRONOS_DESKTOP_DATA_DIR": str(home),
            "SECRET_KEY_BASE": "Secret-Must-Not-Appear",
            "CHRONOS_SUPPORT_KEY": "Untrusted-Key-Must-Not-Appear",
            "ELIXIR_CLI_DRY_RUN": "Do-Not-Dump-Command-Arguments",
            "ERL_INETRC": str(home / "Do-Not-Read-Private-Network-Settings"),
            "TMPDIR": str(root),
            "LC_ALL": "C",
        }
        support = release / "bin/chronos-support"

        def call(*args, status=0, write_limited=False):
            proc = subprocess.run(
                [str(support), *map(str, args)],
                cwd=root, env=env, capture_output=True, text=True, timeout=10,
                restore_signals=not write_limited,
                preexec_fn=limit_child_file_writes if write_limited else None,
            )
            assert proc.returncode == status, (proc.returncode, proc.stdout, proc.stderr)
            assert proc.stderr == ""
            for secret in (*env.values(), scene.name, scene.read_text(), log.read_text()):
                assert secret not in proc.stdout or secret in {"C"}, "private data in support output"
            return json.loads(proc.stdout)

        before = snapshot(root)
        preview = call("diagnostics")
        assert snapshot(root) == before, "Preview created a file or directory"
        assert set(preview) == {"schema_version", "product", "platform", "runtime", "checks"}
        assert set(preview["product"]) == {"id", "version"}
        assert set(preview["platform"]) == {"os", "architecture", "kernel_major"}
        assert set(preview["runtime"]) == {"elixir", "otp", "erts"}
        assert preview["checks"] == {"native_dsp": "loaded"}

        output = root / "support (explicit).json"
        assert call("diagnostics", "--output", output) == {"status": "diagnostics_saved"}
        assert json.loads(output.read_text()) == preview
        assert stat.S_IMODE(output.stat().st_mode) == 0o600
        assert call("diagnostics", "--output", output, status=4) == {
            "status": "rejected", "code": "output_not_written"
        }
        assert json.loads(output.read_text()) == preview

        original = output.read_bytes()
        entries = set(root.iterdir())
        limited = root / "support (write limited).json"
        assert call("diagnostics", "--output", limited, status=4, write_limited=True) == {
            "status": "unconfirmed", "code": "output_unconfirmed"
        }
        assert limited.read_bytes() == b""
        assert stat.S_IMODE(limited.stat().st_mode) == 0o600
        assert set(root.iterdir()) == entries | {limited}
        assert output.read_bytes() == original

        archive, manifest, signature = [root / name for name in ("release.opaque", "manifest.json", "manifest.sig")]
        archive.write_bytes(b"synthetic unsigned archive")
        manifest.write_text(json.dumps({
            "schema_version": 1, "product": "chronos", "version": "3.3.0",
            "os": preview["platform"]["os"], "architecture": preview["platform"]["architecture"],
            "archive_bytes": archive.stat().st_size,
            "archive_sha256": hashlib.sha256(archive.read_bytes()).hexdigest()
        }))
        signature.write_bytes(b"X" * 64)
        before = snapshot(root)
        assert call("verify-update", archive, manifest, signature, status=3) == {
            "status": "rejected", "code": "no_trusted_update_key"
        }
        assert call("verify-update", archive, manifest, signature, "--key", archive, status=2) == {
            "status": "rejected", "code": "invalid_arguments"
        }
        assert snapshot(root) == before, "Verification wrote or activated files"

        native = list((release / "lib").glob("chronos-*/priv/native/chronos_dsp.so"))
        assert len(native) == 1 and native[0].resolve().is_relative_to(release.resolve())
        native[0].write_bytes(b"not a native library in this synthetic package copy")
        assert call("diagnostics")["checks"] == {"native_dsp": "unavailable"}
        assert scene.read_text() == "Project-Content-Must-Not-Appear"
        assert log.read_text() == "Private-Log-Is-Not-Support-Data"
        print("Support preview, explicit no-clobber save, update refusal and broken native status verified.")


if __name__ == "__main__":
    main()
