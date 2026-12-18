# Desktop packaging trial

This is a builder and qualification procedure for
[the desktop installation decision](https://github.com/leelanshkharbanda/Chronos-DSP/issues/107).
The release workflow still publishes Linux containers, not desktop builds.
For local, unsigned app and install evidence, see the
[Apple silicon trial](MACOS-TRIAL-INSTALL.md) and the
[Linux x86-64 trial](LINUX-TRIAL-INSTALL.md).

## macOS builder checks

On an Apple silicon builder, install the project's pinned toolchains and use
the normal local dependency setup. Run from the source checkout for the same
revision as the staged release:

```sh
MIX_ENV=prod mix release --overwrite
bin/verify-macos-release --audit _build/prod/rel/chronos
bin/verify-macos-release --smoke _build/prod/rel/chronos
```

Run both checks independently. Record the build revision, OTP, Elixir, Rust,
macOS version and architecture beside each exit status. The audit uses Apple's
developer tools `otool` and `lipo`. Those tools must not be a prerequisite
for a shipped desktop app.

- `--audit` checks for bundled ERTS, the Rust DSP and studio assets. It checks
  every tracked studio asset byte for byte against the source checkout,
  then requires the Phoenix and LiveView browser entry files. It checks
  the arm64 executable and native library kinds, and checks Mach-O loads
  against canonical system locations and bundle-relative `@loader_path`
  imports. A bundled target must be a Mach-O dylib in its arm64 slice,
  regardless of extension. This includes a framework's actual binary at a
  non-symlinked path. Both modes reject incomplete scans, unreadable files
  and symlinks before inspecting or copying a release. Audit rejects
  unresolved imports, including `@rpath` and `@executable_path`. The system
  path check does not prove dyld cache membership, runtime loading,
  signatures, minimum supported macOS, or installability.
- `--smoke` relocates the release to a temporary path with spaces, clears the
  inherited environment and sets a system-only `PATH`. It calls the bundled
  executable, computes a one-path sample with required Rust DSP, runs the
  studio on an OS-assigned loopback port with Erlang distribution off, checks
  the real listener and compares the served HTML asset files with the
  staged copies, including all JavaScript and CSS. It verifies graceful
  shutdown. The test uses scratch data, a temporary secret and no browser.
  A host-installed dylib can still satisfy an absolute load even with no
  package manager on `PATH`. Treat this as a developer-host smoke only.

Run `scripts/test_macos_release_verifier.sh` as a normal user on a macOS
builder to exercise missing modules, changed bytes, symlinks and an
unreadable subtree. This test uses synthetic release files.

### Initial evidence

The later [Apple silicon app trial](MACOS-TRIAL-INSTALL.md) records the
pinned, statically linked crypto build and cross-build local rollback.

| Target | Evidence | What remains |
| --- | --- | --- |
| Apple silicon macOS | A Homebrew OTP 29.0.2 / Elixir 1.20.1 / Rust 1.89.0 build on macOS 27.2.1 passed the relocated smoke. The 23-binary audit failed on two OTP loads. | Repeat with the supported toolchain and establish the minimum OS, developer-free launch, clean install, signed upgrade and rollback. The unpacked developer-host CLI completed the native wall trial with networking denied. |
| Windows x64 | The initial trial generated Unix launch scripts only. Later [Windows x64 launcher and installer sources](WINDOWS-TRIAL-INSTALL.md) exist; this trial did not execute a Windows native release. | Build ERTS, the NIF and a Windows launcher on x64, audit DLL dependencies and qualify on a clean Windows target. |
| Linux x64 | A pinned source-built release at `45dc2a2` passed native, relocated, offline replay and loopback startup on a Debian 13.7 x86-64 VM (glibc 2.41). All 25 ELF entries resolved on that host. | Choose a supported minimum OS and glibc, qualify the real launcher and signed installer, then verify clean-user install, upgrade, and rollback. |

### Second-host native replay

The Linux VM used OTP 28.3.1 / ERTS 16.2, Elixir 1.19.5 and Rust
1.89.0. The unpacked unsigned archive ran from a fresh path with spaces
and a system-only `PATH`. Its network namespace had only loopback:
local TCP worked, non-loopback TCP was unreachable, and the browserless
runner needed no server. A separate runtime probe returned `nif_loaded`
with the NIF required, served the root and four staged assets, listened
only at `127.0.0.1`, and stopped on SIGTERM.

The Mac arm64 and Linux x64 native exports matched **all 2,816 complex
samples** bit for bit. The SHA-256 of 22,528 bytes was
`b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d`.
Order: `baseline` then `concrete-wall`, receiver `rx1`, ticks 7–17,
ascending sample index, real then imaginary, each IEEE-754 binary32 little
endian packed from unrounded JSON. Both original stored tick-7 blocks had
zero maximum component error. The Linux runner's four formats agreed,
and packaged SIGINT and SIGTERM both returned 130 without replacing the
previous export. The pinned Linux suite passed 941 tests, 46 properties and
8 Rust tests. Dependency compiler and advisory warnings remain visible.

This specific Linux bundle requires a `GLIBC_2.38` symbol and host
`libcrypto.so.3`, plus the standard glibc loader and supporting libraries.
It is not usable on stock Debian 12's glibc 2.36 and does not establish a
minimum supported Linux baseline. One VM does not qualify a second physical
laptop, signed installer, desktop browser handoff or Windows.

The two failing imports on this Mac are `crypto.so` and
`otp_test_engine.so` loading Homebrew's
`/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib`. The Chronos Rust library
has no non-system load in this build. Its embedded build-time dylib ID is not
a load. The packaged BEAM binary declares macOS 26.0 as its minimum; the
evidence above does not establish support even on all 26.x versions.

Copying OpenSSL into a trial folder and changing an OTP crypto load to
`@loader_path/libcrypto.3.dylib` invalidated the existing arm64 code signature.
Do not distribute that copy. For the next candidate, link a redistributable
OpenSSL into OTP at build time, or link a bundled dylib with a relative
install name before signing. [OTP documents static crypto linking](https://www.erlang.org/docs/28/system/secure_coding.html)
with `--disable-dynamic-ssl-lib`. Verify the selected OTP patch, crypto
restart behavior, library versions and third-party notices. Keep final
signing and notarization separate from these checks.

## Clean-target qualification

On a clean Apple silicon Mac, Windows x64 machine and Linux x64 machine, use
only the installer, default browser and stock OS tools. Do not install Erlang,
Elixir, Rust, Docker or a browser runtime to make the test pass. Record which
developer tools and runtimes were absent, installer checksum, OS version and
CPU architecture. With the network disconnected (keep loopback available),
install or open the staged build and:

1. Launch from the normal OS entry point. Confirm the intended browser opens,
   private access works, only loopback listens and Erlang distribution is off.
2. Run the wall comparison with the native engine. Check its readiness and
   compare both exported cases with a headless replay. Record the project
   revision, settings, values, units and tolerances.
3. Start a second launcher instance. Check it does not create a competing
   session. Occupy its preferred port before a separate launch. Check it
   uses another port or gives an actionable error without using the
   unrelated listener.
4. Quit, confirm the process and listener are gone, then relaunch offline.
   Confirm user data is still present. Capture the safe failure message for
   a missing or incompatible native library.
5. Test a signed upgrade and rollback with a saved project, then confirm
   uninstall retains data unless the owner explicitly removes it.

Keep evidence per target. Do not count a developer-host smoke, a container
test, a cross-build, or successful file recognition as a clean native run.
