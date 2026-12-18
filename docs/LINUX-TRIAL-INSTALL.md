# Unsigned Linux x86-64 install trial

This is a **local test utility**, not a published or signed installer, a
network updater, or a supported OS declaration. Use only archives you
built or obtained through a trusted internal channel. An expected SHA-256
from that channel detects changed bytes; it does not authenticate a signer.
The trial is independent of the Linux container deployment.

## Requirements

- Non-root Linux x86-64 user; Python 3.11 or later and standard shell
  utilities. No system Erlang, Elixir, Rust, Docker or compiler is needed
  to install or run a compatible bundle. The release includes ERTS and the
  native Rust library, not a Python interpreter.
- A compatible distribution and system libraries, not just the architecture.
  The tested Debian 13.7 VM used glibc 2.41 and host libcrypto.so.3,
  libz.so.1, libtinfo.so.6, libstdc++.so.6, libgcc_s.so.1 and libm.so.6.
  This specific OTP bundle requests GLIBC_2.38 and does not work on stock
  Debian 12/glibc 2.36. Verify ELF loader resolution for other candidates.
- The graphical launcher uses the system browser opener (xdg-open on Linux).
  No browser is required for the staged native check or for headless replay.
  Quit a running studio before changing the installed version.

The default program directory is `~/.local/opt/chronos-linux-trial`. Studio
data is separate: `${XDG_DATA_HOME:-$HOME/.local/share}/chronos-dsp`, unless
the launcher has an explicit private data directory. Use that same data
directory with either installed version. Never store projects inside the
program directory. The tool won't use a shared, unowned or symlinked
program directory.

## Build and use

From the source checkout, with the pinned toolchains and dependencies
configured, build the production Mix release on the target architecture:

```sh
MIX_ENV=prod mix release --overwrite
bin/chronos-linux-trial bundle _build/prod/rel/chronos chronos-linux-trial-1.tar.gz \
  --id trial-1 --source "$(git rev-parse HEAD)"
```

The build command needs the repository and developer tools; the commands
below need only the copied installer helper, the archive and its
trusted expected hash. With the hash from your builder, run:

```sh
./chronos-linux-trial install chronos-linux-trial-1.tar.gz --sha256 "$EXPECTED_SHA256"
release=$(./chronos-linux-trial release-path)
"$release/bin/chronos-studio"
"$release/bin/chronos-run" open-field-wall.chronos.json --variant concrete-wall --range 7:17
```

Archive files are checked against their manifest and staged under the
program directory; the bundled private launcher must complete its native
DSP/loopback check before one atomic activation record selects the new
release. The check uses temporary data, not your scene folder. The program
does not launch the new release or a real browser during installation.
Activation does not stop or migrate an already-running studio.

To stage an update, repeat `install` with the new archive ID and its own
trusted expected hash. Use `status` to see the selected and preceding
release IDs, and `rollback` to select the preceding version after its
integrity and native launch check. Older versions are retained locally
until `uninstall`; that command removes managed versions and preserves
the user data folder. It does not change settings or install OS services,
desktop entries, update agents or globally registered commands.

## Evidence and remaining limits

On a separate Debian 13.7 x86-64 VM, the trial installed real 3.2.0 and a
distinct synthetic 3.2.0-trial.2 release as a non-root UID 1000. Both used
the same private-launcher checkpoint and native renderer. Only loopback
was present in the network namespace. The test exercised the actual
installed launcher using a recording browser-opener stub, authenticated
native readiness, and the packaged headless wall replay. It created a
real named synthetic scene through the private Studio API and reopened it
after upgrading and rolling back. All 2,816 ordered binary32 I/Q pairs
still matched the independent wall replay, and the scene and private
launch key remained byte-identical after uninstall. A bad expected
digest failed before activation. An internally checksummed candidate with
an intentionally broken NIF failed the staging probe without replacing
the selected release or touching user data.

### Clean command-line consumer

The exact `7b7417091fda885320f862085ea0a56a1fe8e979` Linux archive
(SHA-256 `b106a1aa870cb8412a8e1d58d7efa36d359edd4bf4bb1e091fd59f1a80945669`)
installed and uninstalled in a fresh digest-pinned Debian 13.8 x86-64
filesystem (`python:3.13-slim-trixie`, manifest
`sha256:e123d49d13f666b842ae2b925bf30703910481c67c89edc0a6b42e09d2b2168d`).
The consumer ran as UID/GID 1000 without capabilities, developer
toolchains, a browser, or a Docker daemon. The namespace had only
loopback. This is a clean user/filesystem test on the VM's kernel, not
a second physical computer or a signed installer.

The packaged native runner replayed both wall cases in all four
formats. All 2,816 complex pairs matched the golden binary32 digest and
both stored tick-7 blocks were exact. It refused a request before the
saved tick, an unknown format, unsupported schema 999, replacing the
input file as output, and a nonexistent output directory; no refusal
changed existing files or wrote output to stdout. The configured sweep
returned 130 on actual SIGTERM, preserved the previous destination and
three valid rows, then resumed to 32 results identical to an uninterrupted
run. Release checks for the notice-bearing derivative are recorded in
[the distribution inventory](DISTRIBUTION-NOTICES.md).

