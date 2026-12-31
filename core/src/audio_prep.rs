//! Audio preparation for 16 kHz mono float32 speech samples.
//!
//! Pure safe Rust (`#[forbid(unsafe_code)]`), structured for LLVM auto-vectorization
//! (NEON on Apple Silicon / SSE-AVX on x86_64) and zero heap allocation in hot paths
//! when callers provide output buffers.

pub const RATE: usize = 16_000;
pub const FRAME_SAMPLES: usize = 480; // 30 ms
pub const FRAME_SECONDS: f64 = 0.03;
pub const PAD_FRAMES: usize = 7; // 210 ms
pub const LONG_PAUSE_FRAMES: usize = 27; // > 800 ms
pub const KEPT_PAUSE_FRAMES: usize = 10; // 300 ms
pub const MIN_CUT_PAUSE_FRAMES: usize = 10; // 300 ms
pub const ABSOLUTE_FLOOR: f32 = 0.004; // ~ -48 dBFS RMS
pub const MIN_SPEECH_PEAK: f32 = 0.01; // ~ -40 dBFS RMS
pub const TARGET_DBFS: f32 = -23.0;
pub const MAX_GAIN_DB: f32 = 18.0;

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub struct Options {
    pub enabled: bool,
    pub trim_silence: bool,
    pub normalize: bool,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            enabled: true,
            trim_silence: true,
            normalize: true,
        }
    }
}

/// One-pole DC-blocking high-pass filter: `y[n] = x[n] - x[n-1] + r * y[n-1]`.
#[repr(C)]
#[derive(Copy, Clone, Debug)]
pub struct HighPass {
    pub r: f32,
    pub x1: f32,
    pub y1: f32,
}

impl Default for HighPass {
    fn default() -> Self {
        Self::new(0.985)
    }
}

impl HighPass {
    pub const fn new(r: f32) -> Self {
        Self {
            r,
            x1: 0.0,
            y1: 0.0,
        }
    }

    /// Processes `samples` in place using 4-way algebraic lookahead to break the
    /// serial IIR dependency chain (`y[n]` depends on `y[n-4]` via `r^4`),
    /// achieving ~4x throughput while matching scalar recurrence within < 1e-6.
    pub fn process(&mut self, samples: &mut [f32]) {
        let r = self.r;
        let r2 = r * r;
        let r3 = r2 * r;
        let r4 = r2 * r2;

        let mut x_prev = self.x1;
        let mut y_prev = self.y1;

        let (chunks, rem) = samples.as_chunks_mut::<4>();
        for chunk in chunks {
            let x0 = chunk[0];
            let x1 = chunk[1];
            let x2 = chunk[2];
            let x3 = chunk[3];

            let d0 = x0 - x_prev;
            let d1 = x1 - x0;
            let d2 = x2 - x1;
            let d3 = x3 - x2;

            // Prefix response with zero initial state (independent of y_prev).
            let c1 = d1 + r * d0;
            let c2 = d2 + r * c1;
            let c3 = (d3 + r * d2) + r2 * c1;

            chunk[0] = d0 + r * y_prev;
            chunk[1] = c1 + r2 * y_prev;
            chunk[2] = c2 + r3 * y_prev;
            let y3 = c3 + r4 * y_prev;
            chunk[3] = y3;

            x_prev = x3;
            y_prev = y3;
        }

        for s in rem {
            let x = *s;
            let y = (x - x_prev) + r * y_prev;
            *s = y;
            x_prev = x;
            y_prev = y;
        }

        self.x1 = x_prev;
        self.y1 = y_prev;
    }
}

/// Computes RMS of one 480-sample (or arbitrary-length) frame using 8-way unrolled accumulators
/// for clean NEON/SSE auto-vectorization.
#[inline]
pub fn frame_rms(frame: &[f32]) -> f32 {
    if frame.is_empty() {
        return 0.0;
    }
    let mut s0 = 0.0f32;
    let mut s1 = 0.0f32;
    let mut s2 = 0.0f32;
    let mut s3 = 0.0f32;
    let mut s4 = 0.0f32;
    let mut s5 = 0.0f32;
    let mut s6 = 0.0f32;
    let mut s7 = 0.0f32;

    let (chunks, rem) = frame.as_chunks::<8>();
    for c in chunks {
        s0 += c[0] * c[0];
        s1 += c[1] * c[1];
        s2 += c[2] * c[2];
        s3 += c[3] * c[3];
        s4 += c[4] * c[4];
        s5 += c[5] * c[5];
        s6 += c[6] * c[6];
        s7 += c[7] * c[7];
    }
    for &x in rem {
        s0 += x * x;
    }
    let sum = ((s0 + s1) + (s2 + s3)) + ((s4 + s5) + (s6 + s7));
    (sum / (frame.len() as f32)).sqrt()
}

