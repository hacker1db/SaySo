//! Pure logic for Clarify: splitting transcripts into 25–40 word pieces and
//! validating that an on-device rewrite kept the speaker's facts, names, numbers, and wording.
//!
//! Pure safe Rust (`#[forbid(unsafe_code)]`), zero regex compilation.

use std::collections::BTreeSet;

use crate::text_cleanup::{is_unicode_word, is_ws};
use crate::unicode::{
    is_decimal_digit, is_foundation_trim_ws, is_icu_regex_word, is_unicode_mark,
};

pub const MIN_SIMILARITY: f64 = 0.55;
pub const MAX_DROPPED_RUN: usize = 5;
pub const MIN_KEPT: f64 = 0.7;

const PREAMBLE_PREFIXES: &[&str] = &[
    "sure",
    "certainly",
    "of course",
    "here's",
    "here’s",
    "here is",
    "here are",
    "okay, here",
    "okay here",
    "the rewritten",
    "rewritten text",
    "i'm sorry",
    "i’m sorry",
    "i am sorry",
    "i cannot",
    "i can't",
    "i can’t",
    "as an ai",
    "i apologise",
    "i apologize",
];

const FIRST_PERSON_CONTRACTIONS: &[&str] = &[
    "I'm", "I’m", "I'll", "I’ll", "I've", "I’ve", "I'd", "I’d",
];

/// Splits `text` on whitespace grapheme clusters (whitespace scalar plus any immediately
/// following combining marks, matching Swift `String.split(whereSeparator: { $0.isWhitespace })`).
fn split_ws_graphemes(text: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let mut i = 0;
    let mut tok_start: Option<usize> = None;
    while i < text.len() {
        let ch = text[i..].chars().next().unwrap();
        if is_ws(ch) {
            if let Some(st) = tok_start.take() {
                out.push(&text[st..i]);
            }
            i += ch.len_utf8();
            while let Some(mc) = text[i..].chars().next() {
                if is_unicode_mark(mc) {
                    i += mc.len_utf8();
                } else {
                    break;
                }
            }
        } else {
            if tok_start.is_none() {
                tok_start = Some(i);
            }
            i += ch.len_utf8();
        }
    }
    if let Some(st) = tok_start {
        out.push(&text[st..]);
    }
    out
}

/// Trims leading/trailing characters outside `keep_base`, while preserving combining marks
/// attached to a kept base character (matching Foundation `CharacterSet.alphanumerics.inverted`
/// / `letters.union(.decimalDigits).inverted` on decomposed Unicode strings).
fn trim_to_base_with_marks<F>(s: &str, keep_base: F) -> &str
where
    F: Fn(char) -> bool,
{
    let mut start = None;
    for (idx, c) in s.char_indices() {
        if keep_base(c) {
            start = Some(idx);
            break;
        }
    }
    let Some(start) = start else {
        return "";
    };
    let tail = &s[start..];
    let mut last_kept_end = 0usize;
    let mut in_kept_cluster = false;
    for (idx, c) in tail.char_indices() {
        if keep_base(c) {
            in_kept_cluster = true;
            last_kept_end = idx + c.len_utf8();
        } else if in_kept_cluster && is_unicode_mark(c) {
            last_kept_end = idx + c.len_utf8();
        } else {
            in_kept_cluster = false;
        }
    }
    &tail[..last_kept_end]
}

