use rustler::{BigInt, Binary, Env, Error, OwnedBinary};

rustler::init!("Elixir.Chronos.DSP.Native");

// Mirrors `Chronos.SampleRate.range/0`: the NIF is callable directly, so it
// rejects the same rates the Elixir entry points do (1 kHz to 100 MHz).
const MIN_SAMPLE_RATE_HZ: f64 = 1_000.0;
const MAX_SAMPLE_RATE_HZ: f64 = 100_000_000.0;

#[derive(Clone, Copy)]
struct Complex {
    re: f32,
    im: f32,
}

impl Complex {
    fn zero() -> Self {
        Self { re: 0.0, im: 0.0 }
    }

    fn add(self, other: Self) -> Self {
        Self {
            re: self.re + other.re,
            im: self.im + other.im,
        }
    }

    fn scale(self, s: f32) -> Self {
        Self {
            re: self.re * s,
            im: self.im * s,
        }
    }

    fn mul(self, other: Self) -> Self {
        Self {
            re: self.re * other.re - self.im * other.im,
            im: self.re * other.im + self.im * other.re,
        }
    }
}

#[derive(Clone, Copy)]
struct Path {
    delay_s: f64,
    gain: f32,
    doppler_hz: f32,
    phase: f64,
}

#[rustler::nif]
fn nif_loaded() -> bool {
    true
}

#[rustler::nif(schedule = "DirtyCpu")]
fn render_rx_block<'a>(
    env: Env<'a>,
    tx_block: Binary<'a>,
    paths_block: Binary<'a>,
    sample_rate: f64,
    noise_power: f64,
    seed: BigInt,
) -> Result<Binary<'a>, Error> {
    let seed = normalize_seed(&seed)?;

    validate_sample_rate(sample_rate)?;

    if !noise_power.is_finite() || noise_power < 0.0 {
        return Err(Error::BadArg);
    }

    let tx = decode_complex(&tx_block)?;
    let paths = decode_paths(&paths_block)?;

    validate_finite_inputs(&tx, &paths)?;

    let out = render_samples(&tx, &paths, sample_rate, noise_power, seed);
    let out_bin = encode_complex(env, &out)?;
    Ok(out_bin)
}

fn normalize_seed(seed: &BigInt) -> Result<u64, Error> {
    if *seed < BigInt::from(0u8) {
        return Err(Error::BadArg);
    }

    // The public API accepts any non-negative integer and the Elixir
    // reference masks it to 64 bits. Do the same here so both backends
    // produce identical output for seeds outside u64.
    Ok((seed & BigInt::from(u64::MAX)).try_into().unwrap_or(0))
}

fn validate_sample_rate(sample_rate: f64) -> Result<(), Error> {
    if !sample_rate.is_finite() || !(MIN_SAMPLE_RATE_HZ..=MAX_SAMPLE_RATE_HZ).contains(&sample_rate)
    {
        return Err(Error::BadArg);
    }

    Ok(())
}

// The byte decoders stay total so the fuzz tests can feed them any bit
// pattern, but the renderer must reject non-finite fields just as the
// Elixir reference does. Otherwise NaN/Inf samples leak into an output
// binary that Packing.unpack_complex!/1 cannot decode.
fn validate_finite_inputs(tx: &[Complex], paths: &[Path]) -> Result<(), Error> {
    if !tx.iter().all(|s| s.re.is_finite() && s.im.is_finite())
        || !paths.iter().all(|p| {
            p.delay_s.is_finite()
                && p.gain.is_finite()
                && p.doppler_hz.is_finite()
                && p.phase.is_finite()
        })
    {
        return Err(Error::BadArg);
    }

    Ok(())
}

