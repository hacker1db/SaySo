//! Compact, stdlib-only Unicode classification and case-folding helpers matching
//! ICU regex (`NSRegularExpression`) and macOS Foundation `CharacterSet` behavior.
//!
//! Pure safe Rust (`#[forbid(unsafe_code)]`), zero external crates.

/// Unicode General Category `Nd` (Decimal_Number) ranges (Unicode 15/16).
/// Used to match ICU `\d` and Foundation `CharacterSet.decimalDigits`.
#[inline]
pub fn is_decimal_digit(c: char) -> bool {
    if c.is_ascii_digit() {
        return true;
    }
    let u = c as u32;
    if u < 0x0660 {
        return false;
    }
    const ND_RANGES: &[(u32, u32)] = &[
        (0x0660, 0x0669), // Arabic-Indic
        (0x06F0, 0x06F9), // Extended Arabic-Indic
        (0x07C0, 0x07C9), // NKo
        (0x0966, 0x096F), // Devanagari
        (0x09E6, 0x09EF), // Bengali
        (0x0A66, 0x0A6F), // Gurmukhi
        (0x0AE6, 0x0AEF), // Gujarati
        (0x0B66, 0x0B6F), // Oriya
        (0x0BE6, 0x0BEF), // Tamil
        (0x0C66, 0x0C6F), // Telugu
        (0x0CE6, 0x0CEF), // Kannada
        (0x0D66, 0x0D6F), // Malayalam
        (0x0DE6, 0x0DEF), // Sinhala Lith
        (0x0E50, 0x0E59), // Thai
        (0x0ED0, 0x0ED9), // Lao
        (0x0F20, 0x0F29), // Tibetan
        (0x1040, 0x1049), // Myanmar
        (0x1090, 0x1099), // Myanmar Shan
        (0x17E0, 0x17E9), // Khmer
        (0x1810, 0x1819), // Mongolian
        (0x1946, 0x194F), // Limbu
        (0x19D0, 0x19D9), // New Tai Lue
        (0x1A80, 0x1A89), // Tai Tham Hora
        (0x1A90, 0x1A99), // Tai Tham Tham
        (0x1B50, 0x1B59), // Balinese
        (0x1BB0, 0x1BB9), // Sundanese
        (0x1C40, 0x1C49), // Lepcha
        (0x1C50, 0x1C59), // Ol Chiki
        (0xA620, 0xA629), // Vai
        (0xA8D0, 0xA8D9), // Saurashtra
        (0xA900, 0xA909), // Kayah Li
        (0xA9D0, 0xA9D9), // Javanese
        (0xA9F0, 0xA9F9), // Myanmar Tai Laing
        (0xAA50, 0xAA59), // Cham
        (0xABF0, 0xABF9), // Meetei Mayek
        (0xFF10, 0xFF19), // Fullwidth
        (0x104A0, 0x104A9), // Osmanya
        (0x10D30, 0x10D39), // Hanifi Rohingya
        (0x11066, 0x1106F), // Brahmi
        (0x110F0, 0x110F9), // Sora Sompeng
        (0x11136, 0x1113F), // Chakma
        (0x111D0, 0x111D9), // Sharada
        (0x112F0, 0x112F9), // Khudawadi
        (0x11450, 0x11459), // Newa
        (0x114D0, 0x114D9), // Tirhuta
        (0x11650, 0x11659), // Modi
        (0x116C0, 0x116C9), // Takri
        (0x11730, 0x11739), // Ahom
        (0x118E0, 0x118E9), // Warang Citi
        (0x11950, 0x11959), // Dives Akuru
        (0x11C50, 0x11C59), // Bhaiksuki
        (0x11D50, 0x11D59), // Masaram Gondi
        (0x11DA0, 0x11DA9), // Gunjala Gondi
        (0x11F50, 0x11F59), // Kawi
        (0x16A60, 0x16A69), // Mro
        (0x16AC0, 0x16AC9), // Tangsa
        (0x16B50, 0x16B59), // Pahawh Hmong
        (0x1D7CE, 0x1D7FF), // Mathematical Bold..Monospace digits
        (0x1E140, 0x1E149), // Nyiakeng Puachue Hmong
        (0x1E2F0, 0x1E2F9), // Wancho
        (0x1E4F0, 0x1E4F9), // Nag Mundari
        (0x1E950, 0x1E959), // Adlam
        (0x1FBF0, 0x1FBF9), // Segmented digits
    ];
    ND_RANGES
        .binary_search_by(|&(lo, hi)| {
            if u < lo {
                std::cmp::Ordering::Greater
            } else if u > hi {
                std::cmp::Ordering::Less
            } else {
                std::cmp::Ordering::Equal
            }
        })
        .is_ok()
}

