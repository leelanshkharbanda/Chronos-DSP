#!/usr/bin/env python3
"""Apply only upstream OTP #10732's static-library selection to OTP 28.3.1."""

import argparse
import hashlib
from pathlib import Path


PINS = {
    "configure": (2,
                  "e8db63ee00fb3f92ad2d7d860331e625207b5afd123bff5ef6616940f84cbbdd",
                  "c2b0ef707aa4cb1be1bdde10c71c7ba12ae905935f7c9d207cdf18ecf499d15f"),
    "configure.ac": (1,
                     "365733e9e1ccb1131becf35f90bddb3d10f7ec0987f7f66e3b0a2dc047090e92",
                     "9b9db9d219af9aa145c560628ff145c960357ea2785caefd8d61f3eac8da16df"),
}
BEFORE = (b"                        static_crypto_lib_name=libcrypto\n"
          b'                        static_ssl_lib_name="libssl"\n')
AFTER = (b"                        static_crypto_lib_name=libcrypto_static\n"
         b'                        static_ssl_lib_name="libssl_static"\n')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_input(path, limit):
    if not path.is_file() or path.resolve(strict=True) != path or path.stat().st_size > limit:
        raise ValueError(f"Unexpected source entry: {path.name}.")
    return path.read_bytes()


def apply(root):
    crypto = root / "lib/crypto"
    if read_input(root / "OTP_VERSION", 32).strip() != b"28.3.1":
        raise ValueError("Expected the verified OTP 28.3.1 source archive.")
    changes = {}
    for name, (count, original, patched) in PINS.items():
        path = crypto / name
        content = read_input(path, 1024 * 1024)
        if sha(content) != original or content.count(BEFORE) != count:
            raise ValueError(f"Incorrect or already patched lib/crypto/{name}.")
        answer = content.replace(BEFORE, AFTER)
        if sha(answer) != patched:
            raise ValueError(f"Unexpected patch output for lib/crypto/{name}.")
        changes[path] = answer

    for path, answer in changes.items():
        path.write_bytes(answer)
        print(f"SHA256 {sha(answer)}  lib/crypto/{path.name}")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("otp_source", type=lambda arg: Path(arg).resolve(strict=True),
                     help="new disposable extraction of the independently checked source archive")
    args = cli.parse_args()
    try:
        apply(args.otp_source)
    except (OSError, ValueError) as error:
        cli.exit(1, f"BLOCKED: {error}\n")


if __name__ == "__main__":
    main()
