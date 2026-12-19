# Windows OTP crypto-only rebuild trial

This is a **verification-only build trial**, not an install procedure, a
signed package or permission to distribute. The
existing standard hosted verification ran its protected driver at
`4bf3ca8`, `7a2b62e` and `ab49ccd` without changing workflow triggers or
permissions.
A functioning stock debug branch, if reached, is not a pass for the
maintained OpenSSL rebuild. The [stock Windows trial](WINDOWS-TRIAL-INSTALL.md)
remains blocked for distribution. Do not replace a system OTP installation
or a previously approved package.

## Observed hosted result

[Run 50322358118](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50322358118)
(`4bf3ca8`) completed with failure. The maintained path stopped
before fetching or building source because the VM lacked the required
MSYS2 GNU `make`. The separate, deliberately failing stock diagnostic
confirmed the Windows PowerShell 5.1/C# x64 and NTFS/ZIP checks, the
official runtime-input hashes, signed VC145 dependencies, pinned native
OTP/Elixir/Rust startup, and locked native Cargo tests. It failed at
`mix deps.get --only prod --check-locked` before compiling the app.
It did not produce a staged package, run private native DSP or exercise
an installed lifecycle. No artifacts were uploaded. Do not infer a
specific cause for the Mix failure from the named stage alone.

[Run 50329278180](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50329278180)
at `7a2b62e667e1976c30842487ccc04251eba7eacb` failed after 17m20s of
Windows job time with no uploaded artifacts. The standard-user host gate
passed PowerShell 5.1, x64 C# PE, ZIP cases, and the ordinary ACL/NTFS
checks. The isolated optional private support-storage trial was blocked
without identifying a narrower phase. The protected early tool check
built the pinned Hex 2.8.0 from official source, loaded `Hex.State`, ran
native Rebar 3.25.1 on OTP 28.3.1, and resolved production dependencies
with the exact unchanged lock.

The maintained branch reached x64 VS2026/VC145 selection, then stopped
before source transfer. It did not report which remaining preflight
check failed. The single stock diagnostic passed signed VC145 CRTs,
pinned native inputs, locked native Cargo tests, and exact locked
production dependency resolution. It stopped at the named
`mix tokens.check` stage; the job never passed the production
compilation or package gates, and no staged native DSP or installed
lifecycle ran. Stock OTP is not approved for distribution.

A separate check on pinned Mac OTP 28.3.1 and Elixir 1.19.5 found that the
then-current production `mix tokens.check` alias loaded `config/runtime.exs`
and failed
with “environment variable SECRET_KEY_BASE is missing” in an isolated
environment before the token generator runs. The same generator passed
on canonical sources with pinned `elixir`, compiled locked Jason, and
no server configuration. The hosted Windows failure identified only
the token-check stage; the Mac result does not establish its cause.

### Run 6: stock stage assembled; native check failed

[Run 50336301736](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50336301736)
at `ab49ccdcc60f023d519a3cc1af284dd8d7e8a94e` failed and published no
artifacts. Native PowerShell 5.1, x64, NTFS, pinned tools, signed Microsoft
CRTs and the locked dependency and Cargo checks passed. The stock path
passed the production token check, compiled the app and Rustler NIF, and
assembled the release with its CRTs and launcher. The staged `--check`
stopped at the reported **native DSP and listener startup** boundary, before
native I/Q replay or installation. This does not identify whether the
library, listener or another startup check failed.

The controller could not identify one fixed maintained-worker failure phase
before source retrieval.
The separate standard-user private support writer had no verified
completion marker. There is no verified Windows package or supported
installer; do not distribute the stock trial.

### Windows runs 7 to 9

