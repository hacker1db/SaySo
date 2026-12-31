//! Phonon-2 on ONNX Runtime: log-mel features, encoder, greedy TDT decoder.

use std::path::Path;
use std::time::{Duration, Instant};

use ort::environment::Environment;
use ort::session::{builder::GraphOptimizationLevel, Session};
use ort::value::{Tensor, TensorRef};

use crate::model;
use crate::tdt::{self, Step};
use crate::vocab::Vocab;
use crate::SAMPLE_RATE;

pub type Error = Box<dyn std::error::Error + Send + Sync>;

/// The model reads up to 35 s in one pass; longer audio must be cut at pauses first.
pub const MAX_SECONDS: usize = 35;
const ENCODER_WIDTH: usize = 1024;
const STATE_SHAPE: [usize; 3] = [2, 1, 640];

/// Where the time of one transcription went.
#[derive(Clone, Copy, Debug, Default)]
pub struct Timings {
    pub features: Duration,
    pub encoder: Duration,
    pub decoder: Duration,
}

impl Timings {
    pub fn total(&self) -> Duration {
        self.features + self.encoder + self.decoder
    }
}

/// Whether the processor has the VNNI instructions. ONNX Runtime's fast 8-bit path overflows without them, and every transcript
/// comes back empty, so `Phonon::load` then asks for its precise path. That path must not be used on every processor: it adds
/// about 7 s to loading and half again to the encoder's time.
pub fn has_vnni() -> bool {
    #[cfg(target_arch = "x86_64")]
    return is_x86_feature_detected!("avx512vnni") || is_x86_feature_detected!("avxvnni");
    #[cfg(not(target_arch = "x86_64"))]
    false
}

/// A loaded model. Loading takes seconds, so the app keeps one for its whole life.
pub struct Phonon {
    features: Session,
    encoder: Session,
    decoder: Session,
    vocab: Vocab,
    _environment: Environment,
}

impl Phonon {
    /// Loads the model from `folder` with the ONNX Runtime library at `runtime`. The caller has already checked both against
    /// their pinned hashes (see `model`). `threads` is the number of processor threads to use, best set to the number of
    /// real cores.
    ///
    /// ONNX Runtime can be set up only once per process, so this works once: after a failure the app has to restart.
    pub fn load(runtime: &Path, folder: &Path, threads: usize) -> Result<Phonon, Error> {
        // Given a bare name, Windows would search other folders and could load a different ONNX Runtime.
        if !runtime.is_absolute() {
            return Err("the path to ONNX Runtime must be absolute".into());
        }
        let environment = ort::init_from(runtime)?.with_name("sayso").with_telemetry(false).build()?;
        let open = |file: &str, threads: usize| -> Result<Session, Error> {
            let mut builder = Session::builder(&environment)?
                .with_optimization_level(GraphOptimizationLevel::Level3)
                .map_err(|e| e.to_string())?
                .with_intra_threads(threads)
                .map_err(|e| e.to_string())?
                // Waiting threads sleep, so SaySo uses no processor time between dictations. Spinning was no faster.
                .with_config_entry("session.intra_op.allow_spinning", "0")
                .map_err(|e| e.to_string())?
                .with_config_entry("session.x64quantprecision", if has_vnni() { "0" } else { "1" })
                .map_err(|e| e.to_string())?;
            Ok(builder.commit_from_file(folder.join(file))?)
        };
        let vocab = std::fs::read_to_string(folder.join(model::VOCAB))?;
        Ok(Phonon {
            features: open(model::FEATURES, 1)?,
            encoder: open(model::ENCODER, threads)?,
            // Its steps are small: a second thread cut their time from 186 to 115 ms, and four threads were slower.
            decoder: open(model::DECODER, threads.min(2))?,
            vocab: Vocab::parse(&vocab).ok_or("vocab.txt is not a Phonon-2 vocabulary")?,
            _environment: environment,
        })
    }