/// Unicode General Category `M` (Mark: `Mn`, `Mc`, `Me`) ranges for common scripts,
/// combining diacritics, and variation selectors. Used so `\b` (`is_regex_w`),
/// `[\p{L}\p{N}]`, and grapheme-attached marks match ICU / Foundation behavior.
#[inline]
pub fn is_unicode_mark(c: char) -> bool {
    let u = c as u32;
    if u < 0x0300 {
        return false;
    }
    const MARK_RANGES: &[(u32, u32)] = &[
        (0x0300, 0x036F), // Combining Diacritical Marks
        (0x0483, 0x0489), // Cyrillic combining marks
        (0x0591, 0x05BD), // Hebrew accents/points
        (0x05BF, 0x05BF),
        (0x05C1, 0x05C2),
        (0x05C4, 0x05C5),
        (0x05C7, 0x05C7),
        (0x0610, 0x061A), // Arabic marks
        (0x064B, 0x065F),
        (0x0670, 0x0670),
        (0x06D6, 0x06DC),
        (0x06DF, 0x06E4),
        (0x06E7, 0x06E8),
        (0x06EA, 0x06ED),
        (0x0711, 0x0711),
        (0x0730, 0x074A),
        (0x07A6, 0x07B0),
        (0x07EB, 0x07F3),
        (0x07FD, 0x07FD),
        (0x0816, 0x0819),
        (0x081B, 0x0823),
        (0x0825, 0x0827),
        (0x0829, 0x082D),
        (0x0859, 0x085B),
        (0x0898, 0x089F),
        (0x08CA, 0x08E1),
        (0x08E3, 0x0903), // Arabic extended + Devanagari signs
        (0x093A, 0x093C), // Devanagari nukta/vowel signs
        (0x093E, 0x094F), // Devanagari matras + virama
        (0x0951, 0x0957),
        (0x0962, 0x0963),
        (0x0981, 0x0983), // Bengali
        (0x09BC, 0x09BC),
        (0x09BE, 0x09C4),
        (0x09C7, 0x09C8),
        (0x09CB, 0x09CD),
        (0x09D7, 0x09D7),
        (0x09E2, 0x09E3),
        (0x09FE, 0x09FE),
        (0x0A01, 0x0A03), // Gurmukhi
        (0x0A3C, 0x0A3C),
        (0x0A3E, 0x0A42),
        (0x0A47, 0x0A48),
        (0x0A4B, 0x0A4D),
        (0x0A51, 0x0A51),
        (0x0A70, 0x0A71),
        (0x0A75, 0x0A75),
        (0x0A81, 0x0A83), // Gujarati
        (0x0ABC, 0x0ABC),
        (0x0ABE, 0x0AC5),
        (0x0AC7, 0x0AC9),
        (0x0ACB, 0x0ACD),
        (0x0AE2, 0x0AE3),
        (0x0AFA, 0x0AFF),
        (0x0B01, 0x0B03), // Oriya
        (0x0B3C, 0x0B3C),
        (0x0B3E, 0x0B44),
        (0x0B47, 0x0B48),
        (0x0B4B, 0x0B4D),
        (0x0B55, 0x0B57),
        (0x0B62, 0x0B63),
        (0x0B82, 0x0B82), // Tamil
        (0x0BBE, 0x0BC2),
        (0x0BC6, 0x0BC8),
        (0x0BCA, 0x0BCD),
        (0x0BD7, 0x0BD7),
        (0x0C00, 0x0C04), // Telugu
        (0x0C3C, 0x0C3C),
        (0x0C3E, 0x0C44),
        (0x0C46, 0x0C48),
        (0x0C4A, 0x0C4D),
        (0x0C55, 0x0C56),
        (0x0C62, 0x0C63),
        (0x0C81, 0x0C83), // Kannada
        (0x0CBC, 0x0CBC),
        (0x0CBE, 0x0CC4),
        (0x0CC6, 0x0CC8),
        (0x0CCA, 0x0CCD),
        (0x0CD5, 0x0CD6),
        (0x0CE2, 0x0CE3),
        (0x0D00, 0x0D03), // Malayalam
        (0x0D3B, 0x0D3C),
        (0x0D3E, 0x0D44),
        (0x0D46, 0x0D48),
        (0x0D4A, 0x0D4D),
        (0x0D57, 0x0D57),
        (0x0D62, 0x0D63),
        (0x0D81, 0x0D83), // Sinhala
        (0x0DCA, 0x0DCA),
        (0x0DCF, 0x0DD4),
        (0x0DD6, 0x0DD6),
        (0x0DD8, 0x0DDF),
        (0x0DF2, 0x0DF3),
        (0x0E31, 0x0E31), // Thai
        (0x0E34, 0x0E3A),
        (0x0E47, 0x0E4E),
        (0x0EB1, 0x0EB1), // Lao
        (0x0EB4, 0x0EBC),
        (0x0EC8, 0x0ECE),
        (0x0F18, 0x0F19), // Tibetan
        (0x0F35, 0x0F35),
        (0x0F37, 0x0F37),
        (0x0F39, 0x0F39),
        (0x0F3E, 0x0F3F),
        (0x0F71, 0x0F84),
        (0x0F86, 0x0F87),
        (0x0F8D, 0x0FBC),
        (0x0FC6, 0x0FC6),
        (0x102B, 0x103E), // Myanmar
        (0x1AB0, 0x1AFF), // Combining Diacritical Marks Extended
        (0x1DC0, 0x1DFF), // Combining Diacritical Marks Supplement
        (0x20D0, 0x20FF), // Combining Diacritical Marks for Symbols
        (0x302A, 0x302F), // Ideographic tone marks
        (0x3099, 0x309A), // Katakana-Hiragana voiced sound marks
        (0xFE00, 0xFE0F), // Variation Selectors
        (0xFE20, 0xFE2F), // Combining Half Marks
        (0xE0100, 0xE01EF), // Variation Selectors Supplement
    ];
    MARK_RANGES
        .binary_search_by(|&(lo, hi)| {
            if u < lo {
                std::cmp::Ordering::Greater
            } else if u > hi {
                std::cmp::Ordering::Less
            } else {
                std::cmp::Ordering::Equal
            }
        })
        .is_ok()
}