### Notice-bearing successor

Exact product `930ecccfed65140392a1151674c73a4c5c06211e` was tested from
the final notice-bearing archive (SHA-256
`1f906ca63ec1834124b39192b71160d448a9a89ef7d3079d9c573c7935cd1378`).
The same pinned Debian 13.8 x86-64 filesystem ran with loopback only, a
fresh home, UID/GID 1000, no effective capabilities, no browser, and no
developer toolchains. The prior tested archive installed first. A real
upgrade selected the new release, which passed private native
readiness and verified all installed notices and ELF hashes. A later
staged candidate with a damaged native library was rejected before
activation. Rollback and program-only uninstall kept the synthetic
project and private launch state byte-for-byte.

A separate **One Wall Lab** companion preserved only the public
fixture and participant instructions. Its relative packaged CLI
command generated all four formats for both cases without a browser,
source checkout or network. The 2,816 ordered binary32 complex samples
matched the existing SHA-256
`b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d`.
The earlier archives remained unchanged. See
[the final notice inventory](DISTRIBUTION-NOTICES.md#exact-mac-and-linux-successors).
No default-browser, signed or physical-device claim follows from these
namespaced runs.

### Virtual desktop handoff

An unsigned installation from product source
`930ecccfed65140392a1151674c73a4c5c06211e` was launched on a Debian 13.7
x86-64 VM in a disposable Xvfb/twm session. Only loopback was available. The
test registered Firefox ESR 153.5.1 as that disposable user's HTTP handler,
with no override of Chronos's browser opener. A test-only desktop entry
launched the installed `chronos-studio`; the package does not ship or
register this entry. The packaged launcher called stock `xdg-open`, which
used GIO and the user's private association. Without a scripted navigation,
Firefox opened the private Studio and its authenticated readiness check
reported required and loaded native DSP. Unauthenticated readiness was
refused.

A second launch opened another tab in the same Firefox process and reused
the original Studio listener. After shutdown released the listener, a new
launch started a fresh local worker and reauthorized the existing Firefox.
The saved synthetic scene reopened, and the scene and local launch identity
remained byte-identical after uninstall. No system browser association or
owner's browser profile changed. This is evidence for the named virtual
graphical setup only, not stock desktop defaults, a physical laptop, a
shipped menu entry, or a signed installer.

### Linux package after the keyboard-focus fix

The unsigned x64 package built offline on Debian 13.7 from
[exact product source `5ac5f5b`](https://github.com/leelanshkharbanda/Chronos-DSP/commit/5ac5f5b4261900adae5906c6a3b337990a0ae1a7)
has SHA-256 `1e6f15c28dfbc985d612c17d35f042731999c40ec8a0b700871d2922b87ec9b6`.
The installed notice inventory
(`456aa552ece3a2f82f0c0e677683ea3a60f885afa51af2fa6d9082937939b615`)
accounted for 66 components, 103 verified texts, and 24 native binaries,
with no unresolved entries. The native server served the focus-fix
`app.js` byte for byte with the source and installed copy (SHA-256
`3f94955d88651dd4c5b1bb46bf1723e101ea27827003b3fb1dbcec00d46767ad`).

A fresh digest-pinned Debian 13.8 x86-64 consumer (OCI manifest
`sha256:e123d49d13f666b842ae2b925bf30703910481c67c89edc0a6b42e09d2b2168d`)
ran as UID/GID 1000 with no effective capabilities, developer tools,
browser, or network beyond loopback. It installed the previous
notice-bearing `930ecc` package, upgraded to `5ac5f5b` at the same app
version, and reopened the synthetic saved scene through authenticated
native Studio. An archive with valid checksums but a broken NIF was
rejected before activation. Rollback and uninstall preserved the scene
and launch identity byte for byte.

The unchanged One Wall Lab companion ran with the relocated packaged
runner. Its two cases yielded eight files (JSON, metrics CSV, I/Q CSV,
and Markdown per case), and all 2,816 native binary32 I/Q pairs matched
the golden SHA-256
`b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d`,
with zero component difference at the saved tick. The virtual XDG/Firefox
handoff above was tested on `930ecc`; it was not repeated for this
archive. This is an unsigned local package test, not a stock browser
setup, physical-device qualification, or minimum-OS claim.

The source-only lifecycle script `scripts/test_linux_trial_install.py`
consumes those two real trial archives and the public wall fixture; run it
as a non-root user in a loopback-only network namespace. The virtual browser
handoff above is a separate test. This script does not qualify minimum
glibc/OS support, power loss during activation, a fresh physical machine,
signature verification, or migration across different future data schemas.
That release gate still requires signing, target qualification and a review
of open dependency advisories.
