//! Reads the 16 kHz mono 16-bit WAV files the benchmark uses. The app itself records from the microphone.

use crate::SAMPLE_RATE;

pub fn parse(bytes: &[u8]) -> Result<Vec<f32>, &'static str> {
    if bytes.len() < 12 || &bytes[..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err("not a WAV file");
    }
    let (mut at, mut format_ok) = (12, false);
    while let Some(header) = bytes.get(at..at + 8) {
        let size = u32::from_le_bytes(header[4..8].try_into().unwrap()) as usize;
        let body = &bytes[at + 8..(at + 8).saturating_add(size).min(bytes.len())];
        match &header[..4] {
            b"fmt " if body.len() >= 16 => {
                let u16_at = |i: usize| u16::from_le_bytes([body[i], body[i + 1]]);
                let rate = u32::from_le_bytes(body[4..8].try_into().unwrap()) as usize;
                format_ok = u16_at(0) == 1 && u16_at(2) == 1 && rate == SAMPLE_RATE && u16_at(14) == 16;
            }
            b"data" if !format_ok => return Err("expected 16 kHz mono 16-bit PCM"),
            b"data" => {
                return Ok(body.as_chunks::<2>().0.iter().map(|b| i16::from_le_bytes(*b) as f32 / 32768.0).collect());
            }
            _ => {}
        }
        at = at.saturating_add(8).saturating_add(size).saturating_add(size & 1);
        // chunks are padded to even sizes
    }
    Err("no audio data")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wav(rate: u32, extra: &[u8]) -> Vec<u8> {
        let mut out = b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0\x01\0\x01\0".to_vec();
        out.extend(rate.to_le_bytes());
        out.extend((rate * 2).to_le_bytes());
        out.extend([2, 0, 16, 0]);
        out.extend(extra);
        out.extend(b"data\x04\0\0\0\x00\x40\x00\xc0");
        out
    }

    #[test]
    fn reads_samples_and_skips_other_chunks() {
        assert_eq!(parse(&wav(16_000, b"")).unwrap(), [0.5, -0.5]);
        assert_eq!(parse(&wav(16_000, b"LIST\x03\0\0\0abc\0")).unwrap(), [0.5, -0.5]);
    }

    #[test]
    fn rejects_other_formats_and_junk() {
        assert!(parse(&wav(44_100, b"")).is_err());
        assert!(parse(b"").is_err());
        assert!(parse(b"RIFF\0\0\0\0WAVEdata\xff\xff\xff\xff").is_err());
    }
}
