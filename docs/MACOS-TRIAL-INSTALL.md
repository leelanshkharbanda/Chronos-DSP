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
data migration across versions or interruption during replacement. For two
real local builds, use `--upgrade '/path/to/Updated Chronos Studio.app'`.
Build the second app with a distinct `CHRONOS_TRIAL_BUILD` and source
revision; the test will verify both, rather than editing bundle metadata.

## Recorded local evidence

Apple silicon macOS **27.2.1 (26B131)** developer host, exact toolchains
above, standard user, disposable home:

- First candidate: `db5651610140e39df00e197502662bc643f1c7d2`, build 1.
  Maintained Studio candidate: `cc7e40b808fa66013eff9043c5709ec742ca8961`,
  build 2, based on `91afd62a4c20b302bfb44b4e36f0bb1b65182315`.
- Full bundle audit: 23 Mach-O entries for the maintained bundle. The AppKit
  launcher and BEAM are arm64 executables; the DSP is an arm64 dylib with
  `@loader_path/chronos_dsp.so` as its ID; OTP crypto is an arm64 Mach-O
  bundle loading only system `libSystem.B.dylib`. No external machine
  library, RPATH, or embedded dyld environment entry was needed.
  Both bundles' OTP crypto binary SHA-256 was
  `fce6b0ba88e48e6072aed7497a45c3270434751d4aa4e6869f0db52ac9c1942d`.
- Independent relocated asset test matched the served files byte for byte.
  Both apps completed native startup, actual loopback HTTP authentication,
  busy-port/second-launch checks and shutdown using a recording opener.
  An external route probe was denied by the test profile.
- The first app imported an actual project into its private project store.
  Build 2 opened and exported the same project after the staged replacement.
  A missing-NIF candidate failed before activation. Rollback to build 1 and
  program-only removal left the private project and launch key byte for byte
  unchanged. JSON export equality was checked after decoding, independent
  of object key order.
- Each app's bundled CLI produced all four formats for each wall case and
  the same **2,816 native I/Q pairs** in the documented binary32 order:
  `b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d`.
  Each saved tick 7 block had zero component error. A separate run of the
  maintained CLI under a policy denying all networking matched the hash.

The launcher metadata, native DSP and crypto declare macOS 15.0, and the
EEF BEAM declares 14.0. These are binary declarations, **not** tested
minimum OS support. No Finder GUI handoff, normal browser callback,
Developer ID signing, notarization or Gatekeeper approval was performed.
For offline first launch on an unrelated Mac, use an
[Apple Developer ID-signed, notarized build with a stapled ticket][apple],
then test a quarantined download, offline launch, approved upgrade and
rollback without development tools, and normal Quit on that clean target.
This developer-host proof does not qualify Intel Macs, Windows or Linux.

### Earlier local product artifact (build 3)

Trial build 3 used exact product source
`7b7417091fda885320f862085ea0a56a1fe8e979`. Its frozen manifest lists
1,680 files totaling 45,921,560 bytes; the manifest SHA-256 is
`a0b5ac9752d7aef2d8f17691e8ba37f7ab5c570a93c047e148e514180970f2e5`.
It identifies the local artifact, not a signed update.

A fresh release directory contained only the pinned OTP and Elixir
applications. The staged app booted from a new path on the same Apple
silicon Mac and reported ERTS 16.2, Elixir 1.19.5, OpenSSL 3.5.10, and
a loaded Rust NIF. All 23 Mach-O objects passed the bundle audit.
The license collector copied 95 notices for 60 component records and
hashed the 23 native objects, with no unresolved entries. Its inventory
SHA-256 is
`239815cd8843b6da1d798e2b0286d3692aa9ed7b687d41078d27f601d8e13831`.

The previous actual app (build 2) installed in a disposable user
directory, imported a project, upgraded to build 3, rejected a candidate
missing the NIF, then rolled back to build 2. Each valid build reopened
the same project. Removing just the program kept all private project and
launch-key bytes unchanged. The loopback-only test checked authenticated
native readiness and every served static asset. Each build replayed both
wall cases in all four CLI formats; build 3 also matched the same 2,816
pair digest with all networking denied. These are still local trial
results, not a signed installer, normal Finder/browser handoff, or clean
target qualification.

### Successor with CSV safeguards and the screen-reader repair

Local trial build 4 used exact product source
`930ecccfed65140392a1151674c73a4c5c06211e`. Its frozen detached bundle
manifest lists 1,681 files and 45,922,032 bytes. Manifest SHA-256:
`25eb9e90ee11a1fb20e61e42921e69a43f7cf8033bc4c215871dab5cd181e66f`.
Build 3 remained unchanged and matched its prior manifest file by file.

The app reused the verified static OpenSSL 3.5.10 runtime. All 23
Mach-O dependency checks passed. Strict code-signature verification
passed for the 22 runtime Mach-O objects; the AppKit launcher's existing
linker-generated ad hoc code signature passed a code-only check. The
outer app has no sealed resources or Developer ID and was not signed
for distribution. The notice collector independently found 60 component
records, 95 notices and 23 native hashes, with the same inventory hash
as build 3 and no unresolved entries.

Under a loopback-only policy, the actual app served the neutral polite
live region and byte-identical CSV serializer. The served module kept a
negative measurement numeric and protected formula-like text. The
separate Linux Orca speech test covered the same product code; this
local Mac HTTP check is not a VoiceOver result.

