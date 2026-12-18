# Start and use the local Studio

These instructions are for a staged **native Unix trial package**, not the
public demo or a signed installer. macOS Apple silicon and Linux x64 have
named trial results. Windows x64 and minimum supported versions still
require target qualification. See [Desktop trials](DESKTOP-TRIAL.md).

## Start offline

From the unpacked release, run `./bin/chronos-studio`. Keep its terminal open
while you work. It starts on loopback and opens an authenticated browser
session. Use Ctrl+C in that terminal to stop it. Closing a browser tab does
not stop the launcher. If another process owns the port, choose a free port
with `--port`; the launcher does not stop the other process. See
[Launcher help](DESKTOP-LAUNCHER.md) for `--check`, private storage and errors.

The native engine badge identifies the packaged signal renderer. If an
expected native package cannot start, keep the project and run the
[redacted diagnostics preview](DESKTOP-SUPPORT.md). It does not upload anything.

## One wall, same tick

In Studio, choose **Start at tick 7** under **One wall, same tick**. You start
paused. Choose **Pin baseline for this lab**.
Choose **Add concrete wall**, then **Compare**. Check tick 7 and the same RX on
both sides. Record whether the line of sight is present, then compare path
power sum and observed block power in the same units. Path powers are summed
separately; the receiver adds complex signals that can reinforce or cancel
and the observed block contains noise. These are simulated measurements,
not field calibration. **Undo wall** restores the earlier geometry at the
same tick. **Freeze** in Evidence holds a trace; it does not pause playback.

To make and transfer your own saved cases, follow the
[independent one-wall participant card](labs/one-wall/participant.md). The
guided page and its Report export are not a saved project.

## Save, recover, and replay

1. On the authenticated start page, choose **Open projects**. New starts a
   paused project. Recent lists recent manual saves. Open can show its manual
   save, autosave and previous backup. Import makes a new local copy.
2. Use **Save** to commit the current project. In **Cases & project files**,
   **Capture frame as new case** keeps the current tick as a case. Simply
   stepping does not store the frame. **Save As** gives the copy a new local
   identity and preserves the original.
3. If work was interrupted, use **Recover** and compare the saved and
   autosaved revisions. **Recover as copy** opens a new project. **Restore
   backup as copy** uses the previous manual save and also preserves the
   original. Neither operation rolls back the installed application.
4. **Saved versions and export → Export saved JSON** gives the exact offered
   manual revision. Copy only the JSON to a second installation you control.
   Use **Import a project** there, or use
   [`chronos-run`](HEADLESS.md) for a selected case and tick or an inclusive
   tick range. Local names and notes stay with their store.
5. A saved case can start an offline [sweep](SWEEPS.md). Preview the count,
   change controlled inputs, and Stop after the current case if needed.
   Resume retains completed rows. Exports label quantities and units.

The application rollback described in [Desktop trials](DESKTOP-TRIAL.md)
is separate. Those are unsigned trial steps, not instructions for a signed
production update. Keep a portable backup and do not delete projects when
changing binaries. To inspect a supplied update locally, use the
[manual verification command](DESKTOP-SUPPORT.md). This build has no
trusted distributor key. It cannot approve or install an update.

## Work without a pointer

Tab and Shift+Tab move focus; Enter or Space activate a focused control.
Open **Properties** if the narrow bench hides the inspector. Use the named
scene entries and numeric forms to read or set exact coordinates. **Top-down**
is the alternative if 3D is unavailable. Choose **Evidence** for the table as
well as the plots. Use the arrow keys on a focused splitter to resize it.
Escape closes the temporary Properties panel and returns focus to its trigger.
If a control or measurement is unavailable, record the action and view;
do not assume a hidden result is zero.
