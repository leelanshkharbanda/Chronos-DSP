# Recheck accessible world editing (#112)

Use the installed native package and a disposable project directory. This is a
repeatable browser check, not a participant walkthrough or a shipped-version
claim. See [world editing](WORLD_AUTHORING.md) and [ADR 0006](adr/0006-3d-primary-interactive-stage.md).

## Run at normal and compact browser zoom

1. Launch Studio normally into a fresh, private Firefox profile. For this run
   set `webgl.disabled=true` and `ui.prefersReducedMotion=1`. Run light and dark
   separately. Verify the height-aware Top-down fallback message and that the
   reduced-motion media query matches. These steps do not simulate mid-run
   WebGL loss; the existing browser gate tests that separately.
2. Keep a Firefox window the same physical size, e.g. 1,380 × 920 on a
   1,440 × 1,000 virtual display. Use Firefox's actual page zoom controls
   (`Ctrl+0`, then `Ctrl++` until 200%). One run measured 1,380 × 835 CSS pixels
   at DPR 1 and 690 × 418 at DPR 2, with `visualViewport.scale` staying at 1.
   Repeat with real keyboard Tab, Shift+Tab, Enter, arrows, and Escape; do not
   use mouse clicks, programmatic focus, CSS resize, or DPR emulation.
3. **Projects → New blank project → Properties → Scene & Walls → Exact world
   editing.** At tick 0 add TX [0,0,0], RX [2,0,0], and the default concrete
   wall. Select RX and set it to [2.25,0,0.5]. Select the wall and set both
   endpoint X values to 1, Y to −0.5 and 0.5, Bottom Z to −0.5, and Top Z
   to 0.75, all in metres. Verify the labelled radio and wall fields and
   that the native scene and selection remain unchanged until submitting.
4. Submit a wall with coincident endpoints and try a radio X of 5.25 m.
   Expect refusal, no time advance and no committed geometry change. Undo
   and redo the valid edits. Check both actual history buttons can be seen
   and activated at 200%; they must restore exactly the recorded geometry at
   tick 0. The original compact build reached these buttons with only about
   3 CSS pixels visible and no hit at their centres.
5. Set the RX waypoint `2, 2.75, 0, 0.5` using the named form. The authored world
   is still at tick 0. From the deep Set motion control use Escape: the
   drawer closes and visible focus returns to Properties. From the shallow
   open drawer, Enter on Close and Escape each return focus without scrolling
   an already visible Properties button. Escape outside the drawer does not
   steal focus.
6. Open **Waveform table** using the keyboard. Expect 128 rows with
   receiver rx1, tick 0, renderer amplitude, and Sample / Displayed I /
   Pinned I headers. Shift+Tab to **Step**. It must remain visible instead
   of sitting underneath the header. Explicit Enter steps produce RX
   [2.5,0,0.5] at tick 1 and [2.75,0,0.5] at tick 2, with the same wall.
7. Separately, open the built-in One Wall lab at tick 7. Check Pin, Add,
   Compare and Back to bench; both comparison headings and returned guide
   controls must be unobscured. Open its waveform table and tab back to
   visible Step; one Enter advances exactly to tick 8.

To check focus independently, read this from a separate browser test connection
after the action settles without changing focus:

```js
const target = document.activeElement
const { left, right, top, bottom } = target.getBoundingClientRect()
const hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2)
const visible = top >= 0 && bottom <= innerHeight && !!hit && target.contains(hit)
```

## Check the pointer path separately

At normal browser zoom and normal motion preference, use the top-down diagram.
Reset the RX to [2,0,0.5] and the wall to x0.75 with the same Y/Z bounds.
The evidence-dock divider can be focused and collapsed with Enter to enlarge
the Canvas. Drag the RX toward [2.25,0] and the wall body from x0.75 toward x1;
click the wall midpoint farther than the 12-pixel endpoint hit radius. Check
the rendered preview changes before release, but no server revision advances
until releasing the pointer. Compare the committed XY with the keyboard edit
to 1.5 pixels of projection tolerance. Height, material and tick must match
exactly. Distinguish moving a vertex from translating the entire wall.

## Measured result

The original `5ac5f5b` release had compact history buttons with no centre hit.
Subsequent isolated retests also found that Escape from deep in the inspector
returned focus above the viewport, and Shift+Tab from numeric evidence put
Step under the sticky topbar in both authored and guided passes. The history
margin is independently needed: removing it reproduced bottom clipping even
with the topbar no longer sticky.

The installed, unsigned `3c337e1` product canary on Debian 13.7 x86-64 with
Firefox ESR 153.5.1 passed all four browser/theme combinations for both the
authored and built-in lab paths. Static toolbar in the short compact Studio
eliminated the Step overlap; the normal-size toolbar remained sticky.
At 200%, the guided comparison heading and restored Compare control retained
centre hits at y 105.3–134.3 and 198.3–219.3 respectively. The paired path
power remained −44.09 dBm, −57.38 dBm, Δ −13.29 dB on tick 7. The authored
waveform table retained its native frame and visible keyboard Step advanced
only on deliberate input. Native AT-SPI exposed labelled elevation/dimension
fields and the focused Properties button after Escape.

In the separate normal-zoom pointer pass, RX landed at [2.2426006793,0,0.5],
and both wall X endpoints at 0.992600679282, under the 0.03636 m projection
tolerance. Y/Z, concrete material, and tick 0 matched. Pointer preview
changed the rendered canvas without committing each change before release.
This does not attest other browser/device combinations, human usability,
a screen reader at 200% zoom, or universal accessibility.

Separately, `scripts/e2e_comparison_focus.mjs` passed on the installed native
`c8f6887` trial in fresh, isolated Debian 13.7 x86-64 with Chromium 159.
At 690 × 418 CSS pixels, both themes returned keyboard focus from Waveform table to
Step with three unobscured hit points; Enter advanced exactly from tick 7 to 8.
At 1600 × 1000 the comparison round trip preserved scroll and the 3D camera.
These CSS viewports are not an actual 200% zoom retest; see the Firefox result above.