/// Splits text into sentence spans matching `[^.!?]+(?:[.!?]+["'”’)]*|$)`, trimmed and non-empty.
pub fn split_sentences(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut i = 0;
    let bytes = text.as_bytes();
    while i < bytes.len() {
        // Skip any leading `.`, `!`, `?` (since `[^.!?]+` requires >= 1 non-terminal char).
        while i < bytes.len() && matches!(bytes[i], b'.' | b'!' | b'?') {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        let start = i;
        while i < bytes.len() && !matches!(bytes[i], b'.' | b'!' | b'?') {
            i += 1;
        }
        if i < bytes.len() {
            // Consume `[.!?]+`
            while i < bytes.len() && matches!(bytes[i], b'.' | b'!' | b'?') {
                i += 1;
            }
            // Consume `["'”’)]*`
            while let Some(c) = text[i..].chars().next() {
                if matches!(c, '"' | '\'' | '”' | '’' | ')') {
                    i += c.len_utf8();
                } else {
                    break;
                }
            }
        }
        let piece = text[start..i].trim_matches(is_foundation_trim_ws);
        if !piece.is_empty() {
            out.push(piece.to_string());
        }
    }
    out
}

/// Splits a sentence longer than `max_words` at commas or into word runs.
fn split_long(sentence: &str, max_words: usize) -> Vec<String> {
    let w: Vec<&str> = sentence.split(' ').filter(|s| !s.is_empty()).collect();
    if w.len() <= max_words {
        return vec![sentence.to_string()];
    }
    let mut out = Vec::new();
    let mut current: Vec<&str> = Vec::new();
    for word in w {
        current.push(word);
        if current.len() >= max_words || (current.len() >= max_words / 2 && word.ends_with(',')) {
            out.push(current.join(" "));
            current.clear();
        }
    }
    if !current.is_empty() {
        out.push(current.join(" "));
    }
    out
}

/// Splits text into pieces of ~`min_words`–`max_words`, preferring sentence and comma boundaries.
pub fn pieces(text: &str, min_words: usize, max_words: usize) -> Vec<String> {
    let mut sentences = Vec::new();
    for s in split_sentences(text) {
        sentences.extend(split_long(&s, max_words));
    }

    let mut out: Vec<String> = Vec::new();
    let mut current: Vec<String> = Vec::new();
    let mut count = 0usize;

    for s in sentences {
        let n = word_count(&s);
        if count > 0
            && count + n > max_words
            && (count >= min_words || count + n > (max_words * 3) / 2)
        {
            out.push(current.join(" "));
            current.clear();
            count = 0;
        }
        current.push(s);
        count += n;
    }

    if !current.is_empty() {
        let tail = current.join(" ");
        if let Some(last) = out.last_mut() {
            if count < 8 && word_count(last) + count <= max_words + 10 {
                last.push(' ');
                last.push_str(&tail);
                return out;
            }
        }
        out.push(tail);
    }
    out
}

pub fn words(text: &str) -> Vec<String> {
    split_ws_graphemes(text)
        .into_iter()
        .filter(|tok| tok.chars().any(is_unicode_word))
        .map(str::to_string)
        .collect()
}

fn word_count(text: &str) -> usize {
    split_ws_graphemes(text)
        .into_iter()
        .filter(|tok| tok.chars().any(is_unicode_word))
        .count()
}

pub fn tokens(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    for tok in split_ws_graphemes(text) {
        if !tok.chars().any(is_unicode_word) {
            continue;
        }
        let lowered = tok.to_lowercase();
        let trimmed = trim_to_base_with_marks(&lowered, is_unicode_word);
        if !trimmed.is_empty() {
            out.push(trimmed.to_string());
        }
    }
    out
}

/// 2 * LCS / (|a| + |b|) over normalized word tokens.
pub fn similarity(a: &str, b: &str) -> f64 {
    let x = tokens(a);
    let y = tokens(b);
    if x.is_empty() && y.is_empty() {
        return 1.0;
    }
    if x.is_empty() || y.is_empty() {
        return 0.0;
    }
    let m = y.len();
    let mut prev = vec![0usize; m + 1];
    let mut cur = vec![0usize; m + 1];
    for xi in &x {
        cur[0] = 0;
        for (j, yj) in y.iter().enumerate() {
            cur[j + 1] = if xi == yj {
                prev[j] + 1
            } else {
                prev[j + 1].max(cur[j])
            };
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    2.0 * (prev[m] as f64) / ((x.len() + y.len()) as f64)
}

/// For each input token, whether it belongs to the longest common subsequence with `output`.
pub fn kept(input: &[&str], output: &[&str]) -> Vec<bool> {
    let n = input.len();
    let m = output.len();
    if n == 0 || m == 0 {
        return vec![false; n];
    }
    let cols = m + 1;
    let mut table = vec![0usize; (n + 1) * cols];
    for i in (0..n).rev() {
        for j in (0..m).rev() {
            table[i * cols + j] = if input[i] == output[j] {
                table[(i + 1) * cols + (j + 1)] + 1
            } else {
                table[(i + 1) * cols + j].max(table[i * cols + (j + 1)])
            };
        }
    }
    let mut flags = vec![false; n];
    let mut i = 0;
    let mut j = 0;
    while i < n && j < m {
        if input[i] == output[j] {
            flags[i] = true;
            i += 1;
            j += 1;
        } else if table[(i + 1) * cols + j] >= table[i * cols + (j + 1)] {
            i += 1;
        } else {
            j += 1;
        }
    }
    flags
}

/// Every run of Unicode decimal digits (`Nd`), with thousands commas removed (`1,000` -> `1000`), sorted.
pub fn digits(text: &str) -> Vec<String> {
    let chars: Vec<char> = text.chars().collect();
    let mut plain = String::with_capacity(text.len());
    for (i, &c) in chars.iter().enumerate() {
        if c == ','
            && i > 0
            && is_decimal_digit(chars[i - 1])
            && i + 3 < chars.len()
            && is_decimal_digit(chars[i + 1])
            && is_decimal_digit(chars[i + 2])
            && is_decimal_digit(chars[i + 3])
            && (i + 4 >= chars.len() || !is_decimal_digit(chars[i + 4]))
        {
            continue;
        }
        plain.push(c);
    }

    let mut runs = Vec::new();
    let mut cur = String::new();
    for c in plain.chars() {
        if is_decimal_digit(c) {
            cur.push(c);
        } else if !cur.is_empty() {
            runs.push(std::mem::take(&mut cur));
        }
    }
    if !cur.is_empty() {
        runs.push(cur);
    }
    runs.sort();
    runs
}

/// Capitalized mid-sentence words (names, places, products), excluding "I" and its contractions.
pub fn names(text: &str) -> Vec<String> {
    let mut out = BTreeSet::new();
    let mut sentence_start = true;
    for raw in split_ws_graphemes(text) {
        let word = trim_to_base_with_marks(raw, |c| {
            (c.is_alphabetic() && !is_unicode_mark(c) && !matches!(c, '\u{24B6}'..='\u{24E9}'))
                || is_decimal_digit(c)
        });
        let stem = word.replace("’s", "").replace("'s", "");
        if !sentence_start {
            let mut chars = stem.chars();
            if let Some(first) = chars.next() {
                if first.is_uppercase()
                    && chars.next().is_some()
                    && !FIRST_PERSON_CONTRACTIONS.contains(&word)
                {
                    out.insert(stem);
                }
            }
        }
        let core = raw.trim_matches(|c: char| matches!(c, '"' | '\'' | '”' | '’' | ')'));
        sentence_start = core
            .chars()
            .next_back()
            .is_some_and(|c| matches!(c, '.' | '!' | '?' | ':'));
    }
    out.into_iter().collect()
}

/// Strips `<dictation>` / `</dictation>` tags and surrounding quotes/whitespace.
pub fn clean(reply: &str) -> String {
    let stripped = reply.replace("<dictation>", "").replace("</dictation>", "");
    stripped
        .trim_matches(is_foundation_trim_ws)
        .trim_matches(|c: char| matches!(c, '"' | '“' | '”'))
        .trim_matches(is_foundation_trim_ws)
        .to_string()
}

fn starts_with_preamble(text: &str) -> bool {
    let lower_prefix: String = text.chars().take(20).flat_map(char::to_lowercase).collect();
    for &pat in PREAMBLE_PREFIXES {
        if let Some(rest) = lower_prefix.strip_prefix(pat) {
            let next_is_w = rest.chars().next().is_some_and(is_icu_regex_word);
            if !next_is_w {
                return true;
            }
        }
    }
    false
}

/// Collapses runs of characters outside `[\p{L}\p{N}'’]` into a single space, padded on both ends with spaces.
fn normalized_name_haystack(out: &str) -> String {
    let mut res = String::with_capacity(out.len() + 2);
    res.push(' ');
    let mut in_sep = false;
    for c in out.chars() {
        if is_unicode_word(c) || c == '\'' || c == '’' {
            res.push(c);
            in_sep = false;
        } else if !in_sep {
            res.push(' ');
            in_sep = true;
        }
    }
    res.push(' ');
    res
}

/// Validates a model rewrite against the input, returning `(Some(cleaned), "ok")` or `(None, reason)`.
pub fn verdict(reply: &str, input: &str) -> (Option<String>, String) {
    let out = clean(reply);
    let in_words = word_count(input);
    let out_words = word_count(&out);
    if out_words == 0
        || (out_words as f64) < (in_words as f64) * 0.5
        || (out_words as f64) > (in_words as f64) * 1.3 + 3.0
    {
        return (None, format!("length {in_words} -> {out_words} words"));
    }
    if starts_with_preamble(&out) && !starts_with_preamble(input) {
        return (None, "assistant preamble".to_string());
    }
    if digits(&out) != digits(input) {
        return (None, "numbers changed".to_string());
    }
    let out_text = normalized_name_haystack(&out);
    for name in names(input) {
        let plain = format!(" {name} ");
        let poss1 = format!(" {name}'s ");
        let poss2 = format!(" {name}’s ");
        if !out_text.contains(&plain) && !out_text.contains(&poss1) && !out_text.contains(&poss2) {
            return (None, "dropped a name".to_string());
        }
    }
    let sim = similarity(input, &out);
    if sim < MIN_SIMILARITY {
        return (None, format!("similarity {sim:.2}"));
    }
    let in_toks = tokens(input);
    let out_toks = tokens(&out);
    let in_refs: Vec<&str> = in_toks.iter().map(String::as_str).collect();
    let out_refs: Vec<&str> = out_toks.iter().map(String::as_str).collect();
    let flags = kept(&in_refs, &out_refs);
    let mut run = 0usize;
    let mut longest = 0usize;
    let mut kept_count = 0usize;
    for k in &flags {
        if *k {
            run = 0;
            kept_count += 1;
        } else {
            run += 1;
            longest = longest.max(run);
        }
    }
    if longest > MAX_DROPPED_RUN {
        return (None, format!("dropped {longest} words in a row"));
    }
    let share = if flags.is_empty() {
        1.0
    } else {
        (kept_count as f64) / (flags.len() as f64)
    };
    if share < MIN_KEPT {
        return (None, format!("kept {:.0}% of the words", share * 100.0));
    }
    (Some(out), "ok".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn basic_verdict_and_pieces() {
        let spoken = "so I think we should we should move the meeting to Thursday because Sarah is out";
        let (ok, reason) = verdict(
            "I think we should move the meeting to Thursday because Sarah is out.",
            spoken,
        );
        assert!(ok.is_some());
        assert_eq!(reason, "ok");

        let (rej, reason) = verdict(
            "Sure! I think we should move the meeting to Thursday because Sarah is out.",
            spoken,
        );
        assert!(rej.is_none());
        assert_eq!(reason, "assistant preamble");

        assert_eq!(digits("1,000 and 5"), vec!["1000", "5"]);
        assert_eq!(
            names("Then Sarah called. Bob said I'm here with Acme's team."),
            vec!["Acme", "Sarah"]
        );
    }
}