fn render_samples(
    tx: &[Complex],
    paths: &[Path],
    sample_rate: f64,
    noise_power: f64,
    seed: u64,
) -> Vec<Complex> {
    let len = tx.len();
    let mut out = vec![Complex::zero(); len];
    let mut rng = Rng::new(seed);
    let noise_scale = (noise_power / 2.0).sqrt() as f32;

    for (n, out_sample) in out.iter_mut().enumerate().take(len) {
        let t = n as f64 / sample_rate;
        let mut acc = Complex::zero();

        for path in paths {
            let delay_samples = path.delay_s * sample_rate;
            let x_idx = n as f64 - delay_samples;

            let last = len.saturating_sub(1) as f64;

            if x_idx < 0.0 || x_idx > last {
                continue;
            }

            let i0 = x_idx.floor() as usize;
            let s0 = tx[i0];
            let sample = if i0 == len - 1 {
                s0
            } else {
                let frac = (x_idx - i0 as f64) as f32;
                let s1 = tx[i0 + 1];
                s0.scale(1.0 - frac).add(s1.scale(frac))
            };

            let phase = (2.0 * std::f64::consts::PI) * (path.doppler_hz as f64) * t + path.phase;
            let rot = Complex {
                re: phase.cos() as f32,
                im: phase.sin() as f32,
            };

            acc = acc.add(sample.mul(rot).scale(path.gain));
        }

        let (nr, ni) = rng.gaussian_pair();
        *out_sample = Complex {
            re: acc.re + nr as f32 * noise_scale,
            im: acc.im + ni as f32 * noise_scale,
        };
    }

    out
}

fn decode_complex(bin: &Binary<'_>) -> Result<Vec<Complex>, Error> {
    decode_complex_bytes(bin.as_slice())
}

// Byte-level decoder, split out so it can be fuzz-tested without a NIF env.
// f32::from_le_bytes is total (any bit pattern, incl. ±inf/NaN, decodes without
// panicking); only a mis-sized binary is rejected.
fn decode_complex_bytes(bytes: &[u8]) -> Result<Vec<Complex>, Error> {
    if bytes.len() % 8 != 0 {
        return Err(Error::BadArg);
    }
    let mut out = Vec::with_capacity(bytes.len() / 8);
    for chunk in bytes.chunks_exact(8) {
        let re = f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
        let im = f32::from_le_bytes([chunk[4], chunk[5], chunk[6], chunk[7]]);
        out.push(Complex { re, im });
    }
    Ok(out)
}

fn decode_paths(bin: &Binary<'_>) -> Result<Vec<Path>, Error> {
    decode_paths_bytes(bin.as_slice())
}

// Byte-level decoder, split out for fuzz testing without a NIF env. Total on
// well-sized binaries: f64/f32::from_le_bytes never panic on any bit pattern.
// A path record is 24 bytes: delay (f64), gain (f32), Doppler (f32), phase (f64).
fn decode_paths_bytes(bytes: &[u8]) -> Result<Vec<Path>, Error> {
    if bytes.len() % 24 != 0 {
        return Err(Error::BadArg);
    }
    let mut out = Vec::with_capacity(bytes.len() / 24);
    for chunk in bytes.chunks_exact(24) {
        let delay_s = f64::from_le_bytes([
            chunk[0], chunk[1], chunk[2], chunk[3], chunk[4], chunk[5], chunk[6], chunk[7],
        ]);
        let gain = f32::from_le_bytes([chunk[8], chunk[9], chunk[10], chunk[11]]);
        let doppler_hz = f32::from_le_bytes([chunk[12], chunk[13], chunk[14], chunk[15]]);
        let phase = f64::from_le_bytes([
            chunk[16], chunk[17], chunk[18], chunk[19], chunk[20], chunk[21], chunk[22], chunk[23],
        ]);
        out.push(Path {
            delay_s,
            gain,
            doppler_hz,
            phase,
        });
    }
    Ok(out)
}