/// Writes the RMS of each complete 30 ms frame into `out`.
/// Returns the number of frames written (`min(samples.len() / FRAME_SAMPLES, out.len())`).
pub fn frame_energies_into(samples: &[f32], out: &mut [f32]) -> usize {
    let (chunks, _) = samples.as_chunks::<FRAME_SAMPLES>();
    let frames = chunks.len().min(out.len());
    for (slot, chunk) in out[..frames].iter_mut().zip(chunks) {
        *slot = frame_rms(chunk);
    }
    frames
}

pub fn frame_energies(samples: &[f32]) -> Vec<f32> {
    let frames = samples.len() / FRAME_SAMPLES;
    let mut out = vec![0.0f32; frames];
    frame_energies_into(samples, &mut out);
    out
}

/// Loudest 30 ms window RMS (including a trailing partial frame), matching `LocalTranscriber.peakLevel`.
pub fn peak_level(samples: &[f32]) -> f32 {
    let (chunks, rem) = samples.as_chunks::<FRAME_SAMPLES>();
    let mut peak = 0.0f32;
    for c in chunks {
        peak = peak.max(frame_rms(c));
    }
    if !rem.is_empty() {
        peak = peak.max(frame_rms(rem));
    }
    peak
}

/// Adaptive speech energy threshold, or `None` when no frame reaches `MIN_SPEECH_PEAK`.
pub fn speech_threshold(energies: &[f32]) -> Option<f32> {
    if energies.is_empty() {
        return None;
    }
    let mut peak = f32::NEG_INFINITY;
    for &e in energies {
        if e > peak {
            peak = e;
        }
    }
    if peak.is_nan() || peak < MIN_SPEECH_PEAK {
        return None;
    }

    let n = energies.len();
    let noise_idx = (((n - 1) as f64) * 0.1) as usize;
    let loud_idx = (((n - 1) as f64) * 0.95) as usize;

    let mut scratch = energies.to_vec();
    let (_, noise_ref, upper) = scratch.select_nth_unstable_by(noise_idx, f32::total_cmp);
    let noise = *noise_ref;
    let loud = if loud_idx == noise_idx {
        noise
    } else {
        let rel = loud_idx - noise_idx - 1;
        *upper.select_nth_unstable_by(rel, f32::total_cmp).1
    };

    Some(ABSOLUTE_FLOOR.max((noise * 3.2).min(loud.max(MIN_SPEECH_PEAK) * 0.08)))
}

/// Per-frame speech mask (`1` = speech, `0` = quiet), dropping isolated 1-frame blips
/// and widening each surviving speech frame by `hangover` frames on both sides.
pub fn speech_mask_bytes(energies: &[f32], hangover: usize) -> Vec<u8> {
    let n = energies.len();
    let Some(threshold) = speech_threshold(energies) else {
        return vec![0u8; n];
    };
    let mut mask = vec![0u8; n];
    for (m, &e) in mask.iter_mut().zip(energies) {
        *m = u8::from(e > threshold);
    }
    // Drop isolated single frames.
    for i in 0..n {
        if mask[i] != 0 {
            let before = i > 0 && mask[i - 1] != 0;
            let after = i + 1 < n && mask[i + 1] != 0;
            if !before && !after {
                mask[i] = 0;
            }
        }
    }
    if hangover == 0 {
        return mask;
    }
    let mut wide = mask.clone();
    for (i, &v) in mask.iter().enumerate() {
        if v != 0 {
            let lo = i.saturating_sub(hangover);
            let hi = (i + hangover).min(n - 1);
            wide[lo..=hi].fill(1);
        }
    }
    wide
}

pub fn has_speech(energies: &[f32]) -> bool {
    let mask = speech_mask_bytes(energies, 0);
    mask.iter().filter(|&&b| b != 0).count() >= 5
}

/// Sample range `[lower, upper)` to keep: 210 ms pad around speech, dropping a short stop-key click at the tail.
pub fn trim_range(energies: &[f32], count: usize) -> Option<(usize, usize)> {
    let mask = speech_mask_bytes(energies, 0);
    let first = mask.iter().position(|&b| b != 0)?;
    let mut last = mask.iter().rposition(|&b| b != 0)?;

    let mut run_start = last;
    while run_start > 0 && mask[run_start - 1] != 0 {
        run_start -= 1;
    }
    if last - run_start < 4 && energies.len() - 1 - last <= 17 {
        if let Some(previous) = mask[..run_start].iter().rposition(|&b| b != 0) {
            if run_start - previous > 10 {
                last = previous;
            }
        }
    }

    let lower = first.saturating_sub(PAD_FRAMES) * FRAME_SAMPLES;
    let upper = count.min((last + 1 + PAD_FRAMES) * FRAME_SAMPLES);
    if lower < upper {
        Some((lower, upper))
    } else {
        None
    }
}

