//! Greedy Token-and-Duration Transducer decoding, separate from the network that scores each step.

pub const BLANK: i32 = 8192;
/// Scores per step: 8,192 pieces plus blank, then five durations (0 to 4 encoder frames).
pub const TOKENS: usize = BLANK as usize + 1;
pub const DURATIONS: usize = 5;
/// Most tokens taken on one encoder frame, so a bad score can never loop forever.
pub const MAX_TOKENS_PER_FRAME: usize = 10;

/// The prediction and joint networks.
pub trait Step {
    type Error;
    /// Scores the token after `previous` at encoder frame `frame`. `scores` holds `TOKENS + DURATIONS` values on return.
    fn score(&mut self, frame: usize, previous: i32, scores: &mut Vec<f32>) -> Result<(), Self::Error>;
    /// Keeps the network state that the last `score` call produced. Called for every token except blank.
    fn accept(&mut self);
}

/// Token ids for `frames` encoder frames.
pub fn decode<S: Step>(step: &mut S, frames: usize) -> Result<Vec<i32>, S::Error> {
    let mut tokens = Vec::new();
    let mut scores = Vec::with_capacity(TOKENS + DURATIONS);
    let (mut frame, mut previous, mut on_frame) = (0, BLANK, 0);
    while frame < frames {
        step.score(frame, previous, &mut scores)?;
        let token = argmax(&scores[..TOKENS]) as i32;
        let mut advance = argmax(&scores[TOKENS..TOKENS + DURATIONS]);
        if token == BLANK {
            advance = advance.max(1);
        } else {
            step.accept();
            tokens.push(token);
            previous = token;
            on_frame += 1;
            if advance == 0 && on_frame >= MAX_TOKENS_PER_FRAME {
                advance = 1;
            }
        }
        if advance > 0 {
            frame += advance;
            on_frame = 0;
        }
    }
    Ok(tokens)
}

/// Index of the largest value; the first one wins a tie.
fn argmax(values: &[f32]) -> usize {
    let mut best = 0;
    for (i, v) in values.iter().enumerate() {
        if *v > values[best] {
            best = i;
        }
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::convert::Infallible;

    /// Answers each step from a script of (token, duration) and records what it was asked.
    struct Script {
        steps: Vec<(i32, usize)>,
        asked: Vec<(usize, i32)>,
        accepted: usize,
    }

    impl Script {
        fn new(steps: &[(i32, usize)]) -> Self {
            Script { steps: steps.to_vec(), asked: vec![], accepted: 0 }
        }
    }

    impl Step for Script {
        type Error = Infallible;
        fn score(&mut self, frame: usize, previous: i32, scores: &mut Vec<f32>) -> Result<(), Infallible> {
            // The last scripted step repeats, which is how the "never loops" test asks for the same token forever.
            let (token, duration) = self.steps[self.asked.len().min(self.steps.len() - 1)];
            self.asked.push((frame, previous));
            scores.clear();
            scores.resize(TOKENS + DURATIONS, 0.0);
            scores[token as usize] = 1.0;
            scores[TOKENS + duration] = 1.0;
            Ok(())
        }
        fn accept(&mut self) {
            self.accepted += 1;
        }
    }

    #[test]
    fn keeps_tokens_and_skips_by_duration() {
        let mut s = Script::new(&[(5, 2), (BLANK, 1), (7, 0), (8, 3)]);
        assert_eq!(decode(&mut s, 6).unwrap(), [5, 7, 8]);
        assert_eq!(s.asked, [(0, BLANK), (2, 5), (3, 5), (3, 7)]);
        assert_eq!(s.accepted, 3, "blank must not advance the prediction network");
    }

    #[test]
    fn blank_with_zero_duration_still_moves_on() {
        let mut s = Script::new(&[(BLANK, 0)]);
        assert_eq!(decode(&mut s, 3).unwrap(), Vec::<i32>::new());
        assert_eq!(s.asked.len(), 3);
    }

    #[test]
    fn a_repeating_token_cannot_loop_forever() {
        let mut s = Script::new(&[(1, 0)]);
        assert_eq!(decode(&mut s, 2).unwrap().len(), 2 * MAX_TOKENS_PER_FRAME);
    }

    #[test]
    fn no_frames_means_no_steps() {
        let mut s = Script::new(&[(1, 1)]);
        assert!(decode(&mut s, 0).unwrap().is_empty());
        assert!(s.asked.is_empty());
    }
}
