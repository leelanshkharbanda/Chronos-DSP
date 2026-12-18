# One wall, same tick

**Task:** Make two observations of the same Open field experiment. Change one
thing between observations: add one default concrete wall. Record how that
changes the paths and both power readings. Then replay the supplied project
offline and check whether it tells the same story.

## In the studio

1. Open the local origin on your test card at `/studio`. Choose **Start at
   tick 7** under **One wall, same tick**. Note the engine badge and starting scene.
   Work paused at tick 7. Do not change radio settings, seed, or node positions.
2. Make the baseline in the studio and record its receiver, tick, paths and both
   power values with their units. Keep the baseline while making the next
   observation.
3. Add one default concrete wall without dragging it. Record the same facts
   again. Explain the change in paths and why the two power changes need not
   be equal. Use the lab's undo control and check what returns. Record what
   you used to tell. The studio's **Report** downloads the current frame as
   Markdown. If you use it before and after the edit, give the two files
   different names. Read the path kinds under **Multipath Propagation Rays**.
4. If your test card asks for keyboard-only or Top-down, use that mode from
   the start. If the display becomes unavailable or a control cannot be reached,
   record what happened before trying another route. Write down any help you
   needed.

| Observation | Tick / receiver | Path kinds | Path power sum + unit | Observed RX block + unit |
| --- | --- | --- | --- | --- |
| Baseline | | | | |
| One wall | | | | |
| After Undo | | | | |

## In the terminal

Close the browser. If the launch instructions on your test card include a
stop command, stop the studio. Use the copy of
`examples/projects/open-field-wall.chronos.json` supplied with the kit. The
file already contains both cases. The studio exercise does not create that
file and the terminal does not need the browser.

In a POSIX shell, paste the runner and project paths from your card in place of
the first two values. Keep the quotes. Then run the block:

```sh
runner='/absolute/path/to/unpacked/chronos/bin/chronos-run'
project='/absolute/path/to/open-field-wall.chronos.json'
(
  set -eu
  umask 077
  out="$(mktemp -d "${TMPDIR:-/tmp}/chronos-wall.XXXXXXXX")"
  printf 'Outputs: %s\n' "$out"
  for case_id in baseline concrete-wall; do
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

Use the two Markdown reports to read tick 7 and check it against your notes.
Use each metrics CSV to find the last tick. Find the corresponding I/Q rows in
each samples CSV. I/Q is a pair of numbers representing one complex sample.
Record the last tick and one I/Q pair with its sample index and unit for each
case. If the studio and terminal differ, note the value, unit and view where
you found the difference. Keep the output folder for the facilitator.
