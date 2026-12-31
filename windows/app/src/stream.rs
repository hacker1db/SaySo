//! Turns live audio into transcription jobs while the user is still talking, and joins the results.
//!
//! Two things shorten the wait after stopping:
//! - Long dictations are cut at pauses 8 to 20 s apart, so only the last piece is left at the end.
//! - At every pause of 300 ms the audio so far is transcribed on a guess that the user is finished. If they stop without saying
//!   more, that result is the answer. If they go on, it is dropped, so a sentence is never split to gain speed.

use std::collections::HashMap;

use sayso_core::audio_prep::{self, FRAME_SAMPLES, MIN_CUT_PAUSE_FRAMES};
use sayso_core::text_cleanup;

const MIN_CHUNK_SECONDS: f64 = 8.0;
const MAX_CHUNK_SECONDS: f64 = 20.0;

/// One piece of audio for the speech engine. The answer comes back through `Stream::result` with the same `id`.
pub struct Job {
    pub id: usize,
    pub audio: Vec<f32>,
}

/// How a transcript is edited before pasting.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Cleanup {
    /// Remove "um", repeats and false starts, and apply spoken corrections.
    pub tidy: bool,
    /// One `spoken => written` rule per line.
    pub custom_words: String,
}

impl Cleanup {
    fn apply(&self, text: &str) -> String {
        let text = if self.tidy { text_cleanup::corrections(&text_cleanup::tidy(text)) } else { text.to_string() };
        text_cleanup::apply_custom_words(&text, &self.custom_words)
    }
}

/// A transcription of everything so far, made in case the user was finished.
struct Guess {
    id: usize,
    kept: Kept,
}

/// What preparing the pending audio keeps: the trimmed range, and which frames in it count as speech. Frames are judged against
/// the room's noise, so a longer pause can turn an earlier quiet word into speech. Two equal values mean the same words went in.
#[derive(PartialEq, Eq)]
struct Kept {
    range: (usize, usize),
    speech: Vec<u8>,
}

pub struct Stream {
    cleanup: Cleanup,
    filter: audio_prep::HighPass,
    /// Audio not yet committed to a job, and the loudness of each of its complete 30 ms frames.
    pending: Vec<f32>,
    energies: Vec<f32>,
    guess: Option<Guess>,
    next_id: usize,
    /// Ids whose text makes up the transcript, in order.
    committed: Vec<usize>,
    results: HashMap<usize, Result<String, String>>,
    finished: bool,
}

impl Stream {
    pub fn new(cleanup: Cleanup) -> Self {
        Stream {
            cleanup,
            filter: audio_prep::HighPass::default(),
            pending: Vec::new(),
            energies: Vec::new(),
            guess: None,
            next_id: 0,
            committed: Vec::new(),
            results: HashMap::new(),
            finished: false,
        }
    }

    /// Adds microphone audio. `engine_idle` says whether a guess would run at once; guesses never queue behind other work.
    pub fn push(&mut self, samples: &[f32], engine_idle: bool) -> Option<Job> {
        let start = self.pending.len();
        self.pending.extend_from_slice(samples);
        self.filter.process(&mut self.pending[start..]);
        let known = self.energies.len();
        self.energies.extend(audio_prep::frame_energies(&self.pending[known * FRAME_SAMPLES..]));
        if self.energies.len() == known {
            return None;
        }
        if let Some(cut) = audio_prep::plan_cut(&self.energies, MIN_CHUNK_SECONDS, MAX_CHUNK_SECONDS) {
            // A current guess holds all speech so far, and what is left after the cut is quiet.
            let job = if self.commit_guess() { None } else { self.commit(cut) };
            self.pending.drain(..cut);
            self.energies.drain(..cut / FRAME_SAMPLES);
            self.guess = None;
            return job;
        }
        if !engine_idle || self.guess_is_current() || !audio_prep::ends_in_pause(&self.energies, MIN_CUT_PAUSE_FRAMES) {
            return None;
        }
        let end = self.energies.len() * FRAME_SAMPLES;
        let job = self.job(end)?;
        self.guess = self.kept().map(|kept| Guess { id: job.id, kept });
        Some(job)
    }