    /// Transcribes mono 16 kHz audio of at most `MAX_SECONDS`.
    pub fn transcribe(&mut self, samples: &[f32]) -> Result<(String, Timings), Error> {
        if samples.len() > MAX_SECONDS * SAMPLE_RATE {
            return Err(format!("at most {MAX_SECONDS} s of audio per call").into());
        }
        // One such sample would spread through the whole clip and come back as an empty transcript.
        if !samples.iter().all(|s| s.is_finite()) {
            return Err("the audio is damaged".into());
        }
        let mut timings = Timings::default();
        if samples.len() < SAMPLE_RATE / 10 {
            return Ok((String::new(), timings)); // under 100 ms there is no word to find
        }

        let started = Instant::now();
        let count = [samples.len() as i64];
        let features = self.features.run(ort::inputs![
            "waveforms" => TensorRef::from_array_view(([1, samples.len()], samples))?,
            "waveforms_lens" => TensorRef::from_array_view(([1usize], &count[..]))?,
        ])?;
        timings.features = started.elapsed();

        let started = Instant::now();
        let encoded = self.encoder.run(ort::inputs![
            "audio_signal" => &features["features"],
            "length" => &features["features_lens"],
        ])?;
        timings.encoder = started.elapsed();

        let started = Instant::now();
        let (shape, frames) = encoded["outputs"].try_extract_tensor::<f32>()?;
        let stride = match shape[..] {
            [1, width, stride] if width == ENCODER_WIDTH as i64 => stride as usize,
            _ => return Err(format!("unexpected encoder output {shape:?}").into()),
        };
        let valid = encoded["encoded_lengths"].try_extract_tensor::<i64>()?.1.first().copied().unwrap_or(0);
        let valid = (valid.max(0) as usize).min(stride);
        let mut network = Network::new(&mut self.decoder, frames, stride)?;
        let tokens = tdt::decode(&mut network, valid)?;
        timings.decoder = started.elapsed();
        Ok((self.vocab.text(&tokens), timings))
    }
}

/// The prediction and joint networks over one encoder output, `[ENCODER_WIDTH][stride]` in row-major order.
struct Network<'a> {
    session: &'a mut Session,
    frames: &'a [f32],
    stride: usize,
    frame: Vec<f32>,
    state: [Tensor<f32>; 2],
    next: Option<[Tensor<f32>; 2]>,
}

impl<'a> Network<'a> {
    fn new(session: &'a mut Session, frames: &'a [f32], stride: usize) -> Result<Self, Error> {
        let zero = || Tensor::from_array((STATE_SHAPE, vec![0f32; STATE_SHAPE.iter().product()]));
        Ok(Network { session, frames, stride, frame: vec![0.0; ENCODER_WIDTH], state: [zero()?, zero()?], next: None })
    }
}

impl Step for Network<'_> {
    type Error = Error;

    fn score(&mut self, frame: usize, previous: i32, scores: &mut Vec<f32>) -> Result<(), Error> {
        for (i, value) in self.frame.iter_mut().enumerate() {
            *value = self.frames[i * self.stride + frame];
        }
        let mut out = self.session.run(ort::inputs![
            "encoder_outputs" => TensorRef::from_array_view(([1, ENCODER_WIDTH, 1], &self.frame[..]))?,
            "targets" => TensorRef::from_array_view(([1usize, 1], &[previous][..]))?,
            "target_length" => TensorRef::from_array_view(([1usize], &[1i32][..]))?,
            "input_states_1" => &self.state[0],
            "input_states_2" => &self.state[1],
        ])?;
        let values = out["outputs"].try_extract_tensor::<f32>()?.1;
        if values.len() != tdt::TOKENS + tdt::DURATIONS {
            return Err(format!("unexpected decoder output of {} scores", values.len()).into());
        }
        scores.clear();
        scores.extend_from_slice(values);
        let mut take = |name: &str| -> Result<Tensor<f32>, Error> {
            Ok(out.remove(name).ok_or("the decoder returned no state")?.downcast().map_err(|e| e.to_string())?)
        };
        self.next = Some([take("output_states_1")?, take("output_states_2")?]);
        Ok(())
    }

    fn accept(&mut self) {
        if let Some(next) = self.next.take() {
            self.state = next;
        }
    }
}