/// Matches ICU `[\p{L}\p{N}]` (Unicode Letter or Number).
/// Excludes Unicode Marks (`Mn`/`Mc`/`Me`) and circled letter symbols (`U+24B6..=U+24E9`, category `So`)
/// which Rust's `char::is_alphabetic()` includes via `Other_Alphabetic`.
#[inline]
pub fn is_icu_letter_or_number(c: char) -> bool {
    if c.is_ascii_alphanumeric() {
        return true;
    }
    if is_unicode_mark(c) || matches!(c, '\u{24B6}'..='\u{24E9}') {
        return false;
    }
    c.is_alphanumeric()
}

/// Matches ICU regex `\w` (Letter, Number, Mark, or `_`).
#[inline]
pub fn is_icu_regex_word(c: char) -> bool {
    c == '_' || c.is_alphanumeric() || is_unicode_mark(c)
}

/// Matches macOS Foundation `CharacterSet.whitespacesAndNewlines` (Unicode whitespace + U+200B ZWSP).
#[inline]
pub fn is_foundation_trim_ws(c: char) -> bool {
    c.is_whitespace() || c == '\u{200B}'
}

/// Matches macOS Foundation `CharacterSet.whitespaces` (horizontal whitespace + U+200B ZWSP).
#[inline]
pub fn is_foundation_horiz_ws(c: char) -> bool {
    matches!(
        c,
        ' ' | '\t'
            | '\u{00A0}'
            | '\u{1680}'
            | '\u{2000}'..='\u{200B}'
            | '\u{202F}'
            | '\u{205F}'
            | '\u{3000}'
    )
}