[Run 7](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50457292272)
(`3cbb3557fced77d72dfcb0f60e8838a78f34d45a`) stopped before native
verification: Windows PowerShell 5.1 rejected the receipt hashtable.
[Commit `a6f097e`](https://github.com/leelanshkharbanda/Chronos-DSP/commit/a6f097eaf826644b949e8bb91db4474c292423cf) fixed that syntax.

[Run 8](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50457556104)
(`f820962d98677a661edf338d7321b47163d842c2`) assembled the stock diagnostic
stage after the pinned tools, locked Mix and Cargo checks, tokens, native
compilation, signed CRT and x64 launcher checks. Its staged check stopped at
`studio check desktop private state` before I/Q replay or installation.
The controller could not identify one maintained-worker failure phase,
and the separate private support writer had no verified completion.

[Run 9](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50459705938)
(`bebc6a7544687e243bf37e139c6ff1d334cd7c3d`, 17m20s) passed the mandatory
Host fixture, including protected current-user file creation and reopen.
The assembled stock stage reported `studio check port occupied`. That
receipt can mean an unverified peer or a socket error other than connection
refused; actual port occupancy and root cause were not established. The
controller confirmed the maintained worker entered its script, but could
not identify one failure phase before source transfer. The private support controller finished
its bounded wait but could not read the exit status. All three runs failed
without uploaded artifacts. No native I/Q replay, install or signing was
verified, and the stock diagnostic remains nonredistributable.

### Windows runs 10 to 12

[Run 10](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50461849075)
(`128d7d8a1ac7fe9d46613e5c387f162c673fa5c6`) observed `timeout/refused`
in the released-port OTP probe. The storage controller obtained an exit
status, but the shared-fixture verification failed. The stock staged
check again reported `studio check port occupied`; no package resulted.

[Run 11](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50464257067)
(`12b205f2a2c282dd938834a594e52cc207f75680`) passed the separate
standard-user NTFS helper checks: exact private bytes, protected ACL,
existing-file preservation and shared-folder refusal. The then-required
released-port probe saw `timeout/timeout`, so app staging did not start.

[Run 12](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50465409323)
(`8abfa0b40708747c8fe4e4682bfc25e0397191f5`) repeated the helper pass and
recorded `timeout/timeout` as an observation. The maintained protected-input
fixture failed before source transfer. Stock app/Rustler compilation, ERTS
assembly, signed CRTs and launcher staging passed. The staged self-test
failed without a more specific receipt; no bind, native I/Q replay or
installed lifecycle was verified. All three runs failed with zero
artifacts. Installed support save remains disabled and stock OTP is
not approved for distribution.

Windows qualification is deferred. [Commit `6db627c`](https://github.com/leelanshkharbanda/Chronos-DSP/commit/6db627c5d474402a165de7f1ce6e20b66cf70f0c) removed automatic runs on pushes; future manual dispatch requires registering the workflow on the default branch.

## Keep the headers, ERTS and Erlang modules on one pin

Verify the public archives before extracting them into a new disposable
path without spaces. Do not use the image's preinstalled OpenSSL.

| Exact release input | SHA-256 |
| --- | --- |
| [OTP 28.3.1 Windows x64 ZIP][otp], `otp_win64_28.3.1.zip` | `dc01617f3b076aeab6e64eb2738ec82399f7716957337b6c8317aa5f74e18df4` |
| [OTP 28.3.1 source][otp], `otp_src_28.3.1.tar.gz` | `faf7293df4aaf13ae297508597d3f758353b952dcc99dd88483993cd0548ea12` |
| [OpenSSL 3.5.10 LTS source][openssl], `openssl-3.5.10.tar.gz` | `809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03` |

The pinned OTP source already detects OpenSSL 3.5's Windows layout.
It checks for static files with the `_static.lib` suffix but selects
names without that suffix. Apply only the two name changes from
[OTP #10732][fix] to the two matching blocks in the generated
`configure` and one in `configure.ac`. The Python backport script
checks the exact input and output bytes of both files before writing
either. No crypto C source, Erlang module, package version or emulator
changes. The post-edit SHA-256 values are:

- `lib/crypto/configure`:
  `c2b0ef707aa4cb1be1bdde10c71c7ba12ae905935f7c9d207cdf18ecf499d15f`.
- `lib/crypto/configure.ac`:
  `9b9db9d219af9aa145c560628ff145c960357ea2785caefd8d61f3eac8da16df`.

The original Windows OTP make rules produce both `crypto.dll` and
`crypto_callback.dll`: even with OpenSSL statically linked, the former
loads the sibling callback DLL. It exports `nif_init`, which receives
the callback table declared in the pinned Windows `erl_nif.h`. It
does not require a BEAM import library. Keep the matching callback DLL
and its `get_crypto_callbacks` and `nif_init` exports. Omit the
stale optional `otp_test_engine.dll`; no version claim for that DLL is
needed. Do not
replace just one of the two live DLLs or build against different OTP
headers.

## Preflight, then build the libraries only

On the already approved standard Windows runner image, preflight the
active x64 Visual Studio 2026 developer environment
(`vcvars64.bat`), Windows SDK, `cl.exe`, `link.exe`, `dumpbin.exe`,
`nmake.exe`, native Perl and NASM. The
[image inventory][image] for `windows-2025-vs2026` image
`20261213.340.1` lists VS Enterprise 2026 (with v143 available), Perl
and MSYS2. It does not establish the selected CRT family, NASM, native
Perl module compatibility, GNU Make, or usable wrappers. The hosted
image's [package plan][toolset] adds neither MSYS nor MinGW packages.
The helper checks the existing MSYS Bash, runtime, public verification
tools and exact keyring release before fetching a build tool. OTP's
[`otp_build env_msys64`][env] uses its MSVC/MSYS wrappers when the x64
developer command environment is already initialized.

If a required preinstalled dependency of the helper is absent, stop.
Do not enable WSL or install a distro; the documented full
[upstream Windows bootstrap][win] uses WSL. Do not use MinGW-produced
archives in the MSVC attempt or swap to a different runner. Keep the
experiment to one reviewed job with a 15-minute crypto build budget;
the estimate (not a measurement) is 3–10 minutes with inputs already
present, mostly for OpenSSL. If it exceeds the budget or requires
building ERTS, stop and report the exact failed prerequisite.

In the x64 developer environment, from the verified OpenSSL source
tree, use its [official VC procedure][vc]:

```text
perl Configure VC-WIN64A no-module no-engine no-legacy no-autoload-config no-tests no-docs no-makedepend --prefix=C:/chronos-crypto-unused --openssldir=C:/chronos-crypto-unused
nmake /nologo build_libs
```

Do **not** pass `no-shared` here. In this exact OpenSSL
[configuration][crt], `no-shared` changes the compile flags from
`/MD` to `/MT /Zl`. Normal VC mode emits both import libraries
and `_static.lib` archives built with `/MD`. Copy only the generated
headers and `libcrypto_static.lib` / `libssl_static.lib` into a private
builder prefix: `include/openssl` and `lib/VC/x64/MD`, respectively.
Do not run the installer, copy an import library, or put any OpenSSL DLL
on the experiment's runtime PATH. Verify both static archives using
`dumpbin /directives` and the compile flags; don't suppress a CRT
mismatch. This OpenSSL avoids external provider modules, legacy engines
and host config autoload. It is not a FIPS build.

In the existing MSYS2 shell inheriting the same VC developer environment,
the proposed native C-only build is:

```sh
# OTP_SOURCE, CRYPTO_PREFIX and CHRONOS_SOURCE are absolute MSYS paths.
# GNU_MAKE is the verified make.exe from the isolated tool directory.
# Use native Python on the disposable, checksum-verified OTP extraction.
python "$CHRONOS_SOURCE/windows/Apply-OtpCryptoStaticBackport.py" "$OTP_SOURCE"
cd "$OTP_SOURCE"
export ERL_TOP="$PWD" SHELL=/usr/bin/bash
setup=$(./otp_build env_msys64) && eval "$setup" || exit 1
test "$OVERRIDE_TARGET" = win32 && test "$CONFIG_SUBTYPE" = win64 || exit 1
export MAKE="$GNU_MAKE"
./otp_build configure --without-wx --without-javac --without-odbc \
  --with-ssl="$CRYPTO_PREFIX" --disable-dynamic-ssl-lib --disable-otp-test-engine
rules=lib/crypto/c_src/win32/Makefile
grep -qx 'SSL_CRYPTO_LIBNAME = libcrypto_static' "$rules" || exit 1
grep -qx 'SSL_SSL_LIBNAME = libssl_static' "$rules" || exit 1
grep -qx 'DISABLE_OTP_TEST_ENGINE = yes' "$rules" || exit 1
"$GNU_MAKE" -j2 -C lib/crypto/c_src TARGET=win32 TYPE=opt opt
```

Do not run `otp_build boot`, `release` or `installer_win32` on a
subset failure. The likely early failure points are MSYS path conversion
around the VC executable, configure-cache selection, or generated ERTS
headers. Confirm the Windows NIF headers selected by the compiler match
the ZIP's `erts-16.2/include` (including `erl_int_sizes_config.h` and
`erl_nif_api_funcs.h`). If building the pair needs a different ABI,
a different OTP patch or a full bootstrap, keep the existing block and
return to an explicitly reviewed native build plan.

## Protected hosted harness

After initializing its active VS2026 x64 environment and verifying the
matching app-local CRT, the existing protected build driver may invoke
`windows/Build-MaintainedOtpCrypto.ps1`. Pass `-OtpRoot`,
`-OtpSourceArchive`, `-OpenSslSourceArchive`, `-WorkRoot`,
`-OutputRoot` and `-VcRedist`. Run `-PreflightOnly` first (using a
separate empty work child), before downloading the two additional
source archives. The caller only fetches the pinned OTP and OpenSSL
sources. Its supervised builder fetches one prerequisite:
the [official MSYS2 GNU Make archive][make] (514,683 bytes, SHA-256
`af0bdba17f06fe037f0194069adaa31a8fe45f1a11381501896aea1fae37bd5d`)
and [detached signature][makesig] (566 bytes, SHA-256
`7f53c96aeb1a29d9917e2b00e9f709fbdc5b0458e6535e88b1fed69365191265`).
The signer is MSYS2's packager key
`5F944B027F7FE2091985AA2EFA11531AA0AA7F57`, certified by three [MSYS2
master keys][keyring]. Verify it with the preinstalled public keyring
release 20261203 in a private GnuPG home. Do not update the live keyring.

Stream-extract only the verified x64 make.exe member. Its SHA-256 is
`91b7e155590d59db22e5eb0a3ffeec6350149f70f9ed2c242d133e584eb72fee`.
It imports only Windows kernel32 and the image's MSYS2 runtime and
locale libraries. The helper checks the PE imports, then tests the
executable under cmd.exe and the same MSYS Bash, including a recursive
recipe. The OTP wrapper selects this exact file and compares ABI
headers byte for byte through the preinstalled native Python. It does
not require MSYS cmp. Do not run package scripts, install packages, add
DLL copies to the tool folder, or ship Make with the app.

Public bytes, the detached signature and all three master-key
certifications were checked independently. The contained prerequisite
and native build still await execution on the approved Windows job. An
image with different installed keyring bytes fails preflight; do not
substitute key material or install another keyring.

After hashes are checked again, the supervised worker has at most 15
minutes including compile, binary audits and runtime proof. A deadline
kills the worker's process tree. It does not write to the stock OTP tree.
Only a complete native proof moves the rebuilt copy into the new
`OutputRoot`; it leaves a private QA receipt there with hashes. The
approved driver is responsible for removing its scratch paths.

## Reject on any disagreement before staging

1. Require exactly the two x64 PE32+ DLLs under
   `lib/crypto/priv/lib/win32`. Inspect `dumpbin /headers /imports
   /exports` for both. Compare exports against the stock exact pair;
   require `nif_init` and `get_crypto_callbacks`, respectively.
   Fail on an external libcrypto/libssl/provider import, POSIX runtime
   DLL, unexpected CRT import, old OpenSSL bytes, or personal path.
   Confirm that all runtime DLLs resolve to stock Windows or the reviewed
   Microsoft-signed x64 app-local CRT. Do not use the builder PATH as
   proof of clean dependency resolution.
2. Only after inspection, stage both DLLs as a unit in a **fresh**
   disposable copy of the exact pinned OTP layout. Remove only that
   copy's optional old test engine. Verify no stale crypto/test engine
   binaries remain. Preserve OTP source, patch and output hashes, and
   the OpenSSL license and tooling receipt.
3. The harness compiles `windows/otp_crypto_probe.erl` with staged
   OTP and runs it twice in fresh Erlang processes with system-only
   PATH, isolated temp/home, no distribution and no inherited Erlang
   or OpenSSL options. It verifies public SHA-256, HMAC and Ed25519
   vectors, altered-message rejection and RNG availability. No keys
   are requested or read.
4. Before testing the lifecycle, independently call
   `windows/Test-PackagedOtpCrypto.ps1` with the actual unpacked Mix
   release, the rebuilt OTP root and a new private probe directory.
   It checks the bundled OTP objects against the QA receipt and boots
   the packaged `erts-16.2/bin/erl.exe` using its own
   `start_clean.boot` and `RELEASE_LIB`. A Mix release need not ship
   `escript.exe` or `releases/28/OTP_VERSION`; the stock OTP proof and
   staged binary hashes establish the patch instead.
5. A maintainer still needs Windows-native private launch, wall replay
   and rollback evidence, exact dependency notices, unrelated clean
   laptop and signed installer verification. A working smoke test or
   embedded version string is not enough to remove the distribution
   block. The local recipe does not edit workflow configuration, sign, publish or upload.
   Hosted execution uses only the separately approved verification event.

The backport was locally verified against the exact archived source
files, including repeat application and a modified input rejection.
The Windows probe compiled and rejected the macOS platform. Its public
crypto vectors also passed against the independently rebuilt macOS
3.5.10 runtime. None of those checks built or ran a Windows DLL.

[otp]: https://github.com/erlang/otp/releases/tag/OTP-28.3.1
[openssl]: https://github.com/openssl/openssl/releases/tag/openssl-3.5.10
[fix]: https://github.com/erlang/otp/pull/10732
[image]: https://github.com/actions/runner-images/blob/win25-vs2026/20261213.340/images/windows/Windows2025-VS2026-Readme.md
[env]: https://github.com/erlang/otp/blob/OTP-28.3.1/otp_build
[toolset]: https://github.com/actions/runner-images/blob/win25-vs2026/20261213.340/images/windows/toolsets/toolset-2025-vs2026.json
[make]: https://packages.msys2.org/packages/make
[makesig]: https://repo.msys2.org/msys/x86_64/make-4.4.1-3-x86_64.pkg.tar.zst.sig
[keyring]: https://github.com/msys2/MSYS2-keyring/tree/20261203
[win]: https://github.com/erlang/otp/blob/OTP-28.3.1/HOWTO/INSTALL-WIN32.md
[vc]: https://github.com/openssl/openssl/blob/openssl-3.5.10/NOTES-WINDOWS.md
[crt]: https://github.com/openssl/openssl/blob/openssl-3.5.10/Configurations/10-main.conf
