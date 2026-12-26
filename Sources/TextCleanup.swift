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

/// Rule-based cleanup. Pure functions so `scripts/test.sh` can check them without the app.
enum TextCleanup {
    /// Filler sounds that never carry meaning. "Like", "so" and "you know" are left alone: they often do, and so do the
    /// answers "uh-huh", "mhm" and "mm-hmm". Matched in lowercase or Capitalized form only, so "ER" (the hospital) stays.
    static let fillers = ["um", "umm", "uh", "uhh", "er", "erm", "ah", "hmm", "hm", "mm"]
    /// Fillers that are also units after a number ("5 mm"), so they are kept right after a digit.
    static let unitFillers: Set<String> = ["mm", "hm"]
    /// Words that are often said twice on purpose ("that that", "had had", "no no no", "bye bye").
    static let legitimateRepeats: Set<String> = ["that", "had", "is", "very", "really", "no", "bye", "ha", "so", "go"]

    static func tidy(_ text: String) -> String {
        var s = " " + text + " "
        // 1. Fillers, with the comma or ellipsis that usually follows them: "So, um, we" -> "So, we". A sentence's own period,
        //    question mark or dash stays: "Is it, um?" -> "Is it?".
        s = replace(s, fillerPattern, "")
        // 2. Immediate repeats of one to three words, kept once: "I want I want to" -> "I want to", "the the" -> "the".
        //    Numbers are left alone ("two two" can be a real value), and so are repeats across a sentence end, deliberate
        //    repeats ("very very", "no no no") and Capitalized names ("Walla Walla", "New York, New York").
        for n in stride(from: 3, through: 1, by: -1) { s = collapseRepeats(s, words: n) }
        // 3. Spacing and punctuation left behind by the removals.
        s = replace(s, "—\\s*—", "—")
        s = replace(s, "\\s+([,.;:!?])", "$1")
        s = replace(s, ",(\\s*[,.;:!?])", "$1")
        s = replace(s, "([.!?])\\s*\\.(?!\\.)", "$1")
        s = replace(s, "^[\\s,.;:—]+", "")
        s = replace(s, "\\s{2,}", " ")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return capitalizeSentences(s)
    }

    private static let fillerPattern: String = {
        func forms(_ w: String) -> [String] { [w, w.prefix(1).uppercased() + w.dropFirst()] }
        let plain = fillers.filter { !unitFillers.contains($0) }.flatMap(forms).map(NSRegularExpression.escapedPattern(for:))
        let units = fillers.filter { unitFillers.contains($0) }.flatMap(forms).map(NSRegularExpression.escapedPattern(for:))
        return "(?<=[\\s,.;:!?—(])(?:(?:\(plain.joined(separator: "|")))|(?<![0-9]\\s)(?:\(units.joined(separator: "|"))))(?:[,…]+)?(?=[\\s.?!—])"
    }()