/// Small stack-allocated result of full Unicode case folding (1 to 3 chars).
#[derive(Copy, Clone, Debug)]
pub struct FoldedChars {
    pub buf: [char; 3],
    pub len: usize,
}

impl FoldedChars {
    #[inline]
    pub fn as_slice(&self) -> &[char] {
        &self.buf[..self.len]
    }
}

/// Full Unicode case folding (C + F) matching ICU `(?i)`.
#[inline]
pub fn case_fold_char(c: char) -> FoldedChars {
    if c.is_ascii() {
        return FoldedChars {
            buf: [c.to_ascii_lowercase(), '\0', '\0'],
            len: 1,
        };
    }
    match c {
        'ß' | 'ẞ' => FoldedChars {
            buf: ['s', 's', '\0'],
            len: 2,
        },
        'µ' => FoldedChars {
            buf: ['μ', '\0', '\0'],
            len: 1,
        },
        'İ' => FoldedChars {
            buf: ['i', '\u{0307}', '\0'],
            len: 2,
        },
        'ŉ' => FoldedChars {
            buf: ['\u{02bc}', 'n', '\0'],
            len: 2,
        },
        'ſ' => FoldedChars {
            buf: ['s', '\0', '\0'],
            len: 1,
        },
        'ς' => FoldedChars {
            buf: ['σ', '\0', '\0'],
            len: 1,
        },
        'K' => FoldedChars {
            buf: ['k', '\0', '\0'],
            len: 1,
        },
        'ﬁ' => FoldedChars {
            buf: ['f', 'i', '\0'],
            len: 2,
        },
        'ﬀ' => FoldedChars {
            buf: ['f', 'f', '\0'],
            len: 2,
        },
        'ﬂ' => FoldedChars {
            buf: ['f', 'l', '\0'],
            len: 2,
        },
        'ﬃ' => FoldedChars {
            buf: ['f', 'f', 'i'],
            len: 3,
        },
        'ﬄ' => FoldedChars {
            buf: ['f', 'f', 'l'],
            len: 3,
        },
        'ﬅ' | 'ﬆ' => FoldedChars {
            buf: ['s', 't', '\0'],
            len: 2,
        },
        'ǰ' => FoldedChars {
            buf: ['j', '\u{030c}', '\0'],
            len: 2,
        },
        'ΐ' => FoldedChars {
            buf: ['ι', '\u{0308}', '\u{0301}'],
            len: 3,
        },
        'ΰ' => FoldedChars {
            buf: ['υ', '\u{0308}', '\u{0301}'],
            len: 3,
        },
        'և' => FoldedChars {
            buf: ['ե', 'ւ', '\0'],
            len: 2,
        },
        'ẛ' => FoldedChars {
            buf: ['ṡ', '\0', '\0'],
            len: 1,
        },
        _ => {
            let mut buf = ['\0'; 3];
            let mut len = 0;
            for lc in c.to_lowercase() {
                if len < 3 {
                    buf[len] = lc;
                    len += 1;
                }
            }
            FoldedChars { buf, len }
        }
    }
}

/// Folds a full string using Unicode C+F case folding.
pub fn case_fold_string(s: &str) -> Vec<char> {
    let mut out = Vec::with_capacity(s.len());
    for c in s.chars() {
        out.extend_from_slice(case_fold_char(c).as_slice());
    }
    out
}

/// Matches `s[pos..]` against a pre-folded `pattern` (Unicode C+F case folding), returning
/// the byte offset in `s` where the match ends (aligned to a `char` boundary of `s`).
pub fn match_case_folded(s: &str, pos: usize, folded_pat: &[char]) -> Option<usize> {
    let mut cur = pos;
    let mut pi = 0usize;
    while pi < folded_pat.len() {
        let ch = s[cur..].chars().next()?;
        let folded = case_fold_char(ch);
        let slice = folded.as_slice();
        if pi + slice.len() > folded_pat.len() {
            return None;
        }
        if &folded_pat[pi..pi + slice.len()] != slice {
            return None;
        }
        pi += slice.len();
        cur += ch.len_utf8();
    }
    Some(cur)
}
