//! Rule-based transcript cleanup: fillers, immediate repeats, spoken self-corrections,
//! custom word replacements, sentence capitalization, and chunk joining.
//!
//! Pure safe Rust (`#[forbid(unsafe_code)]`), zero external crates, zero lazy regex compilation.

use crate::unicode::{
    case_fold_char, case_fold_string, is_decimal_digit, is_foundation_horiz_ws,
    is_foundation_trim_ws, is_icu_letter_or_number, is_icu_regex_word, is_unicode_mark,
    match_case_folded,
};

const PLAIN_FILLERS: &[&str] = &[
    "um", "Um", "umm", "Umm", "uh", "Uhh", "uhh", "Uh", "er", "Er", "erm", "Erm", "ah", "Ah",
    "hmm", "Hmm",
];
const UNIT_FILLERS: &[&str] = &["hm", "Hm", "mm", "Mm"];

const LEGITIMATE_REPEATS: &[&str] = &[
    "that", "had", "is", "very", "really", "no", "bye", "ha", "so", "go",
];

const ABBREVIATIONS: &[&str] = &[
    "e.g.", "i.e.", "vs.", "mr.", "mrs.", "ms.", "dr.", "approx.", "cf.",
];

const JOIN_LOWERCASE: &[&str] = &[
    "a", "an", "the", "and", "but", "or", "nor", "so", "yet", "for", "to", "of", "in", "on", "at",
    "by", "with", "from", "into", "about", "as", "if", "then", "than", "that", "this", "these",
    "those", "which", "who", "what", "when", "where", "while", "because", "it", "its", "it's",
    "we", "we're", "you", "you're", "they", "they're", "he", "she", "is", "are", "was", "were",
    "be", "been", "have", "has", "had", "do", "does", "did", "can", "could", "will", "would",
    "should", "not", "just", "also", "there", "here", "my", "our", "your", "their", "his", "her",
    "me", "us", "them", "all", "some",
];

/// Matches ICU regex `\s` (Unicode White_Space plus ASCII whitespace).
#[inline]
pub(crate) fn is_ws(c: char) -> bool {
    c.is_whitespace()
}

/// Matches ICU regex `[\p{L}\p{N}]` (Unicode Letter or Number).
#[inline]
pub(crate) fn is_unicode_word(c: char) -> bool {
    is_icu_letter_or_number(c)
}

/// Preceding character allowed before a filler: `[\s,.;:!?—(]`
#[inline]
fn is_filler_before(c: char) -> bool {
    is_ws(c) || matches!(c, ',' | '.' | ';' | ':' | '!' | '?' | '—' | '(')
}

/// Following character allowed after a filler (and its optional `[,…]+`): `[\s.?!—]`
#[inline]
fn is_filler_after(c: char) -> bool {
    is_ws(c) || matches!(c, '.' | '?' | '!' | '—')
}

