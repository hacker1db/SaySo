//! Speech-to-text for SaySo on Windows: Phonon-2 through ONNX Runtime. Audio never leaves the computer.
//!
//! Nothing here calls Windows, so the crate builds and its tests run on any platform.
#![forbid(unsafe_code)]

pub mod model;
pub mod phonon;
pub mod tdt;
pub mod vocab;
pub mod wav;

pub use phonon::{has_vnni, Error, Phonon, Timings};

/// Samples per second of all audio in this crate (mono, f32).
pub const SAMPLE_RATE: usize = 16_000;