    /// The user stopped. Returns the last job, if the audio left over needs one.
    pub fn finish(&mut self) -> Option<Job> {
        self.finished = true;
        if self.commit_guess() {
            return None;
        }
        self.commit(self.pending.len())
    }

    /// Records the engine's answer to a job.
    pub fn result(&mut self, id: usize, text: Result<String, String>) {
        self.results.insert(id, text);
    }

    /// The cleaned transcript, once the user has stopped and every piece is back. An error comes with whatever text did
    /// succeed, so one failed piece does not throw the others away.
    pub fn transcript(&self) -> Option<(String, Option<String>)> {
        if !self.finished {
            return None;
        }
        let (mut parts, mut error) = (Vec::new(), None);
        for id in &self.committed {
            match self.results.get(id)? {
                Ok(text) => parts.push(self.cleanup.apply(text)),
                Err(e) => error = error.or(Some(e.clone())),
            }
        }
        let parts: Vec<&str> = parts.iter().map(String::as_str).collect();
        Some((text_cleanup::join(&parts), error))
    }

    /// Whether transcribing again now would be given the same words as the last guess.
    fn guess_is_current(&self) -> bool {
        self.guess.as_ref().is_some_and(|guess| self.kept().is_some_and(|now| now == guess.kept))
    }

    /// Makes a current guess part of the transcript. Returns false if there is none.
    fn commit_guess(&mut self) -> bool {
        let current = self.guess_is_current();
        if current {
            self.committed.extend(self.guess.take().map(|g| g.id));
        }
        current
    }

    fn kept(&self) -> Option<Kept> {
        let range = audio_prep::trim_range(&self.energies, self.pending.len())?;
        let mut speech = audio_prep::speech_mask_bytes(&self.energies, 0);
        speech.truncate(range.1.div_ceil(FRAME_SAMPLES));
        Some(Kept { range, speech })
    }

    fn commit(&mut self, end: usize) -> Option<Job> {
        let job = self.job(end)?;
        self.committed.push(job.id);
        Some(job)
    }