/// Step 1 of `tidy`: remove standalone filler sounds (with trailing commas/ellipses),
/// keeping unit fillers (`mm`, `hm`) immediately after `[0-9]\s`.
fn strip_fillers(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    let bytes = s.as_bytes();
    while i < bytes.len() {
        let b = bytes[i];
        if matches!(
            b,
            b'u' | b'U' | b'e' | b'E' | b'a' | b'A' | b'h' | b'H' | b'm' | b'M'
        ) {
            if let Some(prev) = s[..i].chars().next_back() {
                if is_filler_before(prev) {
                    if let Some(match_end) = try_match_filler(s, i, prev) {
                        i = match_end;
                        continue;
                    }
                }
            }
        }
        let ch = s[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

fn try_match_filler(s: &str, pos: usize, prev: char) -> Option<usize> {
    let rest = &s[pos..];

    for &f in PLAIN_FILLERS {
        if rest.starts_with(f) {
            if let Some(end) = finish_filler(s, pos + f.len()) {
                return Some(end);
            }
        }
    }

    // Negative lookbehind `(?<![0-9]\s)` for unit fillers (`hm`, `Hm`, `mm`, `Mm`).
    let preceded_by_digit_ws = if is_ws(prev) {
        let before_prev_end = pos - prev.len_utf8();
        s[..before_prev_end]
            .chars()
            .next_back()
            .is_some_and(|c| c.is_ascii_digit())
    } else {
        false
    };

    if !preceded_by_digit_ws {
        for &f in UNIT_FILLERS {
            if rest.starts_with(f) {
                if let Some(end) = finish_filler(s, pos + f.len()) {
                    return Some(end);
                }
            }
        }
    }

    None
}

/// Consumes optional `[,…]+` and checks lookahead `(?=[\s.?!—])`.
fn finish_filler(s: &str, mut end: usize) -> Option<usize> {
    while let Some(c) = s[end..].chars().next() {
        if c == ',' || c == '…' {
            end += c.len_utf8();
        } else {
            break;
        }
    }
    let next = s[end..].chars().next()?;
    if is_filler_after(next) {
        Some(end)
    } else {
        None
    }
}

/// Characters matched by ICU `(?i)[A-Za-z]` (`A-Z`, `a-z`, `ſ` U+017F, `K` U+212A).
#[inline]
fn is_repeat_letter(c: char) -> bool {
    c.is_ascii_alphabetic() || matches!(c, 'ſ' | 'K')
}

/// Single-char case fold for `[A-Za-z'’]` + `ſ`/`K`.
#[inline]
fn fold_repeat_char(c: char) -> char {
    match c {
        'ſ' => 's',
        'K' => 'k',
        _ => c.to_ascii_lowercase(),
    }
}

/// Matches `(?i)[A-Za-z][A-Za-z'’]*` starting at `pos`, returning end byte offset.
fn match_repeat_word(s: &str, pos: usize) -> Option<usize> {
    let first = s[pos..].chars().next()?;
    if !is_repeat_letter(first) {
        return None;
    }
    let mut i = pos + first.len_utf8();
    while let Some(c) = s[i..].chars().next() {
        if is_repeat_letter(c) || c == '\'' || c == '’' {
            i += c.len_utf8();
        } else {
            break;
        }
    }
    Some(i)
}

/// Checks if `pos` is an ICU regex `\b` word boundary in `s` (`\w` includes Marks `\p{M}`).
#[inline]
fn is_word_boundary(s: &str, pos: usize) -> bool {
    let prev_w = s[..pos].chars().next_back().is_some_and(is_icu_regex_word);
    let next_w = s[pos..].chars().next().is_some_and(is_icu_regex_word);
    prev_w != next_w
}

/// Matches `unit` case-insensitively at `s[pos..]`, returning the end byte offset in `s`.
/// Handles ASCII fast path plus single-char folds (`ſ` <-> `s`, `K` <-> `k`) whose UTF-8 lengths differ.
fn match_repeat_unit(s: &str, pos: usize, unit: &str) -> Option<usize> {
    if unit.is_ascii() {
        let end = pos + unit.len();
        if end <= s.len() && s.is_char_boundary(end) && s.as_bytes()[pos..end].is_ascii() {
            return s[pos..end].eq_ignore_ascii_case(unit).then_some(end);
        }
    }
    let mut cur = pos;
    for uc in unit.chars() {
        let sc = s[cur..].chars().next()?;
        if fold_repeat_char(sc) != fold_repeat_char(uc) {
            return None;
        }
        cur += sc.len_utf8();
    }
    Some(cur)
}

/// Step 2 of `tidy`: collapse immediate repeats of `n` words (`n` in 3, 2, 1).
/// Exact equivalent of Swift `collapseRepeats(_:words:)`:
/// `(?i)\b(<word>(?:\s+<word>){n-1})(?:[,…-]*\s+\1)+\b`
fn collapse_repeats(s: &str, n: usize) -> String {
    let mut out = String::with_capacity(s.len());
    let mut i = 0;

    while i < s.len() {
        let ch = s[i..].chars().next().unwrap();
        if is_repeat_letter(ch) && is_word_boundary(s, i) {
            if let Some((unit_end, match_end)) = match_repeat_at(s, i, n) {
                let unit = &s[i..unit_end];
                let whole = &s[i..match_end];
                if !should_keep_repeat(unit, whole, n) {
                    out.push_str(unit);
                    i = match_end;
                    continue;
                }
                out.push_str(whole);
                i = match_end;
                continue;
            }
        }
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

/// Attempts to match `(<phrase>)(?:[,…-]*\s+\1)+\b` starting at `start`.
fn match_repeat_at(s: &str, start: usize, n: usize) -> Option<(usize, usize)> {
    let mut cur = start;
    let mut last_word_start = start;
    for w in 0..n {
        if w > 0 {
            let ws_start = cur;
            while let Some(c) = s[cur..].chars().next() {
                if is_ws(c) {
                    cur += c.len_utf8();
                } else {
                    break;
                }
            }
            if cur == ws_start {
                return None;
            }
        }
        last_word_start = cur;
        cur = match_repeat_word(s, cur)?;
    }
    let full_unit_end = cur;

    let mut unit_end = full_unit_end;
    loop {
        let unit = &s[start..unit_end];
        let mut pos = unit_end;
        let mut reps = 0usize;
        let mut last_boundary_end: Option<usize> = None;

        while let Some(next_pos) = match_sep_and_unit(s, pos, unit) {
            reps += 1;
            pos = next_pos;
            if is_word_boundary(s, pos) {
                last_boundary_end = Some(pos);
            }
        }

        if reps >= 1 {
            if let Some(end) = last_boundary_end {
                return Some((unit_end, end));
            }
        }

        if unit_end <= last_word_start {
            return None;
        }
        let prev_ch = s[..unit_end].chars().next_back()?;
        unit_end -= prev_ch.len_utf8();
        if unit_end <= last_word_start {
            return None;
        }
    }
}

fn match_sep_and_unit(s: &str, mut pos: usize, unit: &str) -> Option<usize> {
    while let Some(c) = s[pos..].chars().next() {
        if c == ',' || c == '…' || c == '-' {
            pos += c.len_utf8();
        } else {
            break;
        }
    }
    let ws_start = pos;
    while let Some(c) = s[pos..].chars().next() {
        if is_ws(c) {
            pos += c.len_utf8();
        } else {
            break;
        }
    }
    if pos == ws_start {
        return None;
    }
    match_repeat_unit(s, pos, unit)
}

fn should_keep_repeat(unit: &str, whole: &str, n: usize) -> bool {
    if n == 1 && LEGITIMATE_REPEATS.iter().any(|&w| w.eq_ignore_ascii_case(unit)) {
        return true;
    }
    let mut saw_token = false;
    let mut all_titlecase = true;
    let mut tok_start: Option<usize> = None;
    for (idx, c) in whole.char_indices() {
        let in_tok = c.is_alphabetic() || c == '\'' || c == '’';
        match (tok_start, in_tok) {
            (None, true) => tok_start = Some(idx),
            (Some(st), false) => {
                saw_token = true;
                if !is_titlecase_token(&whole[st..idx]) {
                    all_titlecase = false;
                    break;
                }
                tok_start = None;
            }
            _ => {}
        }
    }
    if all_titlecase {
        if let Some(st) = tok_start {
            saw_token = true;
            if !is_titlecase_token(&whole[st..]) {
                all_titlecase = false;
            }
        }
    }
    !saw_token || all_titlecase
}

fn is_titlecase_token(tok: &str) -> bool {
    let mut chars = tok.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if !first.is_uppercase() {
        return false;
    }
    let mut has_more = false;
    let mut has_lower = false;
    for c in chars {
        has_more = true;
        if c.is_lowercase() {
            has_lower = true;
        }
    }
    has_more && has_lower
}

/// Replaces `—\s*—` with `—` (non-overlapping single pass).
fn replace_double_em_dash(s: &str) -> String {
    if !s.contains('—') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        if s[i..].starts_with('—') {
            let after_first = i + '—'.len_utf8();
            let mut j = after_first;
            while let Some(c) = s[j..].chars().next() {
                if is_ws(c) {
                    j += c.len_utf8();
                } else {
                    break;
                }
            }
            if s[j..].starts_with('—') {
                out.push('—');
                i = j + '—'.len_utf8();
                continue;
            }
            out.push('—');
            i = after_first;
        } else {
            let c = s[i..].chars().next().unwrap();
            out.push(c);
            i += c.len_utf8();
        }
    }
    out
}

/// Replaces `\s+([,.;:!?])` with `$1`.
pub(crate) fn remove_space_before_punct(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        let c = s[i..].chars().next().unwrap();
        if is_ws(c) {
            let ws_start = i;
            let mut j = i + c.len_utf8();
            while let Some(nc) = s[j..].chars().next() {
                if is_ws(nc) {
                    j += nc.len_utf8();
                } else {
                    break;
                }
            }
            if let Some(punct) = s[j..].chars().next() {
                if matches!(punct, ',' | '.' | ';' | ':' | '!' | '?') {
                    out.push(punct);
                    i = j + punct.len_utf8();
                    continue;
                }
            }
            out.push_str(&s[ws_start..j]);
            i = j;
        } else {
            out.push(c);
            i += c.len_utf8();
        }
    }
    out
}

/// Replaces `,(\s*[,.;:!?])` with `$1` (non-overlapping single pass).
fn remove_comma_before_punct(s: &str) -> String {
    if !s.contains(',') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        if s.as_bytes()[i] == b',' {
            let mut j = i + 1;
            while let Some(c) = s[j..].chars().next() {
                if is_ws(c) {
                    j += c.len_utf8();
                } else {
                    break;
                }
            }
            if let Some(punct) = s[j..].chars().next() {
                if matches!(punct, ',' | '.' | ';' | ':' | '!' | '?') {
                    let end = j + punct.len_utf8();
                    out.push_str(&s[i + 1..end]);
                    i = end;
                    continue;
                }
            }
            out.push(',');
            i += 1;
        } else {
            let c = s[i..].chars().next().unwrap();
            out.push(c);
            i += c.len_utf8();
        }
    }
    out
}

/// Replaces `([.!?])\s*\.(?!\.)` with `$1` (non-overlapping single pass).
fn remove_stray_period_after_end(s: &str) -> String {
    if !s.contains('.') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        let b = s.as_bytes()[i];
        if matches!(b, b'.' | b'!' | b'?') {
            let mut j = i + 1;
            while let Some(c) = s[j..].chars().next() {
                if is_ws(c) {
                    j += c.len_utf8();
                } else {
                    break;
                }
            }
            if j < s.len()
                && s.as_bytes()[j] == b'.'
                && (j + 1 >= s.len() || s.as_bytes()[j + 1] != b'.')
            {
                out.push(b as char);
                i = j + 1;
                continue;
            }
            out.push(b as char);
            i += 1;
        } else {
            let c = s[i..].chars().next().unwrap();
            out.push(c);
            i += c.len_utf8();
        }
    }
    out
}

/// Strips leading `^[\s,.;:—]+`.
pub(crate) fn strip_leading_punct_and_ws(s: &str) -> &str {
    s.trim_start_matches(|c: char| is_ws(c) || matches!(c, ',' | '.' | ';' | ':' | '—'))
}

/// Replaces `\s{2,}` with a single ASCII space `" "`.
pub(crate) fn collapse_whitespace_runs(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        let c = s[i..].chars().next().unwrap();
        if is_ws(c) {
            let ws_start = i;
            let mut j = i + c.len_utf8();
            let mut count = 1usize;
            while let Some(nc) = s[j..].chars().next() {
                if is_ws(nc) {
                    j += nc.len_utf8();
                    count += 1;
                } else {
                    break;
                }
            }
            if count >= 2 {
                out.push(' ');
            } else {
                out.push_str(&s[ws_start..j]);
            }
            i = j;
        } else {
            out.push(c);
            i += c.len_utf8();
        }
    }
    out
}

