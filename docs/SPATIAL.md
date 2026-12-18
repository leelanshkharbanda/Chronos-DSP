# Floor estimate, selected-point probe and walk test

The studio has two **different calculations**. Neither is a claim about field
accuracy or an installation survey.

1. The **floor estimate** is a 64 × 64 endpoint grid at **Z = 0 m**. Canvas and
   Three.js take the same bounds, values, contours and strongest-source
   boundaries from the scene model. Canvas only reverses raster rows for the
   screen; Three stays Z-up and does not flip its texture. The bounds retain the
   scene footprint and include nodes or walls outside it. Hovering estimates a
   single direct point. A hidden, disabled or preview-only stage cannot publish
   a coverage result for Pin or Report.
2. In **Scene & Walls → Spatial probe**, pause at a tick, select a receiver and
   apply the source policy, enter X/Y/Z, and choose **Calculate full receiver at
   point**. This evaluates one temporary position against the supervised
   session's exact world, settings and tick. It does not move the receiver or
   advance the simulation. The readout separates expected signal, interference,
   noise and the observed noisy block. It shows DSP paths retained out of 32,
   and the separate display allowance of 64. Changing frames makes the result
   stale; calculate again. The comparison at nonzero Z is a direct estimate at
   that height, not a cell of the floor map.

## What the map computes

In a geometric scene, the direct free-space path applies the proper normalized
or Friis gain for the selected link-budget mode. A ray intersects a wall at its
3D position within the wall polygon, not just at its projected XY footprint.
The model adds material transmission loss once per crossed wall. A non-endpoint
hit on a polygon edge counts; coplanar and ray-end contact do not. The 5 cm
distance floor avoids a direct-model singularity. It does not approximate
near-field antenna behavior.

- **Legacy:** strongest direct power is shown; this isn't the summed power of a
  legacy receiver with several transmitters. There is no explicit serving
  assignment or SINR. The interface does not show a misleading full-minus-direct
  residual for this unlike comparison with multiple sources.
- **Synchronized shared:** direct complex fields of the shared waveform sum
  coherently before squaring. The serving label is an explicit designation, not
  a rule for excluding the other desired fields. The map has no independent
  interference term.
- **Independent:** desired power is from the explicitly selected serving
  transmitter. The other direct powers sum in the denominator of SINR. They
  are not attributed to desired power. The strongest direct field, tied by
  stable physical key, is a different measurement, not a handoff decision.

The abbreviated studio source form instantiates the explicit policy with equal
transmit settings across scene transmitters using the configured power and gain
at Apply time and zero phase offsets. Auto chooses QPSK in those two explicit
teaching policies; the ordinary studio Auto behavior remains unchanged. Reapply
after topology or source-control changes. Versioned per-source bindings, powers,
seeds, phases and modulation are supported by the separate cochannel experiment
format. A stale or incompatible binding is unavailable rather than silently
substituting the strongest source. Statistical profiles have no geometric map.

Only Absolute mode has illustrative thermal dBm noise. Physical and Normalized
keep relative linear power and use configured AWGN, not a thermal floor. A
ratio without a denominator is reported as unavailable with its reason rather
than plotted as zero. There is no absolute RSSI coverage threshold in relative
modes. Handoff boundaries do not change serving or model interference.

Reflection, diffraction, finite-block delay/interpolation and path truncation
change the expected full receiver signal. A noisy block is separately observed
with a seeded noise draw. The direct-map residual compares **full expected**
desired power to **direct expected** desired power, never a noisy block. For
relative linear power the dB residual is the log of their ratio. The independent
example below shows why a measured block can be much stronger than the desired
signal when interference dominates.

## Walk output

Start **Walk-Test**, then Play or Step. It records a real, newer simulation tick,
not a repaint, same-tick edit, reopened tick or replay. Start/stop, selected
receiver, source or serving choice, timeline, link mode and power unit changes
separate segments. A receiver drag can re-anchor without adding a paused sample
or counting a teleport. The latest segment supplies the small sparkline. Both
stage trails break at segment boundaries and normalize relative power locally.

