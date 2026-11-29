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
        case .clarify: return "Tidy right away, then Apple\u{2019}s on-device model rewrites each chunk in the background to read clearly, keeping your meaning. Rewrites not ready 4 s after you stop keep their Tidy text. Needs Apple Intelligence (macOS 26)."
        }
    }
}

/// Rule-based cleanup. Pure functions so `scripts/test.sh` can check them without the app.
enum TextCleanup {
    /// Filler sounds that never carry meaning. "Like", "so" and "you know" are left alone: they often do.
    static let fillers = ["um", "umm", "uh", "uhh", "uh-huh", "er", "erm", "ah", "hmm", "hm", "mm", "mhm"]

    static func tidy(_ text: String) -> String {
        var s = " " + text + " "
        // 1. Fillers, with the comma or ellipsis that usually follows them: "So, um, we" -> "So, we".
        let filler = fillers.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        s = replace(s, "(?i)(?<=[\\s,.;:!?])(?:\(filler))(?:[,.…]+)?(?=\\s)", "")
        // 2. Immediate repeats of one to three words, kept once: "I want I want to" -> "I want to", "the the" -> "the".
        //    Numbers are left alone ("two two" can be a real value).
        for n in stride(from: 3, through: 1, by: -1) {
            let word = "[A-Za-z][A-Za-z'’]*"
            let phrase = Array(repeating: word, count: n).joined(separator: "\\s+")
            s = replace(s, "(?i)\\b(\(phrase))(?:[,.…-]*\\s+\\1)+\\b", "$1")
        }
        // 3. Spacing and punctuation left behind by the removals.
        s = replace(s, "\\s+([,.;:!?])", "$1")
        s = replace(s, ",(\\s*[,.;:!?])", "$1")
        s = replace(s, "^[\\s,.;:]+", "")
        s = replace(s, "\\s{2,}", " ")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return capitalizeSentences(s)
    }

    /// Applies custom words, one rule per line: `spoken => written` (case-insensitive, whole words). Lines starting with # are ignored.
    static func applyCustomWords(_ text: String, rules: String) -> String {
        var s = text
        for line in rules.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let arrow = trimmed.range(of: "=>") else { continue }
            let from = trimmed[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
            let to = trimmed[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !from.isEmpty else { continue }
            let pattern = "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: from).replacingOccurrences(of: "\\ ", with: "\\s+") + "(?![\\p{L}\\p{N}])"
            s = replace(s, pattern, NSRegularExpression.escapedTemplate(for: to))
        }
        return s
    }

    static func capitalizeSentences(_ text: String) -> String {
        var out = "", capitalize = true
        for ch in text {
            if capitalize, ch.isLetter { out.append(contentsOf: ch.uppercased()); capitalize = false; continue }
            out.append(ch)
            if ".!?".contains(ch) { capitalize = true } else if !ch.isWhitespace && !"\"'”’)".contains(ch) { capitalize = false }
        }
        return out
    }

    private static func replace(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}