/// Full `TextCleanup.tidy(_:)` implementation.
pub fn tidy(text: &str) -> String {
    let mut s = String::with_capacity(text.len() + 2);
    s.push(' ');
    s.push_str(text);
    s.push(' ');

    s = strip_fillers(&s);
    for n in (1..=3).rev() {
        s = collapse_repeats(&s, n);
    }
    s = replace_double_em_dash(&s);
    s = remove_space_before_punct(&s);
    s = remove_comma_before_punct(&s);
    s = remove_stray_period_after_end(&s);
    let trimmed_start = strip_leading_punct_and_ws(&s);
    let collapsed = collapse_whitespace_runs(trimmed_start);
    let trimmed = collapsed.trim_matches(is_foundation_trim_ws);
    capitalize_sentences(trimmed)
}

/// Finds `"=>"` matching Swift's grapheme-aware `range(of: "=>")` (skips `=>` when `>` has a following combining mark).
fn find_arrow_grapheme(s: &str) -> Option<usize> {
    let mut offset = 0;
    while let Some(rel) = s[offset..].find("=>") {
        let pos = offset + rel;
        let after = pos + 2;
        if !s[after..].chars().next().is_some_and(is_unicode_mark) {
            return Some(pos);
        }
        offset = after;
    }
    None
}

