# Apple silicon macOS app trial

This is a local builder procedure for [desktop packaging][desktop] and
[private updates][updates]. It creates a Finder-style application bundle,
not a signed or notarized product. Do not distribute it or bypass Gatekeeper.
No installer, updater, system service or browser runtime is registered.

## Verified build inputs

Use a fresh isolated builder checkout, Command Line Tools, and the versions
in `.tool-versions`. Fetch only from the publisher and check SHA-256 before
extracting or running anything. These are the Apple silicon trial inputs:

| Input | Publisher | SHA-256 |
| --- | --- | --- |
| OTP 28.3.1 arm64, ERTS 16.2 | [EEF release][eef], [build manifest][manifest] | `6331eec49b05813f2dd19cc0c14cb8bfd899e6cc836b7a92a01c6273165f8370` |
| OTP 28.3.1 source | [Erlang source release][otp] | `faf7293df4aaf13ae297508597d3f758353b952dcc99dd88483993cd0548ea12` |
| Elixir 1.19.5 (OTP 28) | [Elixir release][elixir], [build manifest][hex] | `ca481510feb6dabc875bba43e44b25c7abafa53bd7a103639851b7aeace8a022` |
| OpenSSL 3.5.10 source | [OpenSSL LTS downloads and checksum][openssl] | `809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03` |
| Rust 1.89.0 arm64 compiler | [Rust dist][rust], `rustc-1.89.0-aarch64-apple-darwin.tar.xz.sha256` | `6d2cf6164bef00ff3d2c37ca0a0658ffb7c9c3178882a72d78e35abeba888860` |
| Rust 1.89.0 arm64 std | [Rust dist][rust], `rust-std-1.89.0-aarch64-apple-darwin.tar.xz.sha256` | `1f729f8ba21725618ab894f14cc38f01470f1d15ea76a81fac2da63291bed75c` |
| Cargo 1.89.0 arm64 | [Rust dist][rust], `cargo-1.89.0-aarch64-apple-darwin.tar.xz.sha256` | `545517d16ac76789aa6ce801cbc3eeecc9acaf43f3ccb63148c3577f2bb4b8d3` |

The unmodified EEF build is not the trial payload: it statically embeds
OpenSSL 3.1.6, an [out-of-support branch][lifecycle]. A dynamic dependency
scan cannot catch that. The trial retains the verified EEF 28.3.1 BEAM,
standard apps and headers (OTP commit
`70bf388b6c1a46ae740bcee18f99e7da318433d5`). It replaces the binary for
the same release's `crypto-5.8` with one built from OTP's exact source and
statically linked to 3.5.10. It does not rewrite Mach-O load commands or
bundle Homebrew files. The optional OTP test engine, not used by Chronos,
is omitted. OpenSSL is built without dynamically loaded providers and
engines, host config autoload and the legacy provider. This is not a
FIPS build. Upgrading the bundled static crypto requires rebuilding the
binary, not updating a system library.

With these verified inputs unpacked under a disposable directory, use
`scripts/macos/rebuild-otp-crypto` as the builder reference:

```sh
scripts/macos/rebuild-otp-crypto "$TRIAL/otp" "$TRIAL/otp_src_28.3.1" "$TRIAL/openssl-3.5.10"
export PATH="$TRIAL/elixir/bin:$TRIAL/otp/bin:$TRIAL/rust/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export MACOSX_DEPLOYMENT_TARGET=15.0
MIX_ENV=prod mix release --overwrite
bin/build-macos-trial _build/prod/rel/chronos '/path/to/Chronos Studio.app' \
    "$TRIAL/otp_src_28.3.1" "$TRIAL/openssl-3.5.10" "$TRIAL/elixir"
```

Commit tracked source changes before building, and build a fresh Mix release
from that revision rather than reusing an output with superseded crypto. The app builder rejects the unmodified
embedded OpenSSL by checking the loaded version and a known SHA-256 vector,
then checks both the release and the finished .app. The bundle includes
Chronos, OTP (including its upstream `LICENSES`), OpenSSL and Elixir
license files. Complete Runtime Mix/Cargo and vendored browser notices,
dependency advisories and an independent review are release gates, not
implied by this trial.

## Test without installing developer tools for the consumer

The builder uses Command Line Tools and the trial verifier uses Python
3; the packed app and CLI do not. Do not copy the trial into the real
Applications folder. It can be staged under a temporary home for
qualification. The normal bundle entry is
`Contents/MacOS/ChronosStudio`; from Finder it opens the private Studio in
the default browser, with Quit in the app menu. In the trial the normal
browser has not been opened. The CLI entry point is
`Contents/Resources/chronos/bin/chronos-run`. Finder's program files and
`~/Library/Application Support/Chronos DSP` are separate.

```sh
bin/verify-macos-release --audit '/path/to/Chronos Studio.app'
bin/verify-macos-release --smoke '/path/to/Chronos Studio.app'
python3 scripts/test_macos_trial_app.py '/path/to/Chronos Studio.app'
```

The lifecycle test is not an installer. It uses a fresh fake home, a
throwaway Applications directory, a recording browser stub and a
loopback-only Seatbelt profile. It runs the AppKit bundle executable's
noninteractive native check, imports a real project through the private
Studio endpoint and runs the standalone wall CLI. A second bundle with a
different bundle build number but identical application code exercises a
staged replacement. A missing NIF must stop activation. The old bundle
must reopen the same project after rollback. Removing only the bundles
must leave the private project and launch key intact. This does not test
data migration across versions or interruption during replacement.

For macOS desktop launches, Cowboy reads and writes static files in
chunks rather than using `sendfile`: the test's Seatbelt profile denied
that syscall even after granting the loopback TCP connection. Otherwise
HTML loaded but the packaged JavaScript and stylesheets arrived empty.
The public deployment server settings are unchanged.

[desktop]: https://github.com/leelanshkharbanda/Chronos-DSP/issues/107
[updates]: https://github.com/leelanshkharbanda/Chronos-DSP/issues/118
[eef]: https://github.com/erlef/otp_builds/releases/tag/OTP-28.3.1
[manifest]: https://raw.githubusercontent.com/erlef/otp_builds/refs/heads/main/builds/aarch64-apple-darwin.csv
[otp]: https://github.com/erlang/otp/releases/tag/OTP-28.3.1
[elixir]: https://github.com/elixir-lang/elixir/releases/tag/v1.19.5
[hex]: https://builds.hex.pm/builds/elixir/builds.txt
[openssl]: https://openssl-library.org/source/
[lifecycle]: https://www.openssl-library.org/roadmap/
[rust]: https://static.rust-lang.org/dist/
