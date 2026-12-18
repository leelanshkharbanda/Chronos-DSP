# Make a world from scratch

In the desktop Studio, open **Projects → New blank project**. This starts at
tick 0 without walls or radios. **New project** still starts with the ordinary
scenario. Choose another scenario under **Properties → Controls**.

Open **Properties → Scene & Walls → Exact world editing**. Add a transmitter
at (0, 0, 0) and a receiver at (2, 0, 0). Add a concrete wall with endpoints
(0.7, −0.5) and (0.7, 0.5), bottom Z −0.5, and top Z 0.5. All coordinates are
in metres. The stage starts paused, so the wall changes the paths without
changing the tick. The draft becomes saveable when it has a receiver.

Type exact XYZ coordinates or select a radio on the 3D stage. The arrow keys
nudge it in XY by 0.25 m, and Page Up/Down change Z. Drag radios in either view;
drag walls and their endpoints in Top-down. Exact entry does not snap to the
grid. The stage and inspector share the −5 to +5 m authoring range. The wall
editor rejects endpoints closer than 0.25 m, a span under 0.1 m tall, or
materials outside the catalogue. Imported non-rectangular walls are not
converted into rectangles by the exact editor.

- **Pause** holds the current tick; **Step** advances it once. **Pin** records
  the frame being displayed.
- **Undo** and **Redo** restore edited geometry and motion at the current tick.
  Use Cmd/Ctrl+Z and Shift+Cmd/Ctrl+Z (Ctrl+Y also redoes). Typing fields keep
  their own undo. A new change discards the redo list.
- **Clear all** removes walls only and can be undone. **Reset** rewinds to the
  session's starting checkpoint rather than undoing the last edit. In a local
  project, reopen the manually saved case through Projects to return to a saved
  checkpoint. The recovery page can open unsaved autosaved work as a separate
  copy.
- To store a later playback frame, use **Cases & project files → Capture frame
  as new case**, then **Save**. A playback step alone does not overwrite a
  stored case.

## Motion and floor reference

In a local project, select a radio in the exact inspector and enter one
waypoint per line as tick offset, X, Y, Z. A tick is 0.1 s. The radio starts
where it is at the current tick, moves between the points, and stops after the
last point. The project stores the path and exact current tick. Moving the
radio by a direct position edit makes it stationary at the new location.

For a drawing to trace, open **Scaled floor image** and choose a PNG or
JPEG up to 256 KiB and 1536 pixels per side. Pick two image pixels (or type
their coordinates), enter the known distance between them, and place point A
at a world XY position. Pixel X runs right; pixel Y runs down from the top.
The image has a uniform scale and no rotation, and it supplies no walls or
propagation effects. The local project embeds the image and its calibration
without a filesystem path. The file does not request an image from the network.

Portable projects without a route or floor reference keep their earlier
encoding. Named scenes and legacy share URLs remain geometry snapshots, not
portable authoring projects.
