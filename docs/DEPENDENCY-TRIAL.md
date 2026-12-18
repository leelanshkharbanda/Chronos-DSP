# Runtime dependency compatibility trial

This is an internal desktop release gate, not a security certification. The
tested app was still Chronos 3.2.0. The runtime changes are separate from the
product: one refresh for compatible HTTP dependencies, one for LiveView.

| Package | Previous | Tested |
| --- | --- | --- |
| Cowboy | 2.14.2 | 2.21.0 |
| Cowlib | 2.16.0 | 2.22.0 |
| Phoenix | 1.7.21 | 1.7.26 |
| Phoenix HTML | 3.3.4 | 3.3.5 |
| Plug | 1.19.1 | 1.20.4 |
| Plug Cowboy | 2.7.5 | 2.8.1 |
| Plug Crypto | 2.1.1 | 2.2.1 |
| Phoenix LiveView | 0.20.17 | 1.0.22 |

The pinned [Mix lock](../mix.lock) is the Hex package inventory, and the
[Rust lock](../native/chronos_dsp/Cargo.lock) records the native build graph.
The [browser QA lock](../qa/browser/package-lock.json) is build/test tooling
only; Playwright is not part of the end-user installation. To audit a candidate,
resolve dependencies without rewriting the locks, run `mix deps.tree`,
`mix hex.audit` and `cargo metadata --locked --offline`, and record
platform-linked libraries with the appropriate [packaging checks](DESKTOP-TRIAL.md).
Review license files within the resolved packages plus the licenses for the
embedded Erlang runtime, Rust dependencies and vendored renderer assets.
The repository's own license does not cover those components. A final
per-distribution license/notice inventory remains necessary.

Independent Linux x86-64 release builds verified the updated runtime with
1,000 pinned checks (954 tests plus 46 properties), 74/74 browser assertions
and zero console/page errors. The paired Phoenix and LiveView assets actually
served, and the native package matched all 2,816 golden wall I/Q pairs.
A non-root offline upgrade and rollback preserved the synthetic saved scene
and local identity. The Apple silicon build resolved the same locked
dependencies, reported no retired packages in its Hex audit and passed all
seven authenticated private Studio Chromium sequences, plus 14 exact
post-compatibility native CLI and receiver checks.

No signed installer, supported minimum OS or external deployment follows
from this test. Repeat on each release candidate and keep any remaining
advisories, package license checks and target-machine qualification separate.