The values measured are observed block power and separately estimated SNR/SINR
from that receiver block. They never come from the floor map. CSV and JSON v2
carry segment ID, mode, power and ratio units, receiver, source policy, engine,
model, tick, noise/run seeds, and path-cap provenance per observation. JSON and
the RF report summarize each segment separately; no arithmetic mixes power
units. The RSSI mean is descriptive for the displayed unit (for dBm, it is the
mean of logged readings, not a linear energy average expressed back in dBm).

If you parse an older Walk-Test download, update the reader for JSON
`schema_version: 2` and read CSV by column name. The export is not byte-compatible
with v1.

| Older Walk-Test export | Read in v2 |
| --- | --- |
| JSON `stats.count` | `samples.length` for the whole walk or `segments[].count` for one segment. Group rows by `segment_id`. |
| JSON `stats.unit`, `rssiMin`, `rssiAvg`, `rssiMax` within `stats` | `segments[].power_unit` and each segment's `rssi.min`, `rssi.mean`, `rssi.max`. `rssi.count` counts finite readings; missing readings aren't zero. There is no pooled power average across segments. |
| JSON `metric`, `tick` (or `export_frame_tick`) | `display_metric`, `export_frame_tick`. For measurement time, keep each sample's own `tick` and `t_s`. |
| CSV `rssi_dbm`, `rssi_db` or `rssi_lin` column | One `rssi` column with `rssi_unit` on each row. Use `segment_id` and `rssi_quantity` before aggregating; an empty cell is missing. |

`receiver_id` and other textual CSV cells use a protective apostrophe when
a leading character could be treated as a spreadsheet formula. Signed
measurement values stay numeric. For exact imported IDs or stored source-policy
data, use the corresponding JSON export, which preserves both unchanged.

## Fixed local reference results

Eight illustrative selected-point probes were run through both the actual native
renderer and the forced Elixir fallback. The free-space residual acceptance of
0.06 dB covers the one-of-128 block edge (about 0.034 dB) plus the small
interpolation term for the fixed 2.4 GHz / 48 kHz fixture. Native and fallback
observed-power differences were below 0.001 dB on these cases. The four-decimal
dBm table is descriptive, not an external calibration or confidence interval.

| Probe | Unit | Direct expected | Full expected | Full observed | Full − direct (dB) |
|---|---|---:|---:|---:|---:|
| Free space | dBm | -44.2064 | -44.2461 | -43.7963 | -0.0397 |
| Through concrete | dBm | -62.2064 | -59.9130 | -53.0825 | +2.2934 |
| Under an elevated wall | dBm | -44.2064 | -44.2461 | -43.7963 | -0.0397 |
| Above a partial wall (Z = 1.5 m) | dBm | -43.1822 | -43.2213 | -42.8572 | -0.0391 |
| Beside a wall | dBm | -45.6070 | -45.6477 | -45.1209 | -0.0407 |
| Independent, serving differs from strongest | dBm | -43.6258 | -43.6652 | -28.9389 | -0.0393 |
| Synchronized shared | dBm | -30.3985 | -30.4330 | -30.3934 | -0.0344 |
| Relative independent, no noise | relative linear | 6.87730e-6 | 6.81529e-6 | 1.99862e-4 | -0.0393 |

At the independent absolute point, the explicit transmitter is tx_west, but
tx_east is strongest. Full SNR is 10.33 dB while SINR is −14.50 dB. At the
relative point with zero configured noise, SNR has no finite denominator;
SINR is −14.48 dB with the independent interferer. The largest residual in
these examples comes from retained diffracted fields through the concrete
scene even when the direct estimate only applies transmission.

Reproduce locally:

```sh
node --test qa/spatial/core.mjs qa/spatial/walk.mjs
MIX_ENV=test mix test test/chronos/spatial_probe_test.exs
MIX_ENV=test SPATIAL_EVIDENCE_JSON=/tmp/chronos-spatial.json mix run qa/spatial/probes.exs
node qa/spatial/residuals.mjs /tmp/chronos-spatial.json
# With the studio and the pinned browser QA dependencies already running:
node qa/spatial/studio.mjs http://localhost:4000/
```
