# One wall, same tick: make and transfer your own project

Your goal is to save two observations with only one change, then reopen your
file on a second installation and reproduce it without the browser. Write down
what you do, which measurements you compare, and any help you need. Do not
enter personal notes or use real site data.

## 1. Try the guided comparison

On the Studio start page, choose **Start at tick 7** under **One wall, same tick**.
Choose **Pin baseline for this lab**, **Add concrete wall**, then **Compare**.
Record the paths, both power readings, and their units. Choose **Back to
bench**, then **Undo wall**. Verify the no-wall readings return at tick 7.

## 2. Author two cases in the private Studio

1. Return to the Studio start page. Choose **Open projects → New project**.
   Use a made-up name. Make sure playback is paused. Open
   **Properties → Controls → Open field**. Use **Step** until the clock says
   tick 7; do not press Play.
2. Under **Cases & project files**, choose **Capture frame as new case**.
   Record that case ID and tick. This is your no-wall reference. It need not
   have the literal ID `baseline`. Capture the frame once more to make a
   separate working case and record its ID. Check that this second case is
   active before editing.
3. In **Properties → Scene & Walls**, choose **Add wall** once. Do not drag
   it or change radio settings. Check the wall is concrete and both cases
   are at tick 7. Record the receiver, path kinds, path power sum and
   observed RX block power, including their units. If you cannot read the
   scene, use the table or **Export → RF report**. Explain why path power
   sum and noisy sample-block power can change by different amounts.
4. Click **Save**. Use **Saved versions and export → Export saved JSON**.
   Keep your original file. Reopen the two saved case IDs once and check
   your original no-wall case was not overwritten. A report or copied scene
   JSON is not a portable project.

| Case | Recorded ID | Tick / receiver | Path kinds | Path sum + unit | Observed block + unit |
| --- | --- | --- | --- | --- | --- |
| No wall | | | | | |
| One concrete wall | | | | | |

If the card says keyboard-only, do not use a mouse. Select **Top-down** if
instructed. Record the first obstacle before trying a different route.

## 3. Reopen on the second installation

Copy only your exported project JSON by the private local transfer method
on your setup card. Keep your first installation and file unchanged. In the
second Studio, use **Open projects → Import a project** and open the saved
copy. For each recorded case, compare the selected tick, receiver, settings,
paths and the same power quantities to your first installation. Step exactly
ten times; note tick 17 and the final readings, then reopen the selected
case to return to tick 7. Do not Save over your checkpoint after stepping.

Close the browser and stop the launcher if your setup card supplies a stop
instruction. On each installation, open the **same** exported project JSON
with the packaged runner. In a POSIX shell, use the real paths and your two
case IDs in these four values:

```sh
runner='/absolute/path/to/unpacked/chronos/bin/chronos-run'
project='/absolute/path/to/my-exported-project.chronos.json'
no_wall='variant-1'
one_wall='variant-2'
(
  set -eu
  umask 077
  out="$(mktemp -d "${TMPDIR:-/tmp}/chronos-authored.XXXXXXXX")"
  printf 'Replay outputs: %s\n' "$out"
  for case_id in "$no_wall" "$one_wall"; do
    "$runner" "$project" --variant "$case_id" --receiver rx1 --range 7:17 \
      --output "$out/$case_id.json"
    "$runner" "$project" --variant "$case_id" --receiver rx1 --range 7:17 \
      --format metrics-csv --output "$out/$case_id-metrics.csv"
    "$runner" "$project" --variant "$case_id" --receiver rx1 --range 7:17 \
      --format samples-csv --output "$out/$case_id-iq.csv"
    "$runner" "$project" --variant "$case_id" --receiver rx1 --tick 7 \
      --format markdown --output "$out/$case_id.md"
  done
)
```

Use the default receiver `rx1` here unless your setup card has another
recorded receiver ID. Compare the same quantity and unit on both machines
at tick 7 and all ten later ticks. Note the final I/Q sample index, unit and
pair for both cases. Report any missing tick or differing value with its
case and receiver. Keep both output directories for the facilitator.

## 4. Run a separate control

On each installation, run `./replay.sh` from the **One Wall Lab** companion
if it is supplied. Otherwise, repeat the shell block above with `project`
set to the supplied `open-field-wall.chronos.json`, `no_wall='baseline'`, and
`one_wall='concrete-wall'`. Each run creates a new directory with eight exports.
Keep these separate from your own. Note any steps you could not complete or
could only complete with help.
