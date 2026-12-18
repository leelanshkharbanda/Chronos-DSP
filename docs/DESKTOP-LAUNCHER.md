# Local studio launcher (staged Unix release)

For a redacted support report or to check a local update file, see
[Local support and update verification](DESKTOP-SUPPORT.md).

In a complete Chronos release tree, run:

```sh
./bin/chronos-studio
```

This starts the bundled Erlang VM and opens the default browser on
`127.0.0.1`. Keep the terminal process running while working. Press Ctrl-C
to stop it. Closing only the browser does not stop the studio. Starting
again on the same port opens the existing studio if it belongs to your
local data directory. If another process owns the port, Chronos leaves it
alone. Try `./bin/chronos-studio --port 41800` with a free port; use the
same flag to reopen that instance.

- `./bin/chronos-studio --check` renders a native test sample, verifies the
  local listener, and stops a newly started studio. It checks an existing
  studio without stopping it.
- `./bin/chronos-studio --no-browser` starts the studio without a browser
  launch, for unattended checks. A subsequent normal launch opens a
  private browser session.
- For batch experiments, use [`bin/chronos-run`](HEADLESS.md) independently.
  It starts no studio or browser.

Local scenes and the private launch key are stored under
`~/Library/Application Support/Chronos DSP` on macOS, or
`${XDG_DATA_HOME:-$HOME/.local/share}/chronos-dsp` on Linux. The launcher
requires directories accessible only to the current user. A private
absolute `CHRONOS_DESKTOP_DATA_DIR` overrides the location. The launch key
is not a project file; do not transfer it with projects. The studio
requires a short-lived browser grant, does not load external assets or
activate the anonymous raw WebSocket API, and does not enable Erlang
distribution. The browser session is for local use, not a sandbox against
software running on your computer.
Grant redemption is retained for the current launcher process even if its
session worker restarts. An already authorized browser session remains tied
to that launcher instance.

Run the release smoke with `python3 scripts/test_chronos_studio.py
_build/prod/rel/chronos` from the source checkout. It copies the staged
release to a temporary path containing spaces and substitutes a recording
opener via `CHRONOS_DESKTOP_BROWSER`. It needs Python only on the test
machine. A passing smoke does not qualify the real OS browser handoff,
installer, signing, network-isolated or clean-machine startup. Apple
silicon is the developer-host trial; Linux packaging and Windows support
remain unverified. See [macOS release preflight](DESKTOP-TRIAL.md)
for unresolved native dependency and signing work.