    /// A job for `pending[..end]`, or nothing when it holds no speech.
    fn job(&mut self, end: usize) -> Option<Job> {
        let energies = &self.energies[..(end / FRAME_SAMPLES).min(self.energies.len())];
        let mut audio = vec![0.0; end];
        let length = audio_prep::prepare_into(&self.pending[..end], Some(energies), Default::default(), &mut audio)?;
        audio.truncate(length);
        let id = self.next_id;
        self.next_id += 1;
        Some(Job { id, audio })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const RATE: usize = audio_prep::RATE;

    /// Loud tone for speech, faint noise for quiet.
    fn audio(seconds: f64, speech: bool) -> Vec<f32> {
        let level = if speech { 0.2 } else { 0.0005 };
        (0..(seconds * RATE as f64) as usize).map(|i| (i as f32 * 0.2).sin() * level).collect()
    }

    /// Feeds audio in 10 ms packets, as the microphone does.
    fn feed(stream: &mut Stream, samples: &[f32], idle: bool) -> Vec<Job> {
        samples.chunks(RATE / 100).filter_map(|c| stream.push(c, idle)).collect()
    }

    fn stream() -> Stream {
        Stream::new(Cleanup { tidy: true, custom_words: String::new() })
    }

    #[test]
    fn stopping_after_a_pause_needs_no_new_work() {
        let mut s = stream();
        let mut jobs = feed(&mut s, &audio(0.5, false), true);
        jobs.extend(feed(&mut s, &audio(3.0, true), true));
        assert!(jobs.is_empty(), "no guess while the user is talking");
        let jobs = feed(&mut s, &audio(0.6, false), true);
        assert_eq!(jobs.len(), 1, "one guess per pause");
        assert!(s.finish().is_none());
        assert_eq!(s.transcript(), None, "the guess is still running");
        s.result(jobs[0].id, Ok("um hello there".into()));
        assert_eq!(s.transcript(), Some(("Hello there".into(), None)));
    }

    /// A longer pause lowers the measured room noise, and an opening word that was too quiet to count becomes speech.
    #[test]
    fn a_quiet_first_word_is_not_lost() {
        let level = |seconds: f64, level: f32| -> Vec<f32> {
            (0..(seconds * RATE as f64) as usize).map(|i| (i as f32 * 0.2).sin() * level * std::f32::consts::SQRT_2).collect()
        };
        let mut s = stream();
        let clip = [level(0.6, 0.015), level(3.0, 0.25), level(0.6, 0.0005)].concat();
        let mut jobs = feed(&mut s, &clip, true);
        jobs.extend(s.finish());
        let mut fresh = stream();
        feed(&mut fresh, &clip, false);
        assert_eq!(jobs.last().unwrap().audio.len(), fresh.finish().unwrap().audio.len());
    }

    #[test]
    fn a_cut_uses_the_guess_instead_of_repeating_it() {
        let mut s = stream();
        feed(&mut s, &audio(0.5, false), true);
        feed(&mut s, &audio(7.0, true), true);
        let jobs = feed(&mut s, &audio(1.0, false), true);
        assert_eq!(jobs.len(), 1);
        assert!(s.finish().is_none());
        s.result(jobs[0].id, Ok("once".into()));
        assert_eq!(s.transcript(), Some(("Once".into(), None)));
    }

    #[test]
    fn talking_on_drops_the_guess() {
        let mut s = stream();
        feed(&mut s, &audio(0.5, false), true);
        feed(&mut s, &audio(2.0, true), true);
        let guess = feed(&mut s, &audio(0.5, false), true).pop().unwrap();
        feed(&mut s, &audio(1.0, true), true);
        let last = s.finish().expect("the new speech needs a job");
        assert!(last.audio.len() > guess.audio.len());
        s.result(guess.id, Ok("wrong".into()));
        s.result(last.id, Ok("right".into()));
        assert_eq!(s.transcript(), Some(("Right".into(), None)));
    }

    #[test]
    fn no_guess_while_the_engine_is_busy() {
        let mut s = stream();
        feed(&mut s, &audio(0.5, false), false);
        feed(&mut s, &audio(2.0, true), false);
        assert!(feed(&mut s, &audio(0.5, false), false).is_empty());
        assert!(s.finish().is_some());
    }

    #[test]
    fn long_dictations_are_cut_at_a_pause_and_joined_in_order() {
        let mut s = stream();
        feed(&mut s, &audio(0.5, false), false);
        feed(&mut s, &audio(9.0, true), false);
        let first = feed(&mut s, &audio(0.6, false), false);
        assert_eq!(first.len(), 1);
        feed(&mut s, &audio(2.0, true), false);
        let last = s.finish().unwrap();
        assert!(last.audio.len() < 3 * RATE, "only the end is left");
        s.result(last.id, Ok("And then home.".into()));
        s.result(first[0].id, Ok("We went to the store".into()));
        assert_eq!(s.transcript(), Some(("We went to the store and then home.".into(), None)));
    }

    #[test]
    fn speech_without_pauses_is_still_cut() {
        let mut s = stream();
        feed(&mut s, &audio(0.5, false), false);
        let jobs = feed(&mut s, &audio(25.0, true), false);
        assert_eq!(jobs.len(), 1);
        assert!(jobs[0].audio.len() <= 20 * RATE);
    }

    #[test]
    fn silence_gives_an_empty_transcript() {
        let mut s = stream();
        assert!(feed(&mut s, &audio(30.0, false), true).is_empty());
        assert!(s.finish().is_none());
        assert_eq!(s.transcript(), Some((String::new(), None)));
        let mut empty = stream();
        assert!(empty.finish().is_none());
        assert_eq!(empty.transcript(), Some((String::new(), None)));
    }

    #[test]
    fn a_failed_piece_keeps_the_rest() {
        let mut s = stream();
        feed(&mut s, &audio(0.5, false), false);
        feed(&mut s, &audio(9.0, true), false);
        let first = feed(&mut s, &audio(0.6, false), false).pop().unwrap();
        feed(&mut s, &audio(2.0, true), false);
        let last = s.finish().unwrap();
        s.result(first.id, Err("out of memory".into()));
        s.result(last.id, Ok("the end".into()));
        assert_eq!(s.transcript(), Some(("The end".into(), Some("out of memory".into()))));
    }
}
