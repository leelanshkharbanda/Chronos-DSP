# Timing-aligned receiver

Use the versioned experiment sidecar to compare the trained receiver with the
historical test block. The saved project, selected tick and channel model stay
the same. The two receiver modes deliberately transmit different blocks: one
carries a preamble and a seeded payload; the other keeps the old demo symbols.
Do not compare their BER as if they sliced identical I/Q.

```sh
bin/chronos-run examples/projects/open-field-wall.chronos.json \
  --variant baseline --format markdown
bin/chronos-run examples/projects/open-field-wall.chronos.json \
  --variant baseline --format markdown \
  --experiment examples/experiments/timing-aligned.chronos-experiment.json
```

For the pre-correction capture, switch the second command to
`--format samples-csv` or read `frame.dsp.raw_receiver_capture` in the JSON
output. It has 336 complex samples including the preamble and guard
intervals. The JSON observation's ordinary `samples` still shows the 128 raw
samples at the nominal payload offset. Neither contains equalized I/Q. The
sample-power and signal estimate refer to the nominal payload interval, not
the mean power of the capture including training. Legacy QPSK/BPSK slices
raw samples. Legacy 16-QAM and 64-QAM use the old payload-aided one-tap
correction, which is not an independent receiver. The unflagged results
keep the historical scalar BER and fields; only the opt-in records a
detailed receiver report.

The experiment sidecar accompanies the project; it does not rewrite or
upgrade the v1 project file. Keep both files to reproduce the opt-in. The
aligned result has schema 2 and independently records the receiver version
`timing-aligned-1`, the propagation model and the actual renderer. An explicit
synchronized shared source policy cannot be combined with this receiver.
An [independent cochannel experiment](../COCHANNEL_LAB.md#optional-timing-receiver-with-an-independent-interferer) can train the selected serving source in the genuinely mixed capture.

## What the receiver estimates

The transmitter sends a fixed 160-symbol BPSK preamble and a separate
128-symbol payload. Three 16-sample zero guards bracket these spans. The
receiver knows the packet layout and preamble only. It fits a static complex
impulse response over lags 0 to 16 from the first 96 training samples; the
last 64 check the fit. It drops taps consistent with residual noise (or
below a 1 ppm amplitude floor relative to the strongest tap), rejects
unexplained training and rejects channels whose summed echo amplitudes are
at least 90% of the dominant tap. That last rule bounds the 64-iteration
finite-block equalizer. An equal-strength half-sample delay is deliberately
not supported by this equalizer.

The integer result identifies the first significant fitted lag. A reported
fractional delay is a single-ray fit to one or two co-phased adjacent taps.
A one-tap result cannot resolve a fraction; read `timing_model`. Multiple
physical paths can create the same fitted taps, so do not infer unique ray
delays, path identity or time of flight. `phase_reference` distinguishes a
single-ray fit from a dominant-tap phase.

The model assumes a known capture window, one sample per symbol, linear
fractional interpolation, and a channel approximately static over the
packet. No continuous clock tracking, Doppler correction, standards
conformance, coding or measured radio calibration is claimed. Large lag,
strong echoes, low signal, or incompatible training produce a named failure
rather than a BER. Low and high sample rates are tested numerically;
high-rate desktop responsiveness and platforms beyond this tested Apple
Silicon Mac are not established here.

## Reading the evidence

A frame is one trial. BER is the error count divided by evaluated payload
bits. On a failed lock, the report gives no BER, no bit errors and the
number of discarded symbols. On a successful zero-error block, 0 / 256 for
QPSK still does not establish zero error probability. Record the effective
seed (base seed + tick); the preamble is fixed and the payload is derived
deterministically in a separate SHA-256 domain. Do not count different
renderer implementations using the same seed as independent trials. Do
not aggregate a moving scene as if consecutive ticks were repetitions at
one setting.

The independent closed-form test forms a delayed, phase-rotated complex
two-tap sum without calling either renderer, and verifies the recovered
decisions and timing. A separate matrix runs the native and Elixir
reference engines at 48 kHz and 100 MHz. It covers raw-slicer and wrong
training controls, static phase, integer/fractional lag, modest
multipath and a destructive null with and without AWGN. Raw-I/Q parity is
checked at a 3e-7 absolute per-component tolerance, with fractional lag
within 2e-6 samples and phase within 2e-7 radians on clean single-ray cases.

Repeat the seeded check from a development checkout:

```sh
CHRONOS_RECEIVER_EVIDENCE=1 mix test test/chronos/receiver
```

For coherent uncoded QPSK in AWGN, the sign of each axis is an independent
hard decision. Each bit sees axis amplitude sqrt(1/2) and noise variance
N0/2 for unit symbol energy, giving BER = 0.5 erfc(sqrt(Es/(2 N0))).
The check uses unit-gain flat paths delaying the packet three samples and
rotating it 1.2 radians. Each setting uses the same list of 32 distinct
seeds, one 384-symbol packet per seed, and both renderers agree on these
counts. The settings reuse seeds for a paired comparison, not additional
independent evidence.

| Es/N0 | Locks / trials | Bits | Errors | Observed BER | Coherent BER | Conservative 95% interval |
|---:|---:|---:|---:|---:|---:|---:|
| 0 dB | 32 / 32 | 24,576 | 4,019 | 0.1635 | 0.1587 | 0–0.4036 |
| 4 dB | 32 / 32 | 24,576 | 1,478 | 0.0601 | 0.0565 | 0–0.3002 |
| 8 dB | 32 / 32 | 24,576 | 135 | 0.0055 | 0.0060 | 0–0.2456 |

The conservative intervals use a Hoeffding bound over block BER, assuming
independent trials, conditional on successful synchronization. They do not
treat all bits as independent or include failed locks in the denominator.
