# Windows x64 crypto provenance and release gate

**Do not distribute the stock Windows trial package.** A maintainer may use
the contents of the official OTP Windows ZIP only in a disposable test
environment to qualify the launcher and lifecycle. The dependency finding
below is independent of whether those functional checks pass.

## Verified on 18 December 2026

The [official Erlang/OTP 28.3.1 release](https://github.com/erlang/otp/releases/tag/OTP-28.3.1)
Windows x64 ZIP (`otp_win64_28.3.1.zip`) matched SHA-256
`dc01617f3b076aeab6e64eb2738ec82399f7716957337b6c8317aa5f74e18df4`.
Its `releases/28/OTP_VERSION` says `28.3.1`.

The archive member `lib/crypto-5.8/priv/lib/crypto.dll` is an x64 PE32+
image with SHA-256
`71f6bf0560075b4c04c66d3b41cedaa8ff5c1378c2927624f70a96957ce8637e`.
Its strings include `OpenSSL 3.1.0 14 Mar 2023`; its PE import table lists
Windows system and Universal CRT DLLs plus `VCRUNTIME140.dll`, with no
external OpenSSL DLL. The sibling `lib/crypto-5.8/priv/lib/crypto_callback.dll`
has SHA-256 `30496a40a6d7cea4f4a2cdd5cade09b5c7ca82fe86ad0dae107a8552e3cb0b3b`
in the same stock archive. Its separate optional `otp_test_engine.dll` has
SHA-256 `03cdb4c23de437b614365580308e5bea6c1d53738264acd937681a234da015d5`. The evidence
suggests that the old OpenSSL is
statically embedded, not an external DLL the launcher can swap. It is archive evidence,
not a runtime result from installed `crypto:info_lib/0`, nor a finding of
exploitability. [OpenSSL's roadmap](https://openssl-library.org/roadmap/)
records 3.1 as out of support since 14 March 2025. Its
[download page](https://openssl-library.org/source/) lists 3.5.10 as the
maintained 3.5 LTS patch on the date of this check.

The first [standard hosted Windows x64 run](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50315625904)
actually passed Windows PowerShell 5.1, x64 PE builds of the .NET launch
and storage helpers, ZIP rejection cases, a fresh ordinary account's
private ACLs, and real NTFS file identity/replacement. It later stopped
at the pinned build prerequisites before qualifying the complete package.
The [second hosted run](https://github.com/leelanshkharbanda/Chronos-DSP/actions/runs/50317421630)
also verified the published OTP, Elixir, Hex and Rebar hashes plus the
extracted tool layout. It reached Visual Studio and then failed in the
app-local Microsoft CRT staging check. Its standard runner used Visual
Studio 2026; the original verifier assumed the Visual Studio 2022 VC143
redist folder. These are not clean Windows 11 device trials or evidence of
a browser handoff, signed installer, or redistribution compliance.

## Maintained trial candidate, not yet built on Windows

1. Preserve the exact OTP 28.3.1 x64 ERTS and installed crypto application
   interface. Verify the [upstream OTP source archive](https://github.com/erlang/otp/releases/download/OTP-28.3.1/otp_src_28.3.1.tar.gz)
   against SHA-256 `faf7293df4aaf13ae297508597d3f758353b952dcc99dd88483993cd0548ea12`.
   Verify the [official OpenSSL 3.5.10 source](https://github.com/openssl/openssl/releases/tag/openssl-3.5.10)
   against SHA-256 `809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03`.
   No unsigned binary from an unrelated provider substitutes for either.
2. Build OpenSSL from the official source for x64 MSVC and the matching
   app-local VC runtime. Prefer the static library, with only the providers
   the application needs. OTP 28.3 adds OpenSSL 3.5 build support, but the
   [OTP crypto release notes](https://www.erlang.org/docs/28/apps/crypto/notes.html)
   put the Windows *static linking fix* in crypto 5.8.1, after this stock
   package's crypto 5.8. For unchanged OTP 28.3.1, use the small reviewed
   [upstream build-only correction](https://github.com/erlang/otp/pull/10732)
   (merged at `445f9b3e566f67e58419a256a0b66149c337c4bc`) selecting
   `libcrypto_static.lib` and `libssl_static.lib` in both configure sources.
   Pin the exact applied diff separately. OTP expects the `/MD`
   `lib/VC/x64/MD` layout. Use the normal OpenSSL VC-WIN64A build's static
   library outputs; do not use `no-shared` for this variant, because the
   [OpenSSL Windows target](https://github.com/openssl/openssl/blob/openssl-3.5.10/Configurations/10-main.conf)
   then selects a different CRT/linker archive convention. Copy no OpenSSL
   provider/shared-library binaries to the package. Do not silently change
   OTP patch, compiler target or crypto API to get a green result.
3. Try rebuilding the matching `crypto.dll` **and**
   `crypto_callback.dll` in a disposable copy of the OTP source tree,
   against the release's x64 NIF headers and verified OpenSSL libraries.
   The OTP Windows [crypto Makefile](https://github.com/erlang/otp/blob/OTP-28.3.1/lib/crypto/c_src/Makefile.in)
   and [NIF source](https://github.com/erlang/otp/blob/OTP-28.3.1/lib/crypto/c_src/crypto.c)
   retain the callback DLL load on Windows even when OpenSSL is linked
   statically. Rebuilding the matching pair avoids relying on the old
   callback binary; the [Windows NIF header](https://github.com/erlang/otp/blob/OTP-28.3.1/erts/emulator/beam/erl_nif.h)
   binds callbacks through the BEAM's native table. Start from the
   [upstream Windows build guide](https://github.com/erlang/otp/blob/OTP-28.3.1/HOWTO/INSTALL-WIN32.md)
   and the existing Mac crypto-only isolation pattern, not a whole new OTP
   bootstrap unless the standalone build cannot be established. The precise
   configure/Makefile recipe still needs an actual Windows run. Require
   x64 PE, current app-local Microsoft-signed CRT only in addition to system
   DLLs, no unexpected provider or host DLL load, no private build paths,
   and no stale copy of the old library in the resulting package. Confirm
   that excluding the optional test engine does not affect startup or the
   required crypto checks.
4. On the resulting installed runtime, assert that `crypto:info_lib/0`
   reports the pinned 3.5.10 OpenSSL, check SHA-256 and HMAC against known
   vectors, and exercise the private loopback launcher and the native 2,816
   sample replay, bad update, rollback and uninstall. Do not treat the
   correct embedded string alone as proof. Keep actual CRT versions and
   signer validation, the source manifest and Third-Party Notices separately.
   A successful hosted trial would still need offline, clean Windows 11
   and normal browser checks plus the approved signing/release process.

Do not upgrade an existing package in place or upload this experiment. Use a
separately reviewed verification-only change on the existing standard free
runner only if its preinstalled MSVC and build prerequisites can execute the
crypto-only experiment within the job limit. No enabling new host features,
switching runner classes, installing unsigned dependencies, or weakening
crypto to make the test pass. Otherwise keep this gate open and reproduce on
a dedicated clean Windows build machine.
