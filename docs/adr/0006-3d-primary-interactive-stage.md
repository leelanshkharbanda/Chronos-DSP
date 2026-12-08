# 3D is the primary interactive stage

Status: accepted

This ADR supersedes [ADR 0002](0002-interactive-editing-2d-projection.md). ADR
0002 made interactive editing a height-aware 2D XY projection and deferred full
3D to a WebGL2-gated escape hatch. 3D exists today as a viewer (`ThreeScene`,
vendored three.js r185), and v0.5 commits to making it the primary stage rather
than a viewer bolted onto a 2D editor: the physics world is 3D, and editing it
through a planar projection was always a teaching compromise, not a fidelity
one. The 2D top-down Canvas rendering will stay as the WebGL2 fallback and as
an optional toggle; the Canvas isometric mode will be cut once the 3D stage
covers it, because it is a compromise between two views that will then both
exist properly.

The 3D stage is a high-craft interactive 3D simulator, not a read-only viewer.
The v0.5 commitments:

- **Direct 3D editing.** Dragging on the ground plane will move a node in XY
  while preserving its elevation, and a dedicated Z-height handle/gizmo will
  edit elevation explicitly. This will replace ADR 0002's XY-only drag plus
  panel numeric field.
- **Camera auto-fit and view presets.** The camera will fit the world's bounds
  on load and on demand, with presets bound to keys: `1` Perspective, `2`
  Top-Down, `3` Isometric-angle, `F` Fit.
- **Multi-path encoding.** Paths will be drawn as gain-weighted strokes with
  `Line2`/`LineSegments2`, which gives real line width on every platform, and a
  Color-By switch will choose what the stroke encodes: Path Kind, Gain dB,
  Delay ns, or Doppler Hz.
- **Vertex glyphs.** Each interaction point on a path will be marked by a glyph
  shaped by its kind: reflection, diffraction, or transmission.
- **Dynamic-range gate.** A dB window will hide paths below a threshold
  relative to the strongest path. It is a display filter only and will never
  change the simulation.
- **Focus and context on hover.** Hovering a path will emphasize it and show a
  per-path readout while the rest of the scene stays visible, dimmed rather
  than removed.
- **X-ray walls.** Walls will render semi-transparent with `EdgesGeometry`
  outlines, so occlusion does not hide paths or nodes.
- **Projected HTML label pills** with SVG leader lines: labels stay crisp
  HTML, positioned by projecting their anchor into screen space.
- **Keyboard accessibility** for every stage interaction, including presets,
  node selection, and editing.
- **Demand-based rendering under `prefers-reduced-motion`**: the stage will
  render on change instead of continuously animating when the user asks for
  reduced motion.

## Considered options

- Keeping the height-aware 2D projection as the primary editing surface
  (ADR 0002): rejected. It forces every 3D edit through a plane plus a numeric
  field, and the 3D viewer already exists.
- A read-only 3D viewer with 2D editing: rejected. Two mental models for one
  world, and editing is the part that most needs the third dimension.
- The Canvas isometric toggle: to be cut. It is a stand-in for 3D and adds a
  third renderer to maintain for no distinct view.
- Dropping the 2D top-down Canvas renderer entirely: rejected. It is the
  WebGL2 fallback and a useful planar toggle.
- Free orbit without presets: rejected as the only camera model. Presets make
  the common framings one keypress and keep the stage legible for teaching.
- Constant animation under reduced motion: rejected in favour of
  demand-based rendering.

## Consequences

- ADR 0002 is superseded; its decision no longer governs interactive editing.
  Its status is updated in place to point here from the
  [0002 file](0002-interactive-editing-2d-projection.md).
- The glossary gains the 3D-stage, scene-model, and viewport vocabulary
  (`3D stage`, `scene model`, `view preset`, `color-by mode`,
  `dynamic-range gate`, `vertex glyph`, `focus and context`).
- Both stages will consume one scene model, so a rendering change never
  changes the simulation, and the 2D fallback keeps working from the same
  geometry and paths.
- Fat lines (`Line2`/`LineSegments2`) are not part of the vendored three.js
  bundle today; they will be vendored as part of this work. The base three.js
  r185 runtime is already vendored, so no other new runtime dependency is
  planned.
- Reduced-motion and keyboard support are part of the stage's acceptance
  criteria, not follow-ups.