A genuine staged build 3 to build 4 upgrade and rollback preserved
project and launch-key bytes. A broken native candidate was blocked.
The final relocated app passed native readiness with fresh private
data. Both packaged CLIs reproduced the 2,816-pair wall digest; build 4
also passed with all networking denied. The separate **One Wall Lab**
participant companion includes only public data and instructions.
Both the direct relative CLI command and its eight-file runner passed
offline against the exact tracked fixture. The packaged support utility
also passed under all-network deny: preview wrote nothing; an explicit
report used mode 0600 and refused to replace an existing file; update
verification refused a candidate with no pinned trust key. No Finder
handoff or clean-machine signing gate is implied.

For macOS desktop launches, Cowboy reads and writes static files in
chunks rather than using `sendfile`: the test's Seatbelt profile denied
that syscall even after granting the loopback TCP connection. Otherwise
HTML loaded but the packaged JavaScript and stylesheets arrived empty.
The public deployment server settings are unchanged.

### Successor with visible keyboard comparison focus

Unsigned local Apple silicon trial build 5 uses exact product source
`5ac5f5b4261900adae5906c6a3b337990a0ae1a7`. It was staged separately from
builds 3 and 4. Both earlier apps and the build 4 participant kit still
match their original manifests.

The standard .app builder reused the verified pinned build 4 runtime
and incorporated the exact new `priv/static/app.js`. The final app was
byte-identical to build 4 except for that asset and its two trial
metadata files. The packaged app served JavaScript SHA-256
`3f94955d88651dd4c5b1bb46bf1723e101ea27827003b3fb1dbcec00d46767ad`.

| Receipt | Value |
| --- | --- |
| Bundle file count and logical bytes | 1,681 files, 45,922,676 bytes |
| Detached bundle manifest SHA-256 | `be71be6feff1f6dcfa20ceca85629199840da136d30955c07cd86439bc316fee` |
| Notice inventory SHA-256 | `239815cd8843b6da1d798e2b0286d3692aa9ed7b687d41078d27f601d8e13831` |
| Native wall replay, 2,816 binary32 I/Q pairs | `b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d` |

The fresh inventory found 60 components, 95 notice texts, and 23 native
hashes without unresolved entries. All 23 arm64 Mach-O load audits passed.
The bundled OTP 28.3.1 / ERTS 16.2 and Elixir 1.19.5 boot reported static
OpenSSL 3.5.10 and passed its SHA-256 known-answer check. The staged
build 4 to build 5 upgrade and rollback preserved private project and
launch-key bytes, and a candidate missing its native DSP library was
rejected. The app at the final path passed native readiness with
disposable data.

Pinned Mac Chromium 159.0.8154.6 completed 27 private checks with no page
errors. In a 690 × 418 CSS-pixel viewport, the keyboard comparison heading
and return control were unobscured in both themes. Pinned and active
frame returns also passed. The wide comparison preserved scroll and the
3D camera. This is distinct from the [real Firefox 200% zoom
check](RELEASE-GATES.md#studio-comparison-focus-at-real-firefox-zoom) on
Linux using the same JavaScript.

The adjacent **One Wall Lab** contains only the public participant
worksheet, fixture, instructions, and relative replay command. The
actual `./replay.sh` in that folder ran with all networking denied and
produced eight exports and the matching native wall digest without a
source checkout. Test outputs were kept out of the participant folder.

No new signing step or Applications install occurred. The outer app is
not sealed for distribution or notarized. Normal Finder and default
browser handoff, a separate physical Mac, and independent human
qualification are still untested.

### Successor with keyboard world editing and sweep power comparison

Local Apple silicon trial build 6 is a fresh native release of
`c8f688747e1817116beceb90bc8a7ebcf972e3e4` with OTP 28.3.1 / ERTS 16.2,
Elixir 1.19.5 and Rust 1.89.0. The staged app's `--check` confirmed native
DSP readiness over loopback in a disposable home.

| Receipt | Value |
| --- | --- |
| Bundle | 1,682 files, 45,990,258 bytes |
| Detached bundle manifest SHA-256 | `d37441a67eda82f5e64462d34f90745d0751c68c95f14a527e7d2c9df3bc5ad5` |
| Notice inventory SHA-256 | `07810bbfb4f98babf960d39c097a2f2c5453fdd18efc13d53bf556811e468115` |
| Native wall replay, 2,816 binary32 I/Q pairs | `b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d` |

The 23 arm64 Mach-O dependency checks and bundled OpenSSL 3.5.10
known-answer check passed. The inventory found 60 components and 95
notice texts with nothing unresolved. The launcher's linker-generated
ad hoc signature passed code-only inspection. The app is not signed for
distribution or notarized; its detached hash supplies integrity only.

Loopback Chromium 159 verified the exact served bytes of `app.js`,
`app.css` and `local_sweeps.css`. At 690 × 418 CSS pixels in both themes,
Compare focus stayed visible and waveform-to-Step focus advanced tick 7
to 8. Both named-transmitter power levels appeared in the native sweep
plot, and raw and summary exports matched the native results.

The staged upgrade and rollback preserved the synthetic project. A
candidate missing the native DSP library was rejected before activation.
The public One Wall Lab produced eight exports and the matching digest
with all networking denied. Earlier apps and kits were unchanged.
This does not establish Finder or default-browser handoff, a separate
physical Mac, distribution, or independent human acceptance.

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
[apple]: https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution
