//! Pure dictation time-saved statistics.

/// Seconds saved by dictating `words` in `seconds`, compared to typing at 40 wpm.
pub fn saved_seconds(words: i64, seconds: f64) -> f64 {
    ((words as f64) / 40.0 * 60.0 - seconds).max(0.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saved_seconds_cases() {
        assert_eq!(saved_seconds(0, 0.0), 0.0);
        assert_eq!(saved_seconds(120, 60.0), 120.0);
        assert_eq!(saved_seconds(40, 120.0), 0.0);
    }
}