/// Parses custom word rules (`spoken => written`, `#` comments ignored).
pub fn custom_rules(rules: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for line in split_newlines(rules) {
        let trimmed = line.trim_matches(is_foundation_horiz_ws);
        if trimmed.starts_with('#') {
            continue;
        }
        let Some(arrow) = find_arrow_grapheme(trimmed) else {
            continue;
        };
        let from = trimmed[..arrow].trim_matches(is_foundation_horiz_ws);
        let to = trimmed[arrow + 2..].trim_matches(is_foundation_horiz_ws);
        if !from.is_empty() {
            out.push((from.to_string(), to.to_string()));
        }
    }
    out
}

fn split_newlines(s: &str) -> Vec<&str> {
    s.split(|c: char| {
        matches!(
            c,
            '\n' | '\r' | '\u{000B}' | '\u{000C}' | '\u{0085}' | '\u{2028}' | '\u{2029}'
        )
    })
    .filter(|line| !line.is_empty())
    .collect()
}

/// Applies custom word rules sequentially (full Unicode case-insensitive, whole words;
/// spaces in a rule match a single literal space, matching original Swift behavior).
pub fn apply_custom_words(text: &str, rules: &str) -> String {
    let parsed = custom_rules(rules);
    if parsed.is_empty() || text.is_empty() {
        return text.to_string();
    }
    let mut s = text.to_string();
    for (from, to) in &parsed {
        s = apply_one_custom_rule(&s, from, to);
    }
    s
}

