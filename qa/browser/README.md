# Browser verification

This is a contributor check, not an application dependency or a desktop
installer test. It uses Node.js 20 or newer, npm, and Playwright 1.65.2
(Apache-2.0). The lockfile pins Playwright and Playwright Core; the latter
selects the matching headless Chromium revision.

From the repo root, install the locked packages and their matching browser:

```sh
npm --prefix qa/browser ci --include=dev --ignore-scripts --no-audit --no-fund
npm --prefix qa/browser run install:chromium
```

npm uses the registry tarballs in the lockfile and checks their integrity.
The second command downloads headless Chromium and its browser support files
to the Playwright cache. Set `PLAYWRIGHT_BROWSERS_PATH` to an **absolute**, empty
directory for a fresh browser download; use the same value when running the
check. On Linux, install Playwright's required OS libraries separately if
they are missing. Neither bootstrap command installs OS packages.

## Run against a local studio

After [project setup](../../CONTRIBUTING.md#setup), use `mix phx.server` and run
`node scripts/e2e_studio.mjs` in a second terminal. That command uses
`http://127.0.0.1:4000/`. Pass a URL for another local endpoint; an optional
second argument saves desktop, tablet and mobile screenshots. The report
includes the Chromium version, assertion counts and any browser errors.

For parallel verification, start a studio in the same worktree with a temporary
scene directory and an OS-assigned loopback port. The shell removes only the
temporary scenes once you stop the studio with Ctrl-C:

```sh
(
  scenes=$(mktemp -d) || exit 1
  trap 'rm -rf -- "$scenes"' EXIT
  SCENE_DIR="$scenes" MIX_ENV=test mix run --no-start --no-halt -e '
    endpoint = ChronosWeb.Endpoint
    config = Application.fetch_env!(:chronos, endpoint)
    config = Keyword.update!(config, :http, &Keyword.put(&1, :port, 0))
    Application.put_env(:chronos, endpoint, config)
    {:ok, _} = Application.ensure_all_started(:chronos)
    {:ok, {{127, 0, 0, 1}, port}} = endpoint.server_info(:http)
    IO.puts("Studio QA: http://localhost:#{port}/")
  '
)
```

In a second terminal, run `node scripts/e2e_studio.mjs http://localhost:PORT/`
using the URL printed by the process. Use `localhost` for the test endpoint
because it checks the LiveView WebSocket origin. The test does not change dev,
test or release port defaults. Check `/readyz` on the same endpoint and record
`nif_loaded` if reporting native results.

The focused sample-rate check uses the same bootstrap:
`BASE_URL=http://localhost:PORT/ node scripts/verify_rate_canvases.mjs`.

Unless `PLAYWRIGHT_MODULE` is set as an explicit override, the runners look
for the tracked QA package's install first. Existing normal Node resolution
(including `NODE_PATH`) and repo-relative `tools/ui_oracle` remain optional
fallbacks. Leave `PLAYWRIGHT_MODULE` and `NODE_PATH` unset when collecting
results for the pinned version.

## Run the native bench experience qualification

From the repository root, build the local release and run:

```sh
MIX_ENV=prod mix release --overwrite
node scripts/e2e_bench_accessibility.mjs _build/prod/rel/chronos
```

An optional second argument names a directory for screenshots and the two
synthetic projects saved and downloaded through Studio. The test launches
the native app in an isolated temporary directory, takes no personal data,
and checks native engine identity, physical geometry, keyboard workflows,
an actual WebGL context loss and recovery, and numerical evidence against
the rendered plots and downloaded rows. A 640 CSS-pixel viewport at a 2×
device scale tests the layout width of a 1280-pixel display at 200%; it is
not a browser zoom or assistive technology session. This test does not
replace the manual student and engineer walkthroughs or platform trials.
