# 3D is the primary interactive stage

Status: accepted

This ADR supersedes [ADR 0002](0002-interactive-editing-2d-projection.md). ADR
0002 made interactive editing a height-aware 2D XY projection and deferred full
3D to a WebGL2-gated escape hatch. 3D has since shipped (`ThreeScene`, vendored
Three.js r185), and v0.5 settles it as the primary stage rather than a viewer
bolted onto a 2D editor: the physics world is 3D, and editing it through a
planar projection was always a teaching compromise, not a fidelity one. The 2D
top-down Canvas rendering stays as the WebGL2 fallback and as an optional
toggle; the Canvas isometric mode is cut, because it was a compromise between
two views that now both exist properly.

The 3D stage is a high-craft interactive 3D simulator, not a read-only viewer.
The decisions:

- **Direct 3D editing.** Dragging on the ground plane moves a node in XY while
  preserving its elevation, and a dedicated Z-height handle/gizmo edits
  elevation explicitly. This replaces ADR 0002's XY-only drag plus panel
  numeric field.
- **Camera auto-fit and view presets.** The camera fits the world's bounds on
  load and on demand, with presets bound to keys: `1` Perspective, `2`
  Top-Down, `3` Isometric-angle, `F` Fit.
- **Multi-path encoding.** Paths are drawn as gain-weighted strokes with
  `Line2`/`LineSegments2`, which gives real line width on every platform, and a
  Color-By switch chooses what the stroke encodes: Path Kind, Gain dB, Delay
  ns, or Doppler Hz.
- **Vertex glyphs.** Each interaction point on a path is marked by a glyph
  shaped by its kind: reflection, diffraction, or transmission.
- **Dynamic-range gate.** A dB window hides paths below a threshold relative
  to the strongest path. It is a display filter only and never changes the
  simulation.
- **Focus and context on hover.** Hovering a path emphasizes it and shows a
  per-path readout while the rest of the scene stays visible, dimmed rather
  than removed.
- **X-ray walls.** Walls render semi-transparent with `EdgesGeometry`
  outlines, so occlusion does not hide paths or nodes.
- **Projected HTML label pills** with SVG leader lines: labels stay crisp
  HTML, positioned by projecting their anchor into screen space.
- **Keyboard accessibility** for every stage interaction, including presets,
  node selection, and editing.
- **Demand-based rendering under `prefers-reduced-motion`**: the stage renders
  on change instead of continuously animating when the user asks for reduced
  motion.

## Considered options

- Keeping the height-aware 2D projection as the primary editing surface
  (ADR 0002): rejected. It forces every 3D edit through a plane plus a numeric
  field, and the 3D viewer already exists.
- A read-only 3D viewer with 2D editing: rejected. Two mental models for one
  world, and editing stays the part that most needs the third dimension.
- The Canvas isometric toggle: cut. It was a stand-in for 3D and adds a third
  renderer to maintain for no distinct view.
- Dropping the 2D top-down Canvas renderer entirely: rejected. It is the
  WebGL2 fallback and a useful planar toggle.
- Free orbit without presets: rejected as the only camera model. Presets make
  the common framings one keypress and keep the stage legible for teaching.
- Constant animation under reduced motion: rejected in favour of
  demand-based rendering.

## Consequences

- ADR 0002 is superseded; its decision no longer governs interactive editing.
  Its status becomes "superseded by ADR 0006" without editing the 0002 file
  itself.
- The glossary gains the 3D-stage, scene-model, and viewport vocabulary
  (`3D stage`, `scene model`, `view preset`, `color-by mode`,
  `dynamic-range gate`, `vertex glyph`, `focus and context`).
- Both stages consume one scene model, so a rendering change never changes
  the simulation, and the 2D fallback keeps working from the same geometry and
  paths.
- No new runtime dependency: Three.js r185 is already vendored, and the
  `Line2`/`LineSegments2` helpers ship with it.
- Reduced-motion and keyboard support are part of the stage's acceptance, not
  follow-ups.