fn encode_complex<'a>(env: Env<'a>, samples: &[Complex]) -> Result<Binary<'a>, Error> {
    let mut out = OwnedBinary::new(samples.len() * 8).ok_or(Error::BadArg)?;

    for (i, s) in samples.iter().enumerate() {
        let offset = i * 8;
        out.as_mut_slice()[offset..offset + 4].copy_from_slice(&s.re.to_le_bytes());
        out.as_mut_slice()[offset + 4..offset + 8].copy_from_slice(&s.im.to_le_bytes());
    }

    Ok(out.release(env))
}

struct Rng {
    state: u64,
}

impl Rng {
    fn new(seed: u64) -> Self {
        Self {
            state: seed ^ 0x9E37_79B9_7F4A_7C15,
        }
    }

    fn next_u64(&mut self) -> u64 {
        let mut x = self.state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.state = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    fn next_f64(&mut self) -> f64 {
        let v = self.next_u64() >> 11;
        (v as f64 + 1.0) / ((1u64 << 53) as f64 + 2.0)
    }

    fn gaussian_pair(&mut self) -> (f64, f64) {
        let u1 = self.next_f64();
        let u2 = self.next_f64();
        let r = (-2.0 * u1.ln()).sqrt();
        let theta = 2.0 * std::f64::consts::PI * u2;
        (r * theta.cos(), r * theta.sin())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identity_path_returns_input() {
        let tx = vec![Complex { re: 1.0, im: 0.0 }, Complex { re: 0.5, im: -0.5 }];
        let paths = vec![Path {
            delay_s: 0.0,
            gain: 1.0,
            doppler_hz: 0.0,
            phase: 0.0,
        }];

        let out = render_samples(&tx, &paths, 1.0, 0.0, 1);
        assert_eq!(out[0].re, tx[0].re);
        assert_eq!(out[0].im, tx[0].im);
        assert_eq!(out[1].re, tx[1].re);
        assert_eq!(out[1].im, tx[1].im);
    }

    #[test]
    fn delay_shifts_impulse() {
        let tx = vec![
            Complex { re: 1.0, im: 0.0 },
            Complex { re: 0.0, im: 0.0 },
            Complex { re: 0.0, im: 0.0 },
        ];

        let paths = vec![Path {
            delay_s: 1.0,
            gain: 1.0,
            doppler_hz: 0.0,
            phase: 0.0,
        }];

        let out = render_samples(&tx, &paths, 1.0, 0.0, 1);
        assert_eq!(out[0].re, 0.0);
        assert_eq!(out[1].re, 1.0);
    }

    // Fuzz the binary decoders with pseudo-random bytes (deterministic Rng) and
    // explicit non-finite float patterns: well-sized binaries must decode
    // without panicking, mis-sized binaries must be rejected. Rust can represent
    // ±inf/NaN floats, so those decode to Ok (the Elixir mirror rejects them
    // because non-finite float terms are unconstructible on that OTP).
    #[test]
    fn decode_complex_fuzz_is_total() {
        let mut rng = Rng::new(0x1234_5678_9abc_def0);
        for len in 0..=64usize {
            let bytes: Vec<u8> = (0..len).map(|_| (rng.next_u64() & 0xff) as u8).collect();
            match decode_complex_bytes(&bytes) {
                Ok(samples) => {
                    assert_eq!(len % 8, 0);
                    assert_eq!(samples.len(), len / 8);
                }
                Err(_) => assert_ne!(len % 8, 0),
            }
        }

        let mut bin = Vec::new();
        bin.extend_from_slice(&f32::INFINITY.to_le_bytes());
        bin.extend_from_slice(&f32::NAN.to_le_bytes());
        let samples = decode_complex_bytes(&bin).expect("non-finite patterns still decode");
        assert!(samples[0].re.is_infinite());
        assert!(samples[0].im.is_nan());
    }

    #[test]
    fn normalize_seed_rejects_negatives_and_masks_u64() {
        assert_eq!(normalize_seed(&BigInt::from(0u8)).ok(), Some(0));
        assert_eq!(normalize_seed(&BigInt::from(u64::MAX)).ok(), Some(u64::MAX));

        let above_u64 = BigInt::from(1u128 << 64) + BigInt::from(7u8);
        assert_eq!(normalize_seed(&above_u64).ok(), Some(7));

        let huge = (BigInt::from(1u8) << 128u32) + BigInt::from(42u8);
        assert_eq!(normalize_seed(&huge).ok(), Some(42));

        assert!(normalize_seed(&BigInt::from(-1i8)).is_err());
    }

    #[test]
    fn validate_sample_rate_matches_the_elixir_range() {
        assert!(validate_sample_rate(1_000.0).is_ok());
        assert!(validate_sample_rate(48_000.0).is_ok());
        assert!(validate_sample_rate(100_000_000.0).is_ok());

        for invalid in [0.0, -1.0, 999.9, 100_000_000.1, f64::NAN, f64::INFINITY] {
            assert!(
                validate_sample_rate(invalid).is_err(),
                "{invalid} must be rejected"
            );
        }
    }

    #[test]
    fn validate_finite_inputs_rejects_non_finite_fields() {
        let ok_tx = [Complex { re: 1.0, im: -0.5 }];
        let ok_paths = [Path {
            delay_s: 0.0,
            gain: 1.0,
            doppler_hz: 0.0,
            phase: 0.0,
        }];
        assert!(validate_finite_inputs(&ok_tx, &ok_paths).is_ok());

        assert!(validate_finite_inputs(
            &[Complex {
                re: f32::NAN,
                im: 0.0
            }],
            &ok_paths
        )
        .is_err());
        assert!(validate_finite_inputs(
            &[Complex {
                re: 0.0,
                im: f32::INFINITY
            }],
            &ok_paths
        )
        .is_err());
        assert!(validate_finite_inputs(
            &ok_tx,
            &[Path {
                delay_s: f64::NAN,
                gain: 1.0,
                doppler_hz: 0.0,
                phase: 0.0
            }]
        )
        .is_err());
        assert!(validate_finite_inputs(
            &ok_tx,
            &[Path {
                delay_s: 0.0,
                gain: f32::INFINITY,
                doppler_hz: 0.0,
                phase: 0.0
            }]
        )
        .is_err());
        assert!(validate_finite_inputs(
            &ok_tx,
            &[Path {
                delay_s: 0.0,
                gain: 1.0,
                doppler_hz: f32::NEG_INFINITY,
                phase: 0.0
            }]
        )
        .is_err());
        assert!(validate_finite_inputs(
            &ok_tx,
            &[Path {
                delay_s: 0.0,
                gain: 1.0,
                doppler_hz: 0.0,
                phase: f64::NAN
            }]
        )
        .is_err());
        assert!(validate_finite_inputs(
            &ok_tx,
            &[Path {
                delay_s: 0.0,
                gain: 1.0,
                doppler_hz: 0.0,
                phase: f64::INFINITY
            }]
        )
        .is_err());
    }

    #[test]
    fn static_phase_rotates_the_path() {
        let tx = vec![Complex { re: 1.0, im: 0.0 }];
        let paths = vec![Path {
            delay_s: 0.0,
            gain: 1.0,
            doppler_hz: 0.0,
            phase: std::f64::consts::FRAC_PI_2,
        }];

        let out = render_samples(&tx, &paths, 1.0, 0.0, 1);
        assert!(out[0].re.abs() < 1.0e-6);
        assert!((out[0].im - 1.0).abs() < 1.0e-6);
    }

    #[test]
    fn decode_paths_fuzz_is_total() {
        let mut rng = Rng::new(0xdead_beef_cafe_f00d);
        for len in 0..=120usize {
            let bytes: Vec<u8> = (0..len).map(|_| (rng.next_u64() & 0xff) as u8).collect();
            match decode_paths_bytes(&bytes) {
                Ok(paths) => {
                    assert_eq!(len % 24, 0);
                    assert_eq!(paths.len(), len / 24);
                }
                Err(_) => assert_ne!(len % 24, 0),
            }
        }
    }
}