    private static func collapseRepeats(_ s: String, words n: Int) -> String {
        let word = "[A-Za-z][A-Za-z'’]*"
        let phrase = Array(repeating: word, count: n).joined(separator: "\\s+")
        // No period in the separator: "It works. Works for me." is two sentences, not a stutter.
        let re = regex("(?i)\\b(\(phrase))(?:[,…-]*\\s+\\1)+\\b")
        let ns = s as NSString
        var out = s
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let unit = ns.substring(with: m.range(at: 1)), whole = ns.substring(with: m.range)
            if n == 1 && legitimateRepeats.contains(unit.lowercased()) { continue }
            let tokens = whole.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" })
            if tokens.allSatisfy({ $0.count > 1 && $0.first!.isUppercase && $0.dropFirst().contains(where: { $0.isLowercase }) }) { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: unit)
        }
        return out
    }

    /// Applies custom words, one rule per line: `spoken => written` (case-insensitive, whole words). Lines starting with # are ignored.
    static func applyCustomWords(_ text: String, rules: String) -> String {
        var s = text
        for (from, to) in customRules(rules) {
            let pattern = "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: from).replacingOccurrences(of: "\\ ", with: "\\s+") + "(?![\\p{L}\\p{N}])"
            s = replace(s, pattern, NSRegularExpression.escapedTemplate(for: to))
        }
        return s
    }

    static func customRules(_ rules: String) -> [(from: String, to: String)] {
        rules.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let arrow = trimmed.range(of: "=>") else { return nil }
            let from = trimmed[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
            let to = trimmed[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            return from.isEmpty ? nil : (from, to)
        }
    }

    /// Whether applying the rules twice gives the same text as applying them once. A rule like `deck => deck slides`
    /// is not, so text that already had the rules applied must not get them again.
    static func customWordsIdempotent(_ rules: String) -> Bool {
        customRules(rules).allSatisfy { applyCustomWords($0.to, rules: rules) == $0.to }
    }

    // MARK: Spoken self-corrections

    private static let correctionCues = "scratch that|delete that|strike that"
    private static let entityTypes: [String] = [
        "(?i:(?:mon|tues|wednes|thurs|fri|satur|sun)day)",
        "(?:January|February|March|April|May|June|July|August|September|October|November|December)",
        "(?:\\d+(?:[:.]\\d+)?(?:\\s?(?i:am|pm|a\\.m\\.|p\\.m\\.))?|(?i:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred))",
    ]

    /// Applies corrections the speaker made out loud. "Send it to Bob, scratch that, send it to Alice" keeps only the second
    /// clause ("scratch that", "delete that" and "strike that" drop the clause or sentence before them), and a value
    /// corrected by another of the same kind keeps the new one: "on Tuesday, no, Wednesday" -> "on Wednesday",
    /// "at 3, I mean 4" -> "at 4". Anything else is left exactly as it was.
    static func corrections(_ text: String) -> String {
        var s = text
        var changed = false
        // 1. Clause cues. The cue must stand alone between punctuation, so "scratch that itch" or "please delete that." stay.
        let cue = regex("(?i)(^|[.!?,;—]\\s*)(\(correctionCues))\\s*([.!?,;—]+|$)")
        var from = 0
        while true {
            let ns = s as NSString
            guard from < ns.length, let m = cue.firstMatch(in: s, range: NSRange(location: from, length: ns.length - from)) else { break }
            let lead = m.range(at: 1), cueRange = m.range(at: 2)
            guard !ns.substring(to: cueRange.location).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                from = m.range.location + m.range.length; continue   // nothing before the cue to take back
            }
            let leadMark = ns.substring(with: lead).trimmingCharacters(in: .whitespaces)
            // At the start of a sentence the cue takes back the previous sentence; inside one, the sentence so far.
            let start = sentenceStart(in: ns, before: ".!?".contains(leadMark) && !leadMark.isEmpty ? lead.location : cueRange.location)
            s = ns.replacingCharacters(in: NSRange(location: start, length: m.range.location + m.range.length - start), with: " ")
            from = start; changed = true
        }
        // 2. Same-kind replacements, repeated so "Monday, no, Tuesday, no, Wednesday" ends on Wednesday.
        for type in entityTypes {
            let pattern = "(?<![\\p{L}\\p{N}])(\(type))(?:\\s*[,—]\\s*(?i:no|actually|sorry|wait|I mean|or rather|make that)\\s*[,—]?\\s+|\\s+(?i:I mean|or rather|make that)\\s*,?\\s+)(\(type))(?![\\p{L}\\p{N}])"
            while true {
                let next = replace(s, pattern, "$2")
                if next == s { break }
                s = next; changed = true
            }
        }
        guard changed else { return text }
        s = replace(s, "\\s+([,.;:!?])", "$1")
        s = replace(s, "^[\\s,.;:—]+", "")
        s = replace(s, "\\s{2,}", " ")
        return capitalizeSentences(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Index just after the last sentence end (. ! ?) before `index`, or 0.
    private static func sentenceStart(in ns: NSString, before index: Int) -> Int {
        var i = index - 1
        while i >= 0 {
            if let scalar = Unicode.Scalar(ns.character(at: i)), ".!?".unicodeScalars.contains(scalar) { return i + 1 }
            i -= 1
        }
        return 0
    }

    // MARK: Capitals and joining

    private static let abbreviations: Set<String> = ["e.g.", "i.e.", "vs.", "mr.", "mrs.", "ms.", "dr.", "approx.", "cf."]

    /// Capitalizes the first letter of the text and of every sentence: a letter after `.`, `!` or `?` and whitespace (so
    /// "example.com" and "e.g." stay as they are). Common abbreviations such as "e.g." and "Dr." do not end a sentence.
    static func capitalizeSentences(_ text: String) -> String {
        var out = "", capitalize = true, sawEnd = false
        for ch in text {
            if capitalize, ch.isLetter { out.append(contentsOf: ch.uppercased()); capitalize = false; sawEnd = false; continue }
            out.append(ch)
            if ".!?".contains(ch) {
                sawEnd = true; capitalize = false
            } else if ch.isWhitespace {
                if sawEnd { capitalize = !endsWithAbbreviation(out); sawEnd = false }
            } else if sawEnd, "\"'”’)".contains(ch) {
                continue   // closing quote or bracket after the period
            } else if capitalize, "\"'“‘(".contains(ch) {
                continue   // opening quote or bracket before the first word
            } else {
                capitalize = false; sawEnd = false
            }
        }
        return out
    }

    private static func endsWithAbbreviation(_ s: String) -> Bool {
        let last = s.split(whereSeparator: { $0.isWhitespace }).last.map { $0.lowercased() } ?? ""
        return abbreviations.contains(last.trimmingCharacters(in: CharacterSet(charactersIn: "(\"“")))
    }

    /// Words that are never names, so a chunk that starts with one in the middle of a sentence can be lowercased.
    private static let joinLowercase: Set<String> = [
        "a", "an", "the", "and", "but", "or", "nor", "so", "yet", "for", "to", "of", "in", "on", "at", "by", "with", "from",
        "into", "about", "as", "if", "then", "than", "that", "this", "these", "those", "which", "who", "what", "when", "where",
        "while", "because", "it", "its", "it's", "we", "we're", "you", "you're", "they", "they're", "he", "she", "is", "are",
        "was", "were", "be", "been", "have", "has", "had", "do", "does", "did", "can", "could", "will", "would", "should",
        "not", "just", "also", "there", "here", "my", "our", "your", "their", "his", "her", "me", "us", "them", "all", "some",
    ]

    /// Joins transcript chunks. Chunks are cut at pauses, often mid-sentence. When the previous chunk does not end a sentence,
    /// a capital the next chunk got only for starting a chunk ("we went to the store And then") is lowered for common words
    /// ("we went to the store and then"). Names and "I" are never lowered.
    static func join(_ parts: [String]) -> String {
        var out = ""
        for raw in parts {
            var part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            if !out.isEmpty {
                let tail = out.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’) "))
                if let end = tail.last, !".!?:…".contains(end) {
                    let first = part.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" })
                    if first.count > 1 || first == "A", joinLowercase.contains(first.lowercased()),
                       first.first!.isUppercase, first.dropFirst().allSatisfy({ !$0.isUppercase }) {
                        part = first.prefix(1).lowercased() + part.dropFirst()
                    }
                }
                out += " "
            }
            out += part
        }
        return out
    }

    // MARK: Regular expressions

    private static let cacheLock = NSLock()
    private static var cache: [String: NSRegularExpression] = [:]
    private static let never = try! NSRegularExpression(pattern: "(?!)")

    /// Compiled once per pattern: cleanup runs on every chunk, and custom words add patterns of their own.
    static func regex(_ pattern: String) -> NSRegularExpression {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let re = cache[pattern] { return re }
        let re = (try? NSRegularExpression(pattern: pattern)) ?? never
        if cache.count > 512 { cache.removeAll() }
        cache[pattern] = re
        return re
    }

    static func replace(_ s: String, _ pattern: String, _ template: String) -> String {
        regex(pattern).stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}