/// Shortens pauses > 800 ms between speech frames to 300 ms, writing into `out` (`out.len() >= samples.len()`).
/// Returns the number of samples written.
pub fn compact_into(samples: &[f32], mask: &[u8], out: &mut [f32]) -> usize {
    let frames = mask.len().min(samples.len() / FRAME_SAMPLES);
    let Some(first_speech) = mask.iter().position(|&b| b != 0) else {
        let len = samples.len();
        out[..len].copy_from_slice(samples);
        return len;
    };

    let mut written = 0usize;
    let mut f = 0usize;
    let mut copy_from = 0usize;
    while f < frames {
        if mask[f] != 0 || f <= first_speech {
            f += 1;
            continue;
        }
        let mut end = f;
        while end < frames && mask[end] == 0 {
            end += 1;
        }
        if end < frames && end - f > LONG_PAUSE_FRAMES {
            let half = KEPT_PAUSE_FRAMES / 2;
            let src = &samples[copy_from * FRAME_SAMPLES..(f + half) * FRAME_SAMPLES];
            out[written..written + src.len()].copy_from_slice(src);
            written += src.len();
            copy_from = end - half;
        }
        f = end;
    }
    let tail = &samples[copy_from * FRAME_SAMPLES..];
    out[written..written + tail.len()].copy_from_slice(tail);
    written += tail.len();
    written
}

/// Plans where to cut the next chunk (sample offset), or `None` to keep buffering.
pub fn plan_cut(energies: &[f32], min_seconds: f64, max_seconds: f64) -> Option<usize> {
    let min_frames = (min_seconds / FRAME_SECONDS) as usize;
    let max_frames = (max_seconds / FRAME_SECONDS) as usize;
    if energies.len() < min_frames || min_frames >= max_frames {
        return None;
    }
    if speech_threshold(energies).is_none() {
        return Some(energies.len().min(max_frames) * FRAME_SAMPLES);
    }
    let mask = speech_mask_bytes(energies, 0);
    let end = energies.len().min(max_frames);
    let mut best: Option<(usize, usize)> = None; // (length, mid)
    let mut f = min_frames;
    while f < end {
        if mask[f] != 0 {
            f += 1;
            continue;
        }
        let mut start = f;
        while start > 0 && mask[start - 1] == 0 {
            start -= 1;
        }
        let mut stop = f;
        while stop < energies.len() && mask[stop] == 0 {
            stop += 1;
        }
        let length = stop - start;
        if length >= MIN_CUT_PAUSE_FRAMES {
            let mid = ((start + stop) / 2).max(min_frames).min(end);
            if best.is_none_or(|(best_len, _)| length > best_len) {
                best = Some((length, mid));
            }
        }
        f = stop;
    }
    if let Some((_, mid)) = best {
        return Some(mid * FRAME_SAMPLES);
    }
    if energies.len() < max_frames {
        return None;
    }
    let mut quietest = min_frames;
    let mut min_val = energies[min_frames];
    for (idx, &val) in energies[min_frames..max_frames].iter().enumerate() {
        if val < min_val {
            min_val = val;
            quietest = min_frames + idx;
        }
    }
    Some(quietest.max(1) * FRAME_SAMPLES)
}

pub fn ends_in_pause(energies: &[f32], frames: usize) -> bool {
    if energies.len() < frames {
        return false;
    }
    let mask = speech_mask_bytes(energies, 0);
    !mask[mask.len() - frames..].iter().any(|&b| b != 0)
}

/// Vectorization-friendly absolute peak finder.
#[inline]
fn max_abs(samples: &[f32]) -> f32 {
    let mut m0 = 0.0f32;
    let mut m1 = 0.0f32;
    let mut m2 = 0.0f32;
    let mut m3 = 0.0f32;
    let (chunks, rem) = samples.as_chunks::<4>();
    for c in chunks {
        m0 = m0.max(c[0].abs());
        m1 = m1.max(c[1].abs());
        m2 = m2.max(c[2].abs());
        m3 = m3.max(c[3].abs());
    }
    for &x in rem {
        m0 = m0.max(x.abs());
    }
    m0.max(m1).max(m2.max(m3))
}