fn apply_one_custom_rule(s: &str, from: &str, to: &str) -> String {
    let folded_pat = case_fold_string(from);
    if folded_pat.is_empty() {
        return s.to_string();
    }

    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        // Lookbehind `(?<![\p{L}\p{N}])`
        let prev_is_word = s[..i].chars().next_back().is_some_and(is_unicode_word);
        if !prev_is_word {
            if let Some(end) = match_case_folded(s, i, &folded_pat) {
                // Lookahead `(?![\p{L}\p{N}])`
                let next_is_word = s[end..].chars().next().is_some_and(is_unicode_word);
                if !next_is_word {
                    out.push_str(to);
                    i = end;
                    continue;
                }
            }
        }
        let ch = s[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

pub fn custom_words_idempotent(rules: &str) -> bool {
    custom_rules(rules)
        .iter()
        .all(|(_, to)| apply_custom_words(to, rules) == *to)
}

// MARK: Spoken self-corrections

const CUE_PHRASES: &[&str] = &["scratch that", "delete that", "strike that"];

const DAYS: &[&str] = &[
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
];

const MONTHS: &[&str] = &[
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];

const NUMBER_WORDS: &[&str] = &[
    "thirteen",
    "fourteen",
    "seventeen",
    "eighteen",
    "nineteen",
    "fifteen",
    "sixteen",
    "seventy",
    "hundred",
    "eleven",
    "twelve",
    "twenty",
    "thirty",
    "eighty",
    "ninety",
    "three",
    "seven",
    "eight",
    "forty",
    "fifty",
    "sixty",
    "zero",
    "four",
    "five",
    "nine",
    "one",
    "two",
    "six",
    "ten",
];

const MERIDIEMS: &[&str] = &["a.m.", "p.m.", "am", "pm"];

const PUNCT_CUES: &[&str] = &[
    "actually",
    "or rather",
    "make that",
    "i mean",
    "sorry",
    "wait",
    "no",
];

const NO_PUNCT_CUES: &[&str] = &["or rather", "make that", "i mean"];

#[inline]
fn is_cue_punct(c: char) -> bool {
    matches!(c, '.' | '!' | '?' | ',' | ';' | '—')
}

/// Checks if `s[pos..]` matches lowercase ASCII `pat` under Unicode case folding (fast path for ASCII).
fn match_ci_ascii_pat(s: &str, pos: usize, pat: &str) -> Option<usize> {
    let bytes = s.as_bytes();
    let end = pos + pat.len();
    if end <= bytes.len() && bytes[pos..end].is_ascii() {
        return s[pos..end].eq_ignore_ascii_case(pat).then_some(end);
    }
    // Non-ASCII fallback (e.g., `ſ` folding to `s`, `ﬁ` folding to `fi`).
    let pat_bytes = pat.as_bytes();
    let mut cur = pos;
    let mut pi = 0usize;
    while pi < pat_bytes.len() {
        let ch = s[cur..].chars().next()?;
        let folded = case_fold_char(ch);
        let slice = folded.as_slice();
        if pi + slice.len() > pat_bytes.len() {
            return None;
        }
        for (j, &fc) in slice.iter().enumerate() {
            if !fc.is_ascii() || (fc as u8) != pat_bytes[pi + j] {
                return None;
            }
        }
        pi += slice.len();
        cur += ch.len_utf8();
    }
    Some(cur)
}

struct CueMatch {
    lead_start: usize,
    lead_end: usize,
    cue_start: usize,
    end: usize,
}

/// Finds first match of `(?i)(^|[.!?,;—]\s*)(scratch that|delete that|strike that)\s*([.!?,;—]+|$)`
/// starting at or after `from`. Matches `^` at `pos == from`, matching `NSRegularExpression` default anchoring.
fn find_clause_cue(s: &str, from: usize) -> Option<CueMatch> {
    let mut pos = from;
    while pos <= s.len() {
        if pos == from {
            if let Some(m) = try_cue_after_lead(s, pos, pos) {
                return Some(m);
            }
        }
        if pos == s.len() {
            break;
        }
        let ch = s[pos..].chars().next().unwrap();
        if is_cue_punct(ch) {
            let mut j = pos + ch.len_utf8();
            while let Some(nc) = s[j..].chars().next() {
                if is_ws(nc) {
                    j += nc.len_utf8();
                } else {
                    break;
                }
            }
            if let Some(m) = try_cue_after_lead(s, pos, j) {
                return Some(m);
            }
        }
        pos += ch.len_utf8();
    }
    None
}

fn try_cue_after_lead(s: &str, lead_start: usize, cue_start: usize) -> Option<CueMatch> {
    for &phrase in CUE_PHRASES {
        if let Some(mut end) = match_ci_ascii_pat(s, cue_start, phrase) {
            while let Some(c) = s[end..].chars().next() {
                if is_ws(c) {
                    end += c.len_utf8();
                } else {
                    break;
                }
            }
            let punct_start = end;
            while let Some(c) = s[end..].chars().next() {
                if is_cue_punct(c) {
                    end += c.len_utf8();
                } else {
                    break;
                }
            }
            if end > punct_start || end == s.len() {
                return Some(CueMatch {
                    lead_start,
                    lead_end: cue_start,
                    cue_start,
                    end,
                });
            }
        }
    }
    None
}

/// Byte index just after the last `.`, `!`, or `?` before `index`, or 0.
fn sentence_start_before(s: &str, index: usize) -> usize {
    for (idx, c) in s[..index].char_indices().rev() {
        if matches!(c, '.' | '!' | '?') {
            return idx + c.len_utf8();
        }
    }
    0
}

#[derive(Copy, Clone)]
enum EntityKind {
    Day,
    Month,
    Number,
}

/// Small stack-allocated list of candidate entity end offsets in regex backtracking order (longest first).
struct EntityEnds {
    buf: [usize; 6],
    len: usize,
}

impl EntityEnds {
    fn new() -> Self {
        Self {
            buf: [0; 6],
            len: 0,
        }
    }

    fn push_unique(&mut self, end: usize) {
        if self.len < self.buf.len() && !self.buf[..self.len].contains(&end) {
            self.buf[self.len] = end;
            self.len += 1;
        }
    }

    fn as_slice(&self) -> &[usize] {
        &self.buf[..self.len]
    }
}

fn match_entity_ends(s: &str, pos: usize, kind: EntityKind) -> EntityEnds {
    let mut ends = EntityEnds::new();
    match kind {
        EntityKind::Day => {
            for &d in DAYS {
                if let Some(end) = match_ci_ascii_pat(s, pos, d) {
                    ends.push_unique(end);
                    break;
                }
            }
        }
        EntityKind::Month => {
            let rest = &s[pos..];
            for &m in MONTHS {
                if rest.starts_with(m) {
                    ends.push_unique(pos + m.len());
                    break;
                }
            }
        }
        EntityKind::Number => match_number_entity_ends(s, pos, &mut ends),
    }
    ends
}

fn try_meridiem_after(s: &str, pos: usize, ends: &mut EntityEnds) {
    let after_ws = match s[pos..].chars().next() {
        Some(c) if is_ws(c) => pos + c.len_utf8(),
        _ => pos,
    };
    if after_ws != pos {
        for &mer in MERIDIEMS {
            if let Some(end) = match_ci_ascii_pat(s, after_ws, mer) {
                ends.push_unique(end);
            }
        }
    }
    for &mer in MERIDIEMS {
        if let Some(end) = match_ci_ascii_pat(s, pos, mer) {
            ends.push_unique(end);
        }
    }
}

/// Generates all candidate end positions of
/// `(?:\d+(?:[:.]\d+)?(?:\s?(?i:am|pm|a\.m\.|p\.m\.))?|(?i:zero|one|...))`
/// in regex backtracking order (with meridiem, without meridiem, and without decimal part).
fn match_number_entity_ends(s: &str, pos: usize, ends: &mut EntityEnds) {
    let Some(first) = s[pos..].chars().next() else {
        return;
    };
    if is_decimal_digit(first) {
        let mut int_end = pos + first.len_utf8();
        while let Some(c) = s[int_end..].chars().next() {
            if is_decimal_digit(c) {
                int_end += c.len_utf8();
            } else {
                break;
            }
        }

        // Check optional `[:.]\d+`
        let mut dec_end: Option<usize> = None;
        if int_end < s.len() && matches!(s.as_bytes()[int_end], b':' | b'.') {
            let after_sep = int_end + 1;
            if let Some(d0) = s[after_sep..].chars().next() {
                if is_decimal_digit(d0) {
                    let mut cur = after_sep + d0.len_utf8();
                    while let Some(c) = s[cur..].chars().next() {
                        if is_decimal_digit(c) {
                            cur += c.len_utf8();
                        } else {
                            break;
                        }
                    }
                    dec_end = Some(cur);
                }
            }
        }

        if let Some(de) = dec_end {
            try_meridiem_after(s, de, ends);
            ends.push_unique(de);
            // Backtrack `[:.]\d+` (e.g., `4.5b` or `4:30x` where full decimal fails word boundary,
            // so regex backtracks to integer `4` before `.` or `:`).
            ends.push_unique(int_end);
        } else {
            try_meridiem_after(s, int_end, ends);
            ends.push_unique(int_end);
        }
        return;
    }

    for &w in NUMBER_WORDS {
        if let Some(end) = match_ci_ascii_pat(s, pos, w) {
            ends.push_unique(end);
        }
    }
}

/// Matches the connector between two same-kind entities:
/// `(?:\s*[,—]\s*(?i:no|actually|sorry|wait|I mean|or rather|make that)\s*[,—]?\s+|\s+(?i:I mean|or rather|make that)\s*,?\s+)`
fn match_entity_connector(s: &str, pos: usize) -> Option<usize> {
    // Variant A: `\s*[,—]\s*(?i:PUNCT_CUES)\s*[,—]?\s+`
    let mut cur = pos;
    while let Some(c) = s[cur..].chars().next() {
        if is_ws(c) {
            cur += c.len_utf8();
        } else {
            break;
        }
    }
    if let Some(sep) = s[cur..].chars().next() {
        if sep == ',' || sep == '—' {
            cur += sep.len_utf8();
            while let Some(c) = s[cur..].chars().next() {
                if is_ws(c) {
                    cur += c.len_utf8();
                } else {
                    break;
                }
            }
            for &cue in PUNCT_CUES {
                if let Some(after_cue) = match_ci_ascii_pat(s, cur, cue) {
                    if let Some(end) = finish_connector(s, after_cue, true) {
                        return Some(end);
                    }
                }
            }
        }
    }

    // Variant B: `\s+(?i:NO_PUNCT_CUES)\s*,?\s+`
    let mut cur = pos;
    while let Some(c) = s[cur..].chars().next() {
        if is_ws(c) {
            cur += c.len_utf8();
        } else {
            break;
        }
    }
    if cur > pos {
        for &cue in NO_PUNCT_CUES {
            if let Some(after_cue) = match_ci_ascii_pat(s, cur, cue) {
                if let Some(end) = finish_connector(s, after_cue, false) {
                    return Some(end);
                }
            }
        }
    }
    None
}

/// Matches `\s*[,—]?\s+` (if `allow_em_dash`) or `\s*,?\s+` (if `!allow_em_dash`).
fn finish_connector(s: &str, pos: usize, allow_em_dash: bool) -> Option<usize> {
    let mut cur = pos;
    while let Some(c) = s[cur..].chars().next() {
        if is_ws(c) {
            cur += c.len_utf8();
        } else {
            break;
        }
    }
    if let Some(c) = s[cur..].chars().next() {
        if c == ',' || (allow_em_dash && c == '—') {
            let after_p = cur + c.len_utf8();
            let mut end = after_p;
            while let Some(nc) = s[end..].chars().next() {
                if is_ws(nc) {
                    end += nc.len_utf8();
                } else {
                    break;
                }
            }
            if end > after_p {
                return Some(end);
            }
        }
    }
    if cur > pos {
        Some(cur)
    } else {
        None
    }
}

fn replace_same_kind_once(s: &str, kind: EntityKind) -> (String, bool) {
    let mut out = String::with_capacity(s.len());
    let mut changed = false;
    let mut i = 0;

    while i < s.len() {
        let prev_is_word = s[..i].chars().next_back().is_some_and(is_unicode_word);
        let mut matched: Option<(usize, usize)> = None;
        if !prev_is_word {
            let e1_ends = match_entity_ends(s, i, kind);
            'outer: for &e1_end in e1_ends.as_slice() {
                if let Some(e2_start) = match_entity_connector(s, e1_end) {
                    let e2_ends = match_entity_ends(s, e2_start, kind);
                    for &e2_end in e2_ends.as_slice() {
                        let next_is_word = s[e2_end..].chars().next().is_some_and(is_unicode_word);
                        if !next_is_word {
                            matched = Some((e2_start, e2_end));
                            break 'outer;
                        }
                    }
                }
            }
        }
        if let Some((e2_start, e2_end)) = matched {
            out.push_str(&s[e2_start..e2_end]);
            i = e2_end;
            changed = true;
            continue;
        }
        let ch = s[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    (out, changed)
}

/// Full `TextCleanup.corrections(_:)` implementation.
pub fn corrections(text: &str) -> String {
    let mut s = text.to_string();
    let mut changed = false;

    // 1. Clause cues ("scratch that", "delete that", "strike that").
    let mut from = 0usize;
    while from < s.len() {
        let Some(m) = find_clause_cue(&s, from) else {
            break;
        };
        if s[..m.cue_start].trim_matches(is_foundation_trim_ws).is_empty() {
            from = m.end;
            continue;
        }
        let lead_mark = s[m.lead_start..m.lead_end].trim_matches(is_foundation_horiz_ws);
        let before = if !lead_mark.is_empty() && matches!(lead_mark, "." | "!" | "?") {
            m.lead_start
        } else {
            m.cue_start
        };
        let start = sentence_start_before(&s, before);
        s.replace_range(start..m.end, " ");
        from = start;
        changed = true;
    }

    // 2. Same-kind entity replacements (repeated until fixed point).
    for kind in [EntityKind::Day, EntityKind::Month, EntityKind::Number] {
        loop {
            let (next, did) = replace_same_kind_once(&s, kind);
            if !did {
                break;
            }
            s = next;
            changed = true;
        }
    }

    if !changed {
        return text.to_string();
    }

    s = remove_space_before_punct(&s);
    let stripped = strip_leading_punct_and_ws(&s);
    let collapsed = collapse_whitespace_runs(stripped);
    capitalize_sentences(collapsed.trim_matches(is_foundation_trim_ws))
}

// MARK: Capitalization and joining

pub fn capitalize_sentences(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut capitalize = true;
    let mut saw_end = false;

    for ch in text.chars() {
        if capitalize && ch.is_alphabetic() {
            for uc in ch.to_uppercase() {
                out.push(uc);
            }
            capitalize = false;
            saw_end = false;
            continue;
        }
        out.push(ch);
        if matches!(ch, '.' | '!' | '?') {
            saw_end = true;
            capitalize = false;
        } else if is_ws(ch) {
            if saw_end {
                capitalize = !ends_with_abbreviation(&out);
                saw_end = false;
            }
        } else if (saw_end && matches!(ch, '"' | '\'' | '”' | '’' | ')'))
            || (capitalize && matches!(ch, '"' | '\'' | '“' | '‘' | '('))
        {
            continue;
        } else {
            capitalize = false;
            saw_end = false;
        }
    }
    out
}

fn ends_with_abbreviation(s: &str) -> bool {
    let Some(last_token) = s.split(is_ws).rfind(|t| !t.is_empty()) else {
        return false;
    };
    let trimmed = last_token.trim_matches(|c: char| matches!(c, '(' | '"' | '“'));
    ABBREVIATIONS
        .iter()
        .any(|&abbr| abbr.eq_ignore_ascii_case(trimmed))
}

/// Full `TextCleanup.join(_:)` implementation.
pub fn join(parts: &[&str]) -> String {
    let mut out = String::new();
    for &raw in parts {
        let part = raw.trim_matches(is_foundation_trim_ws);
        if part.is_empty() {
            continue;
        }
        if !out.is_empty() {
            let tail = out.trim_matches(|c: char| matches!(c, '"' | '\'' | '”' | '’' | ')' | ' '));
            let mut lower_first = false;
            if let Some(end) = tail.chars().next_back() {
                if !matches!(end, '.' | '!' | '?' | ':' | '…') {
                    let first_end = part
                        .char_indices()
                        .find(|&(_, c)| !(c.is_alphabetic() || c == '\'' || c == '’'))
                        .map(|(idx, _)| idx)
                        .unwrap_or(part.len());
                    let first = &part[..first_end];
                    let first_char_count = first.chars().count();
                    if first_char_count > 1 || first == "A" {
                        let mut chars = first.chars();
                        if let Some(c0) = chars.next() {
                            if c0.is_uppercase()
                                && chars.all(|c| !c.is_uppercase())
                                && JOIN_LOWERCASE
                                    .iter()
                                    .any(|&w| w.eq_ignore_ascii_case(first))
                            {
                                lower_first = true;
                            }
                        }
                    }
                }
            }
            out.push(' ');
            if lower_first {
                let mut chars = part.chars();
                if let Some(c0) = chars.next() {
                    for lc in c0.to_lowercase() {
                        out.push(lc);
                    }
                    out.push_str(chars.as_str());
                    continue;
                }
            }
        }
        out.push_str(part);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn basic_tidy_and_fillers() {
        assert_eq!(
            tidy("um so I think uh we should go"),
            "So I think we should go"
        );
        assert_eq!(
            tidy("So, um, we should ship it."),
            "So, we should ship it."
        );
        assert_eq!(
            tidy("I want I want to go to the the store."),
            "I want to go to the store."
        );
        assert_eq!(tidy("Hmm."), "");
        assert_eq!(tidy("It is 5 mm wide."), "It is 5 mm wide.");
        assert_eq!(tidy("The ER is busy tonight."), "The ER is busy tonight.");
        assert_eq!(tidy("Um, ER doctors are busy."), "ER doctors are busy.");
    }

    #[test]
    fn number_backtracking_and_unicode_cases() {
        assert_eq!(
            corrections("Order 3, no, 4 amps please."),
            "Order 4 amps please."
        );
        assert_eq!(
            corrections("We had 5, no, 6 Americans."),
            "We had 6 Americans."
        );
        assert_eq!(
            corrections("I need 2, I mean 3 amplifiers."),
            "I need 3 amplifiers."
        );
        assert_eq!(corrections("version 3, no, 4.5b"), "Version 4.5b");
        assert_eq!(corrections("meet at 3:15, no, 4:30x"), "Meet at 4:30x");
        assert_eq!(corrections("3, no, 4 a.m.x"), "4 a.m.x");
        assert_eq!(corrections("scratch that,delete that. foo"), "Foo");

        assert_eq!(tidy("go to cafe cafe\u{301}"), "Go to cafe cafe\u{301}");
        assert_eq!(tidy("\u{200b}um yes\u{200b}"), "Um yes");
        assert_eq!(apply_custom_words("die STRASSE hier", "straße => S"), "die S hier");
        assert_eq!(apply_custom_words("ΟΔΟΣ x", "οδος => S"), "S x");
    }

    #[test]
    fn basic_corrections_and_join() {
        assert_eq!(
            corrections("Send it to Bob, scratch that, send it to Alice."),
            "Send it to Alice."
        );
        assert_eq!(
            corrections("Monday, no, Tuesday, no, Wednesday works."),
            "Wednesday works."
        );
        assert_eq!(
            join(&["I went to the store", "And then we left."]),
            "I went to the store and then we left."
        );
    }
}
