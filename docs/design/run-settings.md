# Run settings and compatibility

`Chronos.RunState` resolves experiment settings before a render. The studio,
JSON reruns, WebSocket streams and CSV exports carry those resolved settings to
`SimServer` or `SimFrame`. Neither DSP engine reads transport defaults: each
receives the same sample rate, packed paths, noise power and effective seed.

## Version 1 settings

Use `settings_version: 1` in JSON or WebSocket requests and
`settings_version=1` in CSV queries. The studio writes version 1 configs. The
defaults below are illustrative teaching inputs, not receiver calibration.

| Setting | Unit | Default | Accepted values |
| --- | --- | --- | --- |
| `scenario` | scenario id | `orbit` | Any built-in id in the studio scenario list |
| `tick` | 0.1 s simulation step | 0 | Integer 0–100,000; CSV calls this `ticks`, or `from`/`to` in history |
| `seed` | base RNG seed | 1 | Integer 0–4,294,967,295; rendering adds the selected tick |
| `tx_power` | dBm | 10 | Integer 0–30 |
| `link_budget` | mode | `absolute` | `normalized`, `physical`, `absolute` |
| `tx_gain_dbi`, `rx_gain_dbi` | dBi | 0 | −10–30, inactive in Normalized mode |
| `carrier_freq_hz` | Hz | 2,400,000,000 | 915 MHz, 2.4 GHz, 5.8 GHz, 28 GHz, or 60 GHz, specified as integer hertz |
| `sample_rate` | Hz | 48,000 | 1,000–100,000,000 |
| `noise_power` | linear sample power | 0.01 | 0–1; Absolute mode instead injects the thermal floor |
| `noise_figure_db` | dB | 40 | 0–100 |
| `bandwidth_hz` | Hz | 100,000,000 | 1–1,000,000,000,000; independent of sample rate |
| `cable_loss_db` | dB | 2 | 0–1,000 |
| `modulation` | requested scheme | `qpsk` | `auto`, `bpsk`, `qpsk`, `qam16`, `qam64` |
| `channel_model` | propagation model | `geometric` | `geometric` or `statistical:<profile>`; Statistical TDL scenario defaults to `statistical:indoor_a` |
| `delay_scale` | ratio | 1.0 | 0.1–1,000 for statistical models; geometry accepts only 1.0 as an inactive default |
| `diffraction_model` | diffraction method | `knife_edge` | `knife_edge`, `utd`; inactive for statistical models |
| `max_bounces` | count | 2 | Integer 1–4; inactive for statistical models |

JSON and streaming use native numbers. CSV and the studio's text config parse
number strings. New input rejects unknown fields, unsupported combinations and
invalid values by field name. An unversioned studio URL still tolerates unknown
parameters and checks known fields and world payload size. Unknown settings in
a config are errors rather than silently discarded. Opening a specific tick or
importing a config pauses on the selected frame. Pause before downloading;
Play does not rewrite the config every 100 ms. Above tick 100,000 the studio
disables sharing and config download rather than producing an unusable rerun.
Reset or import a supported tick to export again.

The JSON result and WebSocket subscription acknowledgment report `settings`
with `settings_version`, `values`, numeric-field `units`, and `inactive_fields`.
Inactive model settings keep their defaults so the complete config can round
trip; a non-default override reports the field and what to use instead. Each versioned
JSON result and streamed frame also reports its derived `effective_seed`. CSV reports the
same JSON object in the `X-Chronos-Settings` response header with the
effective input selection. Capture the header as well as the body if you need a
rerun record. CSV `version=1|2|3` controls columns independently. Versioned
sample export returns up to 128 complex samples from the same rendered block
used for metrics, at six decimal places per component.

### Replay an Open field preview

Use the same tick on both endpoints. The default Absolute noise floor is
−54 dBm from the illustrative profile, not from measuring the scene.

```sh
curl -fsS http://localhost:4000/api/simulate \
  -H 'Content-Type: application/json' \
  -d '{"settings_version":1,"scenario":"open_field","tick":7}'

curl -fsSi 'http://localhost:4000/api/export/metrics?settings_version=1&scenario=open_field&ticks=7' \
  -H 'Accept: text/csv'

curl -fsS 'http://localhost:4000/api/export/samples?settings_version=1&scenario=open_field&ticks=7&limit=8' \
  -H 'Accept: text/csv'
```

This rerun covers a built-in geometry. It does not substitute for a portable
project or a second-laptop replay of an edited wall and its motion state.

## Unversioned compatibility

| Entry point | Omitted Absolute noise figure | Omitted Absolute bandwidth | Compatibility notes |
| --- | --- | --- | --- |
| JSON | 5 dB | sample rate | Historical one-step trajectory and response shape; `tick` required; previously unknown fields remain ignored |
| WebSocket | 40 dB | sample rate | Starts at tick 0, old acknowledgment and unknown-field rejection |
| CSV | 40 dB | 100 MHz | Columns and ordering unchanged; original 512-capable QPSK samples still apply the base seed without adding the tick |
| Studio URL | 40 dB | 100 MHz | Short URLs still resolve safely; new selected-tick share URLs include the version |

For the same unversioned Absolute seed-1 request at tick 0, the original
rounded floors are −122.19 dBm (JSON), −87.19 dBm (stream), and −54 dBm (CSV).
Changing these under old callers would silently change their results. Use the
versioned path for comparable omitted defaults.

A copied studio link selects a paused frame, including tick zero. Fresh
versioned studio URLs without a `tick` also select tick zero. The bare studio
and legacy unversioned settings URLs keep autoplay. Copying while playing
does not pause or rewind the original tab.

Studio links and text exports write the propagation revision separately from
`settings_version`. A saved settings URL or config without a revision uses
`chronos-propagation-1`; a blank Studio launch uses the current revision. An
explicit unknown revision is rejected. This does not change the separate
legacy versus versioned HTTP, CSV, and WebSocket defaults.
