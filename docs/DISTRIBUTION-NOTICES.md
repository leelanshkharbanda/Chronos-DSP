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

Linux and Windows must run this gate on their **own** staged bundles. Linux
system libc and OpenSSL prerequisites differ from the Mac static linkage.
For Windows, separately document the exact Microsoft VC runtime DLL versions,
Authenticode identity and redistribution terms if they are copied into
ERTS; a valid signature alone is not a notice or permission. Its package and
support shim still need a native target trial. No collection result certifies
a platform, compliance, install signature, or publication.
