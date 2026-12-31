import CSaysoCore
import Foundation

/// How much SaySo edits a transcript before pasting it.
enum CleanupMode: String, CaseIterable, Identifiable {
    case off, tidy, clarify
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .tidy: return "Tidy"
        case .clarify: return "Clarify"
        }
    }
    var detail: String {
        switch self {
        case .off: return "Paste exactly what Phonon-2 heard."
        case .tidy: return "Remove filler words (um, uh), repeated words and false starts. Instant; never changes your wording otherwise."
        case .clarify: return "Tidy right away, then Apple\u{2019}s on-device model rewrites the text in short pieces to read clearly, keeping your meaning. Pieces not ready in time after you stop keep their Tidy text. Needs Apple Intelligence (macOS 26)."
        }
    }
}

/// Rule-based cleanup backed by the Rust core (`core/src/text_cleanup.rs`).
enum TextCleanup {
    static func tidy(_ text: String) -> String {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_text_tidy(p, n, &out) }
        guard RustCore.ok(rc, "sayso_text_tidy") else { sayso_buf_free(out); return text }
        return RustCore.takeString(out)
    }

    /// Applies custom words, one rule per line: `spoken => written` (case-insensitive, whole words). Lines starting with # are ignored.
    static func applyCustomWords(_ text: String, rules: String) -> String {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { tp, tn in
            RustCore.withUTF8(rules) { rp, rn in
                sayso_text_apply_custom_words(tp, tn, rp, rn, &out)
            }
        }
        guard RustCore.ok(rc, "sayso_text_apply_custom_words") else { sayso_buf_free(out); return text }
        return RustCore.takeString(out)
    }

    static func customRules(_ rules: String) -> [(from: String, to: String)] {
        var out = SaysoStrList(items: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(rules) { rp, rn in sayso_text_custom_rules(rp, rn, &out) }
        guard RustCore.ok(rc, "sayso_text_custom_rules") else { sayso_str_list_free(out); return [] }
        let flat = RustCore.takeStringList(out)
        var pairs: [(from: String, to: String)] = []
        pairs.reserveCapacity(flat.count / 2)
        var i = 0
        while i + 1 < flat.count {
            pairs.append((from: flat[i], to: flat[i + 1]))
            i += 2
        }
        return pairs
    }

    /// Whether applying the rules twice gives the same text as applying them once.
    static func customWordsIdempotent(_ rules: String) -> Bool {
        var out = false
        let rc = RustCore.withUTF8(rules) { rp, rn in sayso_text_custom_words_idempotent(rp, rn, &out) }
        guard RustCore.ok(rc, "sayso_text_custom_words_idempotent") else { return false }
        return out
    }

    /// Applies spoken self-corrections ("scratch that", "Tuesday, no, Wednesday", "at 3, I mean 4").
    static func corrections(_ text: String) -> String {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_text_corrections(p, n, &out) }
        guard RustCore.ok(rc, "sayso_text_corrections") else { sayso_buf_free(out); return text }
        return RustCore.takeString(out)
    }

    /// Capitalizes the first letter of the text and of every sentence.
    static func capitalizeSentences(_ text: String) -> String {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_text_capitalize_sentences(p, n, &out) }
        guard RustCore.ok(rc, "sayso_text_capitalize_sentences") else { sayso_buf_free(out); return text }
        return RustCore.takeString(out)
    }

    /// Joins transcript chunks, lowering chunk-start capitals on common non-name words mid-sentence.
    static func join(_ parts: [String]) -> String {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8Views(parts) { ptr, len in sayso_text_join(ptr, len, &out) }
        guard RustCore.ok(rc, "sayso_text_join") else {
            sayso_buf_free(out)
            return parts.filter { !$0.isEmpty }.joined(separator: " ")
        }
        return RustCore.takeString(out)
    }
}
