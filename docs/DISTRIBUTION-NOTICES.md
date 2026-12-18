# Collect distribution notices from the staged release

Collect notices **before** creating archive hashes or signing. The
[collector](../scripts/collect_release_notices.py) is a maintainer tool
(Python 3.11+), not an end-user dependency. It reads the package and
already-resolved local dependency sources. It does not fetch dependencies,
modify the stage, or approve release rights. A `blocked` result is an
unresolved packaging gate. Do not publish the partial output.

## Evidence and responsibilities

| Component | Source for the version and notice |
| --- | --- |
| Chronos | Staged `.app` version and repository [MIT license](../LICENSE). |
| Shipped Mix/Hex applications | Staged `.app` inventory, exact version in maintained `mix.lock`, corresponding local Hex metadata and upstream license and notice files. Includes bundled Phoenix/LiveView browser JS; they are not separate CDN downloads. |
| CAStore 1.0.17 | Exact Hex PEM plus [curated application and Mozilla data terms](notices/castore-1.0.17/NOTICE). Do not infer that the Hex package's Apache declaration also covers Mozilla certificate data. |
| Rust NIF | Exact [Cargo lock](../native/chronos_dsp/Cargo.lock), local crate metadata and notice files. Collect the locked graph conservatively, including build/macros and the platform-alternative crates; that does not mean each is separately shipped as a binary. Rust's bundled runtime attribution is separate. |
| Erlang/OTP, ERTS, Elixir | Identify the actual release-native ERTS version, OTP runtime and each `.app` version. Use exact upstream OTP license and supplemental `LICENSES`, and the license shipped by that Elixir build. |
| Rust runtime / compiler builtins | Exact Rust toolchain's `COPYRIGHT-library.html`, `COPYRIGHT.html` and referenced `licenses/` texts. |
| OpenSSL and platform runtime | Read the actual bundled crypto implementation and loader audit, not a system command on another PATH. Include exact version and notice for bundled or statically linked code. Record system DLLs/shared libraries as external only if the package does not copy them. Additional redistributed binaries require their own version, origin and notices. |
| Apache ECharts 5.6.0 / embedded zrender 5.6.1 | The staged ECharts bytes match the published 5.6.0 npm distribution. Its build advertises zrender 5.6.1. Preserve the [ECharts v5.6.0 notice](https://github.com/apache/echarts/blob/5.6.0/NOTICE), d3 attribution/license and [zrender 5.6.1 license](https://github.com/ecomfe/zrender/blob/5.6.1/LICENSE), not just the Apache text. |
| three.js 0.185.0 | The six-file WebGL bundle/provenance is recorded in [vendored JS](../priv/static/vendor/README.md). Keep that tree's MIT notice including its copyright line. |
| Playwright/Chromium, compilers, Mix | QA/build tools are not included in the staged runtime by default. Do not present their site-wide notices as notices for shipped binaries. If a builder actually redistributes one, inventory it as an added component. |

CAStore and the Rustler distributions omit some full texts. The curated
directory preserves original terms using the exact upstream references.
Rustler Mix 0.37.1 is from [its release tag](https://github.com/rusterlium/rustler/tree/rustler-0.37.1);
the Rust crate 0.37.0 and codegen crate 0.37.3 texts are from the source
revisions in their Cargo registry VCS metadata
([`e3b48ce`](https://github.com/rusterlium/rustler/tree/e3b48ce4f8811830130003e64317dcdce9d3f59a),
[`49de29b`](https://github.com/rusterlium/rustler/tree/49de29b3a40c9b8b65178bdbfd7ea590df618bce)).
Keep license and copyright text unchanged when collecting it.

## Run the gate

Create a local JSON input for the exact staged package. The platform owner
supplies `target` (`macos-arm64`, `linux-x86_64`, or `windows-x86_64`),
`erts`, `components` and `unresolved`. Each component has `name`, `version`,
`license` and a `notices` path list; paths resolve relative to the input.
Required names are `Erlang-OTP`, `Elixir`, `Rust-runtime` and `OpenSSL`.
Add all other shipped runtime components. Use `external: true` only for a
documented non-bundled prerequisite. Record unknown versions, unclear
redistribution rights, unaudited binaries and missing texts in `unresolved`;
any entry stops the gate. The inventory records the actual native paths and
hashes for comparison to the platform audit.

Example of the input shape for the tested Mac composition (map your source
paths to the exact files, including supplemental OTP and Rust texts):

```json
{
  "target": "macos-arm64",
  "erts": "16.2",
  "components": [
    {"name":"Erlang-OTP","version":"28.3.1","license":"Apache-2.0 and OTP component terms","notices":["otp/LICENSE.txt","otp/LICENSES/other-notices..."]},
    {"name":"Elixir","version":"1.19.5","license":"Apache-2.0","notices":["elixir/LICENSE"]},
    {"name":"Rust-runtime","version":"1.89.0","license":"Upstream runtime aggregate notices","notices":["rust/COPYRIGHT-library.html","rust/licenses/other-notices..."]},
    {"name":"OpenSSL","version":"3.5.10","license":"Apache-2.0; static OTP crypto linkage","notices":["openssl/LICENSE.txt"]}
  ],
  "unresolved": []
}
```

The strings ending in `...` are placeholders. Replace them with the exact
list of files. Use the OCI/OS-specific dependency audit to verify the map.

```sh
python3 scripts/collect_release_notices.py \
  --release '/path/to/staged/release' \
  --deps '/path/to/exact/Hex/deps' \
  --cargo-src '/path/to/exact/Cargo/registry/src/registry-id' \
  --runtime '/path/to/local-runtime-inventory.json' \
  --output '/path/to/new/third-party-notices'
```

For macOS, add `--bundle-root '/path/to/Chronos Studio.app'` when
`--release` points to the nested release. This captures the outer first-party
launcher as well as the Erlang and native files in the bundle.

The output includes a checksum for every copied notice. Check that it says
`collected`, that the native manifest matches the platform's audit, and that
the names and versions match what you intend to distribute. Then stage this
notice directory alongside the shipped release, rerun the final archive
integrity check and sign only through the approved release workflow. Do not
add notices to a previously signed payload.

## What was checked

On the exact maintained macOS package `cc7e40b`, the collector verified the
actual bundled app versions against Mix lock SHA-256
`148663994077e49ed66bee90f351a81fe5bf1bdb12428a546863beff1981ba26`
and Cargo lock SHA-256
`376e820637b55c0d3e260c2f393200bbcedde6c896163f31f05b4a4c0216647f`.
The package reports ERTS 16.2, Elixir 1.19.5 and OpenSSL 3.5.10. The OTP
28.3.1 / statically linked OpenSSL composition and system-only Mach-O
dependencies are independently described in its [installer trial](MACOS-TRIAL-INSTALL.md).
This collection produced 60 component records and 95 verified notice files.
The older unsigned rollback payload had eight Mix lock mismatches, including
Cowboy 2.14.2 and LiveView 0.20.17; the maintained gate rejected it. Keep any
old recovery package's own notices with its own lock. Do not redistribute the
older package under the new manifest.

### Debian x86-64, maintained installed trial

The collector passed against the exact fresh installed unsigned Linux
trial, source `7b7417091fda885320f862085ea0a56a1fe8e979`, archive SHA-256
`b106a1aa870cb8412a8e1d58d7efa36d359edd4bf4bb1e091fd59f1a80945669`.
It verified **66 component records, 103 notice files and 24 x86-64 ELF
objects**, with no unresolved notices or imports on Debian 13.7. The Mix
and Cargo lock digests match the maintained values above. The previous
cross-copied trial directory was correctly rejected for extra AppleDouble
files with JavaScript extensions; the fresh installed trial contains only
the six expected vendored JavaScript assets.

| Evidence | Receipt |
| --- | --- |
| Notice inventory SHA-256 | `6bef827baae16bfe0f1df3fa1348fb97fa76e8b0ac2a1e4121e894ea0c205467` |
| Independent ELF dependency and digest inventory SHA-256 | `ef789b2c77b5d28328c47e2f9f02e6e587d75af95c1ca6ac9f974f80ca2584b4` |
| Host-library resolution fingerprints SHA-256 | `1e6f380b46e4dfa95d181cc3a8060e108f47dabf6c64fc2cb675f7e01b375b1d` |

The release bundles OTP 28.3.1 / ERTS 16.2, Elixir 1.19.5 and a native DSP
library built with Rust 1.89.0. The 24 ELF objects are 16 files under
`erts-16.2/bin/`, the ASN.1 NIF, the Chronos Rust NIF, three OTP
`crypto-5.8/priv/lib/` files (including the shipped optional test engine),
and three `runtime_tools-2.3/priv/lib/` files. The cached OTP runtime
archive lacked source notice texts. The collection used the exact
[OTP 28.3.1 source license](https://github.com/erlang/otp/blob/OTP-28.3.1/LICENSE.txt)
and the 12 matching tagged supplemental notices. Elixir and Rust notices
came from the exact cached toolchains.

The checked ELF dependencies resolved to **host** libraries. The host
families were glibc/loader/libm (glibc 2.41), OpenSSL, GCC support
(`libgcc_s` SONAME 1), GNU C++ (`libstdc++` file suffix 6.0.33), ncurses
(`libtinfo` 6.5), zlib (1.3.1) and zstd (1.5.7). Suffixes are observed
library filenames, not Debian package revisions. The collector retained
the locally installed Debian notice for each as external. Two OTP crypto
objects contain system-search runpaths. Re-run the loader check on every
target used for qualification; the largest observed GLIBC symbol
requirement in this package was 2.38, which is not a certified minimum OS.

A separate non-root loopback-only clean boot from the installed release
queried OTP `:crypto.info_lib()` and checked the actual process mappings.
It loaded **OpenSSL 3.5.10** from the host
`/usr/lib/x86_64-linux-gnu/libcrypto.so.3`. The exact crypto file was not a
bundled or statically linked copy, unlike the tested Mac candidate. Do not
substitute the version of an `openssl` command from PATH for this check.

### Exact Mac and Linux successors

Both unsigned local product trials use
`930ecccfed65140392a1151674c73a4c5c06211e`. Their package artifacts
and receipt hashes are distinct:

| Exact candidate | Verification and its limits |
| --- | --- |
| Apple silicon [app build 4](MACOS-TRIAL-INSTALL.md#successor-with-csv-safeguards-and-the-screen-reader-repair) | Outer manifest `25eb9e90ee11a1fb20e61e42921e69a43f7cf8033bc4c215871dab5cd181e66f`; inventory `239815cd8843b6da1d798e2b0286d3692aa9ed7b687d41078d27f601d8e13831`. 60 components, 95 notice texts, 23 native objects, no unresolved inventory entries. This reports the exact unsigned local stage. |
| Debian x86-64 [notice-bearing archive](LINUX-TRIAL-INSTALL.md#notice-bearing-successor) | Archive `1f906ca63ec1834124b39192b71160d448a9a89ef7d3079d9c573c7935cd1378`; inventory `d4f2af8d647a30e2e51256d4f3b67139a4b82d65297d13c2d279e950965aa85b`. 66 components, 103 notice texts, 24 ELF hashes, no unresolved inventory entries. The clean consumer read and verified the exact installed additions. |

### Audit an actual Windows stage

Run this offline on a protected, already-built x64 candidate. The current
trial stages the Chronos license and two lockfiles, not complete notices.
A passing lifecycle does not close the notice or distribution gate.

1. Record the exact product Git revision and the archive SHA-256 from a
   trusted build record outside the ZIP. For an existing ZIP, load
   [Security.ps1](../priv/windows/Security.ps1) and
   [Package.ps1](../windows/Package.ps1) in Windows PowerShell. Run
   `Initialize-PrivateDirectory $stage` on a new scratch path, then
   `$meta = Read-Package $zip $trustedSha256 $stage`. Check `$meta.source`
   against that revision. This verifies every
   payload hash and checks every EXE and DLL for x64 PE. Use `$stage` as
   both `--release` and `--bundle-root`. For a pre-archive stage, bind the
   stage to the exact build source and its payload receipt.
2. For the platform JSON, set `target` to `windows-x86_64`. Check ERTS 16.2
   against `releases/start_erl.data`, and use OTP 28.3.1's pinned source
   license and supplemental `LICENSES`. Bind the packaged BEAM and both
   crypto DLL hashes to `chronos-crypto-qa.json` and the approved native
   [packaged crypto test](../windows/Test-PackagedOtpCrypto.ps1). Require
   the packaged runtime's OpenSSL 3.5.10 test and exact static-library
   notices. Use the [crypto build pins](WINDOWS-OTP-CRYPTO-BUILD-TRIAL.md)
   for the OTP ZIP, source, backport, and OpenSSL source. Take Elixir
   1.19.5 notices from the OTP-28 ZIP pinned in
   [Verify-Hosted.ps1](../windows/Verify-Hosted.ps1). Take Rust's notices
   from the exact 1.89.0 x64 MSVC toolchain. Do not qualify stock OpenSSL
   3.1.0 using maintained-runtime receipts.
3. Record the build's active VS2026 x64 VC145 kit and its
   `bin/Hostx64/x64/cl.exe` file version and Authenticode result separately.
   The managed helpers use the x64 .NET C# compiler. Include each copied
   CRT DLL in the platform JSON at its observed version. Keep its hash in
   the PE receipt. Copied DLLs are not `external`. Keep applicable Microsoft and
   third-party terms in `unresolved` until the distributor reviews them.
   See the [VS2026 REDIST list][vs2026-redist] and [Microsoft C++
   distribution guidance][vc-redist]. A valid signature is not permission
   to distribute. Do not commit proprietary binaries or license texts.

From the exact builder environment used above, read the three bundled
files and compare each to the selected x64 redist source. If offline
Authenticode cannot verify a signature, stop; do not change trust settings.

```powershell
$ErrorActionPreference = 'Stop'
$redist = Join-Path $env:VCToolsRedistDir 'x64/Microsoft.VC145.CRT'
foreach ($name in 'msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll') {
    $path = "erts-16.2/bin/$name"
    $file = Join-Path $stage $path
    $source = Join-Path $redist $name
    Assert-NormalPath $file
    Assert-NormalPath $source
    Assert-PeX64 $file
    $sha = Get-Hash $file
    $sig = Get-AuthenticodeSignature -LiteralPath $file
    if ($sha -cne (Get-Hash $source) -or $sig.Status -ne 'Valid' -or
        $sig.SignerCertificate.Subject -notmatch '(^|, *)O=Microsoft Corporation(,|$)') {
        throw "Unverified app-local CRT: $name"
    }
    $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($file)
    [pscustomobject]@{ path = $path; sha256 = $sha
        version = "$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart).$($v.FilePrivatePart)"
        authenticode = [string] $sig.Status
        signer = $sig.SignerCertificate.Subject; thumbprint = $sig.SignerCertificate.Thumbprint }
}
```

Run the [existing collector](#run-the-gate) from the exact source checkout
with the matching local Hex sources and Cargo registry source directory.
Require `collected` and no `unresolved` entries. Match every
`native_paths` path and hash to the manifest or pre-archive receipt and
independent PE audit. Check x64 PE on every row regardless of extension. Review ordinary and
delay-loaded imports with the matching `dumpbin /imports`. Confirm the
actual loaded paths for the rebuilt crypto pair and app-local CRT.
Reject unexpected binaries, a stock test engine, an external OpenSSL DLL,
or a copied build tool. Do not use a different package's counts.

Retain the exact package SHA, source revision, inventory SHA, CRT receipt,
native audit, and runtime test result together. Once the distributor
clears the notice and terms review, add the completed notices to a fresh
stage before rebuilding its manifest and ZIP digest. This does not
authorize signing, publishing, or claiming clean-device support.

[vs2026-redist]: https://learn.microsoft.com/en-us/visualstudio/releases/2026/redistribution
[vc-redist]: https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files?view=msvc-180