/// Linear gain bringing speech RMS toward -23 dBFS (never < 1, at most +18 dB, peak <= 0.98).
pub fn normalization_gain(samples: &[f32], energies: &[f32]) -> f32 {
    let mask = speech_mask_bytes(energies, 0);
    let mut sum = 0.0f32;
    let mut n = 0usize;
    for (&e, &m) in energies.iter().zip(mask.iter()) {
        if m != 0 {
            sum += e * e;
            n += 1;
        }
    }
    if n == 0 {
        return 1.0;
    }
    let rms = (sum / (n as f32)).sqrt();
    let db = (TARGET_DBFS - 20.0 * rms.max(1e-9).log10()).clamp(0.0, MAX_GAIN_DB);
    let mut gain = 10.0f32.powf(db / 20.0);
    let peak = max_abs(samples);
    if peak > 0.0 {
        gain = gain.min((0.98 / peak).max(1.0));
    }
    gain
}

#[inline]
pub fn apply_gain_in_place(samples: &mut [f32], gain: f32) {
    if gain == 1.0 {
        return;
    }
    for s in samples {
        *s *= gain;
    }
}

/// Prepares one chunk (trim, compact, normalize) into caller-provided `out` (`out.len() >= samples.len()`).
/// Returns `Some(written_len)` when speech is present, or `None` when the chunk has no speech.
pub fn prepare_into(
    samples: &[f32],
    known_energies: Option<&[f32]>,
    options: Options,
    out: &mut [f32],
) -> Option<usize> {
    let computed_energies;
    let energies: &[f32] = match known_energies {
        Some(e) => e,
        None => {
            computed_energies = frame_energies(samples);
            &computed_energies
        }
    };
    if !has_speech(energies) {
        return None;
    }

    let (written, reuse_energies) = if options.trim_silence {
        if let Some((lower, upper)) = trim_range(energies, samples.len()) {
            let f0 = lower / FRAME_SAMPLES;
            let f1 = energies.len().min(upper.div_ceil(FRAME_SAMPLES));
            let mask = speech_mask_bytes(energies, 2);
            let slice_end = f0.max(f1);
            let w = compact_into(&samples[lower..upper], &mask[f0..slice_end], out);
            (w, false)
        } else {
            out[..samples.len()].copy_from_slice(samples);
            (samples.len(), true)
        }
    } else {
        out[..samples.len()].copy_from_slice(samples);
        (samples.len(), true)
    };

    if options.normalize {
        let out_slice = &mut out[..written];
        let gain = if reuse_energies {
            normalization_gain(out_slice, energies)
        } else {
            let out_e = frame_energies(out_slice);
            normalization_gain(out_slice, &out_e)
        };
        apply_gain_in_place(out_slice, gain);
    }

    Some(written)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gen_audio(seconds: f64) -> Vec<f32> {
        let mut seed: u32 = 12345;
        let n = (seconds * 16_000.0) as usize;
        (0..n)
            .map(|i| {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let noise = ((seed >> 8) as f32 / (1u32 << 24) as f32 * 2.0 - 1.0) * 0.0005;
                let t = i as f32 / 16_000.0;
                noise + 0.1 * (2.0 * std::f32::consts::PI * 300.0 * t).sin() + 0.2
            })
            .collect()
    }

    #[test]
    fn highpass_matches_scalar_within_1e6() {
        let src = gen_audio(2.0);
        let mut fast = src.clone();
        let mut hp = HighPass::default();
        hp.process(&mut fast);

        // Reference scalar recurrence
        let mut ref_out = src.clone();
        let mut x1 = 0.0f32;
        let mut y1 = 0.0f32;
        for s in &mut ref_out {
            let x = *s;
            let y = x - x1 + 0.985 * y1;
            *s = y;
            x1 = x;
            y1 = y;
        }

        let max_err = fast
            .iter()
            .zip(ref_out.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0f32, f32::max);
        assert!(max_err < 1e-6, "max_err was {max_err}");
    }

    #[test]
    fn streaming_highpass_matches_one_shot() {
        let src = gen_audio(1.0);
        let mut oneshot = src.clone();
        HighPass::default().process(&mut oneshot);

        let mut streaming = HighPass::default();
        let mut a = src[..1003].to_vec();
        let mut b = src[1003..].to_vec();
        streaming.process(&mut a);
        streaming.process(&mut b);
        a.extend_from_slice(&b);

        let max_err = a
            .iter()
            .zip(oneshot.iter())
            .map(|(x, y)| (x - y).abs())
            .fold(0.0f32, f32::max);
        assert!(max_err < 1e-6, "streaming max_err was {max_err}");
    }
}
