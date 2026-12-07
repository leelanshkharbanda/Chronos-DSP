# Vendored front-end assets

These files are served locally so the dashboard does not depend on a CDN at
runtime and works in offline/air-gapped deployments. Update the version and the
license together if you upgrade.

## Apache ECharts 5.6.1

- `echarts.min.js` — [Apache ECharts](https://echarts.apache.org/) 5.6.1, Apache-2.0.
  Source: `https://cdn.jsdelivr.net/npm/echarts@5.6.1/dist/echarts.min.js`
- `ECHARTS-LICENSE.txt` — upstream license text.

## three.js r185 (0.185.0)

Vendored for the opt-in 3D scene (#72) through the documented escape hatch in
`docs/research/3d-rendering.md`. MIT licensed; the upstream license text is
`THREE-LICENSE.txt`. r185 is the last release that ships upstream minified
builds (they were removed in r186), and three.js has been WebGL2-only since
r163, so the `ThreeScene` hook gates on WebGL2 and keeps the Canvas 2D
renderer as the fallback.

All six files were fetched from unpkg at exactly `three@0.185.0`, so every file
is on one version:

| File | URL | Bytes | gzip -9 | sha256 |
|---|---|---:|---:|---|
| `three.module.min.js` | `https://unpkg.com/three@0.185.0/build/three.module.min.js` | 365,552 | 86,569 | `86bcee248b64f44bcfc23c331ae74619061957d59cab040171dcb6fb5900beb6` |
| `three.core.min.js` | `https://unpkg.com/three@0.185.0/build/three.core.min.js` | 385,390 | 100,976 | `0e9dd2793e01d0d9eb4f2ab00b4ffcdd4488275ebebee5c31fa8d347bc29f0bf` |
| `OrbitControls.js` | `https://unpkg.com/three@0.185.0/examples/jsm/controls/OrbitControls.js` | 40,504 | 8,457 | `faabb4e8dfd9235ee4a9fd7c9a3d75f90f1689dbd4944bd6fd32117dacec5f93` |
| `ViewHelper.js` | `https://unpkg.com/three@0.185.0/examples/jsm/helpers/ViewHelper.js` | 12,826 | — | `3572685243e0e532c09bb7498d5802459ddabf2d8ef41450f4013e78faba1ddf` |
| `CSS2DRenderer.js` | `https://unpkg.com/three@0.185.0/examples/jsm/renderers/CSS2DRenderer.js` | 7,384 | — | `dc5f4c5075a3a330b7e679da943343dd86a0f2d745422194b5287e48d7204197` |
| `THREE-LICENSE.txt` | `https://unpkg.com/three@0.185.0/LICENSE` | 1,081 | — | `8b378ebe60e2fe500158cb0ac71cb5e8b7d92953c2abcc63a0eb90499653b5bc` |

Notes:

- `three.module.min.js` imports `./three.core.min.js` (a relative import), so
  the core file must sit next to it. Both are needed: the module is the WebGL
  renderer entry, the core holds the shared scene graph and math.
- `OrbitControls.js` imports the bare specifier `three`; the import map in
  `lib/chronos_web/layouts.ex` resolves it to
  `/assets/vendor/three.module.min.js`, so the addon and the core share one
  module instance.
- Sizes are exact byte counts (`stat`); gzip is `gzip -9` of the exact
  downloaded bytes, recorded for reference.
