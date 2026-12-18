#!/usr/bin/env python3
"""Build an offline, package-scoped notice bundle; unresolved items fail the gate."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import tomllib


SOURCE = Path(__file__).resolve().parents[1]
NAME = re.compile(r"\A[A-Za-z0-9_.+-]+\Z")
NOTICE = re.compile(r"\A(?:licen[cs]e|notice|copying|copyright)(?:[.-].*)?\Z", re.I)
OTP = {"asn1", "compiler", "crypto", "kernel", "public_key", "runtime_tools", "sasl", "ssl", "stdlib"}
ELIXIR = {"eex", "elixir", "iex", "logger", "mix"}
MIX_LOCK = re.compile(r'^\s*"([^"]+)":\s*\{:hex,\s*:([a-z0-9_]+),\s*"([^"]+)"', re.M)
STATIC = {
    "echarts.min.js": "bf4a223524e40b77c304bec67e1222cf551f14880cf42c69dc046558e11c07b1",
    "three.module.min.js": "86bcee248b64f44bcfc23c331ae74619061957d59cab040171dcb6fb5900beb6",
    "three.core.min.js": "0e9dd2793e01d0d9eb4f2ab00b4ffcdd4488275ebebee5c31fa8d347bc29f0bf",
    "OrbitControls.js": "faabb4e8dfd9235ee4a9fd7c9a3d75f90f1689dbd4944bd6fd32117dacec5f93",
    "ViewHelper.js": "3572685243e0e532c09bb7498d5802459ddabf2d8ef41450f4013e78faba1ddf",
    "CSS2DRenderer.js": "dc5f4c5075a3a330b7e679da943343dd86a0f2d745422194b5287e48d7204197",
}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def is_native(path):
    if not path.is_file():
        return False
    with path.open("rb") as stream:
        size = stream.read(4)
    return size[:2] == b"MZ" or size in {
        b"\x7fELF", b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf",
        b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe",
        b"\xca\xfe\xba\xbf"
    }


def texts(directory):
    if not directory.is_dir():
        return []
    return sorted(f for f in directory.iterdir() if f.is_file() and NOTICE.match(f.name))


def app_inventory(release):
    for app in sorted(release.glob("lib/*/ebin/*.app")):
        raw = app.read_text(encoding="utf-8")
        name = re.search(r"\{application,\s*'?([A-Za-z0-9_]+)'?", raw)
        version = re.search(r'\{vsn,\s*"([^"]+)"\}', raw)
        if not name or not version or name[1] != app.stem or not NAME.fullmatch(version[1]):
            raise ValueError("Unrecognised release application metadata")
        yield name[1], version[1], app.parent.parent


def main(args):
    issues = []
    entries = []
    files_to_copy = []
    runtime = json.loads(args.runtime.read_text())

    def add(group, name, version, license_id, files, *, external=False):
        if not (NAME.fullmatch(name) and NAME.fullmatch(version)):
            raise ValueError("Invalid component name or version")
        identity = f"{group}/{name}-{version}"
        if not license_id or (not files and not external):
            issues.append(f"Missing license declaration or text: {identity}")
        notices = []
        for index, path in enumerate(files, 1):
            if not path.is_file() or path.stat().st_size <= 0:
                issues.append(f"Missing notice file {index}: {identity}")
                continue
            target = f"{identity}/{index:02d}-{path.name}"
            notices.append({"file": target, "sha256": digest(path)})
            files_to_copy.append((path, target))
        entries.append({"group": group, "name": name, "version": version, "license": license_id,
                        "external": external, "notices": notices})

    for missing in runtime.get("unresolved", []):
        issues.append(f"Platform review: {missing}")
    if runtime.get("target") not in {"macos-arm64", "linux-x86_64", "windows-x86_64"}:
        issues.append("Platform review: recognized target is required")

    versions = {}
    assets = None
    locks = {app: (package, version) for app, package, version in
             MIX_LOCK.findall((SOURCE / "mix.lock").read_text())}
    for app, version, path in app_inventory(args.release):
        if app in versions:
            issues.append(f"Duplicate staged application: {app}")
        versions[app] = version
        if app == "chronos":
            assets = path / "priv/static/vendor"
            add("product", app, version, "MIT", [SOURCE / "LICENSE"])
        elif app in OTP or app in ELIXIR:
            entries.append({"group": "otp_application" if app in OTP else "elixir_application",
                            "name": app, "version": version, "notice_family": "Otp" if app in OTP else "Elixir"})
        elif app in locks:
            package, locked = locks[app]
            if locked != version:
                issues.append(f"Maintained Mix lock mismatch: {app}: staged {version}, lock {locked}")
                continue
            dep = args.deps / package
            meta_path = dep / "hex_metadata.config"
            meta = meta_path.read_text() if meta_path.is_file() else ""
            licenses = re.search(r'\{<<"licenses">>,\s*\[(.*?)\]', meta, re.S)
            found = re.search(r'\{<<"version">>,\s*<<"([^"]+)">>\}', meta)
            if not found or found[1] != locked:
                issues.append(f"Missing or mismatched Hex metadata: {app} {version}")
            declared = ", ".join(re.findall(r'<<"([^"]+)">>', licenses[1])) if licenses else ""
            files = texts(dep) + texts(SOURCE / "docs/notices" / f"{package}-{version}")
            if package == "castore":
                cert = path / "priv/cacerts.pem"
                if not cert.is_file() or digest(cert) != "c71612d7a5bf1c975b45d3f432384a7e5c1abfadb1c755dbd752fcabe01c39c4":
                    issues.append("CAStore certificate bytes changed: review the Mozilla bundle notice")
                declared += "; certificate data MPL-2.0"
            add("hex", package, version, declared, files)
        else:
            issues.append(f"Unresolved staged application: {app} {version}")

    if assets is None:
        issues.append("Chronos application/static assets not staged")
    else:
        javascript = {f.name for f in assets.glob("*.js")}
        if javascript != set(STATIC):
            issues.append("Vendored JavaScript inventory changed: review notice provenance")
        for name, expected in STATIC.items():
            path = assets / name
            if not path.is_file() or digest(path) != expected:
                issues.append(f"Vendored bytes changed or are missing: {name}")
        add("javascript", "Apache-ECharts", "5.6.0", "Apache-2.0; embedded d3 terms",
            [assets / "ECHARTS-LICENSE.txt"] + texts(SOURCE / "docs/notices/echarts-5.6.0"))
        add("javascript", "zrender", "5.6.1", "BSD-3-Clause",
            texts(SOURCE / "docs/notices/zrender-5.6.1"))
        add("javascript", "three.js", "0.185.0", "MIT", [assets / "THREE-LICENSE.txt"])

    cargo_lock = SOURCE / "native/chronos_dsp/Cargo.lock"
    for package in tomllib.loads(cargo_lock.read_text())["package"]:
        name, version = package["name"], package["version"]
        if "source" not in package:
            continue
        crate = args.cargo_src / f"{name}-{version}"
        manifest = crate / "Cargo.toml"
        if not manifest.is_file():
            issues.append(f"Missing locked crate source: {name} {version}")
            continue
        meta = tomllib.loads(manifest.read_text())["package"]
        if (meta.get("name"), meta.get("version")) != (name, version):
            issues.append(f"Mismatched Cargo metadata: {name} {version}")
        files = texts(crate) + texts(SOURCE / "docs/notices" / f"{name}-{version}")
        add("cargo_lock", name, version, meta.get("license"), files)

    erts, product = (args.release / "releases/start_erl.data").read_text().split()
    if versions.get("chronos") != product or runtime.get("erts") != erts:
        issues.append("Product or ERTS runtime metadata does not match staged release")
    if not (args.release / f"erts-{erts}/bin").is_dir():
        issues.append("Bundled ERTS binaries are missing")
    rows = runtime.get("components", [])
    if not {"Erlang-OTP", "Elixir", "Rust-runtime", "OpenSSL"} <= {r["name"] for r in rows}:
        issues.append("Missing OTP/Elixir/Rust/OpenSSL platform declarations")
    if next((r["version"] for r in rows if r["name"] == "Elixir"), None) != versions.get("elixir"):
        issues.append("Elixir notices do not match staged release")
    for row in rows:
        add("platform", row["name"], row["version"], row["license"],
            [args.runtime.parent / f for f in row.get("notices", [])],
            external=row.get("external", False))
    binary_root = (args.bundle_root or args.release).resolve()
    if not args.release.resolve().is_relative_to(binary_root):
        raise ValueError("The staged release must be within its bundle root")
    binaries = [
        {"path": path.relative_to(binary_root).as_posix(), "sha256": digest(path)}
        for path in sorted(binary_root.rglob("*")) if is_native(path)
    ]
    report = {
        "schema": 1, "status": "blocked" if issues else "collected",
        "target": runtime.get("target"), "mix_lock_sha256": digest(SOURCE / "mix.lock"),
        "cargo_lock_sha256": digest(cargo_lock), "erts": erts, "product_version": product,
        "components": entries, "native_paths": binaries, "unresolved": issues
    }
    args.output.mkdir(parents=True, exist_ok=False)
    for source, relative in files_to_copy:
        output = args.output / relative
        output.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, output)
    (args.output / "inventory.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"status": report["status"], "components": len(entries), "unresolved": issues}))
    return 2 if issues else 0


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--release", type=Path, required=True)
    cli.add_argument("--bundle-root", type=Path, help="outer app bundle, when distinct from the release root")
    cli.add_argument("--deps", type=Path, required=True, help="maintained Hex dependency source directory")
    cli.add_argument("--cargo-src", type=Path, required=True, help="specific Cargo registry source directory")
    cli.add_argument("--runtime", type=Path, required=True, help="builder-inspected platform inventory JSON")
    cli.add_argument("--output", type=Path, required=True, help="new directory for notice texts and inventory.json")
    raise SystemExit(main(cli.parse_args()))
