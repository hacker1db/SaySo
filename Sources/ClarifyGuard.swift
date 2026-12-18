import Foundation

/// The pure parts of Clarify: how text is split into pieces for the model, and whether a rewrite is safe to paste.
/// No FoundationModels here, so `scripts/test.sh` checks them.
enum ClarifyGuard {
    /// Openings of an assistant reply rather than a rewrite ("Sure! Here is the text:").
    static let preamble = "^(?i)(?:sure\\b|certainly\\b|of course\\b|here(?:'s|’s| is| are)\\b|okay,? here\\b|the rewritten\\b|rewritten text\\b|i'm sorry\\b|i’m sorry\\b|i am sorry\\b|i cannot\\b|i can't\\b|i can’t\\b|as an ai\\b|i apologi[sz]e\\b)"
    static let minSimilarity = 0.55
    /// A rewrite may drop fillers and false starts, not whole clauses: at most this many input words in a row may go missing…
    static let maxDroppedRun = 5
    /// …and at least this share of the input's words must still be there.
    static let minKept = 0.7

    /// Splits text into pieces of about 25–40 words, at sentence ends where it can (then at commas, then anywhere).
    static func pieces(_ text: String, minWords: Int = 25, maxWords: Int = 40) -> [String] {
        let sentences = splitSentences(text).flatMap { splitLong($0, maxWords: maxWords) }
        var out: [String] = [], current: [String] = [], count = 0
        for s in sentences {
            let n = words(s).count
            if count > 0, count + n > maxWords, count >= minWords || count + n > maxWords * 3 / 2 {
                out.append(current.joined(separator: " ")); current = []; count = 0
            }
            current.append(s); count += n
        }
        if !current.isEmpty {
            // A short tail joins the piece before it rather than going to the model on its own.
            if let last = out.last, count < 8, words(last).count + count <= maxWords + 10 {
                out[out.count - 1] = last + " " + current.joined(separator: " ")
            } else {
                out.append(current.joined(separator: " "))
            }
        }
        return out
    }

    static func splitSentences(_ text: String) -> [String] {
        let ns = text as NSString
        let re = TextCleanup.regex("[^.!?]+(?:[.!?]+[\"'”’)]*|$)")
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// A sentence longer than `maxWords` split at commas, or into even runs of words when it has none.
    private static func splitLong(_ sentence: String, maxWords: Int) -> [String] {
        let w = sentence.split(separator: " ")
        guard w.count > maxWords else { return [sentence] }
        var out: [String] = [], current: [Substring] = []
        for word in w {
            current.append(word)
            if current.count >= maxWords || (current.count >= maxWords / 2 && word.hasSuffix(",")) {
                out.append(current.joined(separator: " ")); current = []
            }
        }
        if !current.isEmpty { out.append(current.joined(separator: " ")) }
        return out
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    /// Lowercased words without punctuation, for comparing input and rewrite.
    static func tokens(_ text: String) -> [String] {
        words(text).map { $0.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }.filter { !$0.isEmpty }
    }

    /// 2·LCS / (|a| + |b|) over word tokens: 1 for the same words in the same order, 0 for nothing in common.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = tokens(a), y = tokens(b)
        guard !x.isEmpty || !y.isEmpty else { return 1 }
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var prev = [Int](repeating: 0, count: y.count + 1), cur = prev
        for i in 1...x.count {
            for j in 1...y.count { cur[j] = x[i - 1] == y[j - 1] ? prev[j - 1] + 1 : max(prev[j], cur[j - 1]) }
            swap(&prev, &cur)
        }
        return 2 * Double(prev[y.count]) / Double(x.count + y.count)
    }

    /// For each input token, whether it is part of the longest common subsequence with the output.
    static func kept(_ input: [String], in output: [String]) -> [Bool] {
        let n = input.count, m = output.count
        guard n > 0, m > 0 else { return [Bool](repeating: false, count: n) }
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = input[i] == output[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var flags = [Bool](repeating: false, count: n), i = 0, j = 0
        while i < n && j < m {
            if input[i] == output[j] { flags[i] = true; i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
        }
        return flags
    }

    /// Every run of digits, with thousands separators removed ("1,000" -> "1000"), sorted.
    static func digits(_ text: String) -> [String] {
        let plain = TextCleanup.replace(text, "(?<=\\d)[,](?=\\d{3}(?!\\d))", "")
        let ns = plain as NSString
        return TextCleanup.regex("\\d+").matches(in: plain, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }.sorted()
    }

    /// Capitalized words that do not start a sentence: names, places, products. "I" and its contractions are not counted.
    static func names(_ text: String) -> Set<String> {
        var out = Set<String>(), sentenceStart = true
        for raw in text.split(whereSeparator: { $0.isWhitespace }) {
            let word = String(raw).trimmingCharacters(in: CharacterSet.letters.union(.decimalDigits).inverted)
            let stem = word.replacingOccurrences(of: "’s", with: "").replacingOccurrences(of: "'s", with: "")
            if !sentenceStart, let first = stem.first, first.isUppercase, stem.count > 1,
               !["I'm", "I’m", "I'll", "I’ll", "I've", "I’ve", "I'd", "I’d"].contains(word) {
                out.insert(stem)
            }
            let core = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)"))
            sentenceStart = core.last.map { ".!?:".contains($0) } ?? false
        }
        return out
    }

    /// Strips quotes and `<dictation>` tags the model may echo.
    static func clean(_ reply: String) -> String {
        var out = TextCleanup.replace(reply, "</?dictation>", "")
        out = out.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The rewrite to use, or nil to keep the input, with the reason (counts and categories only, never dictated words). Rejects a rewrite that is empty, much shorter or longer,
    /// reads like an assistant's reply, changes or drops a number or a name, or shares too few words with the input.
    static func verdict(_ reply: String, for input: String) -> (text: String?, reason: String) {
        let out = clean(reply)
        let inWords = words(input).count, outWords = words(out).count
        guard outWords > 0, Double(outWords) >= Double(inWords) * 0.5, Double(outWords) <= Double(inWords) * 1.3 + 3 else {
            return (nil, "length \(inWords) -> \(outWords) words")
        }
        let opening = TextCleanup.regex(preamble)
        let starts: (String) -> Bool = { opening.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
        if starts(out) && !starts(input) { return (nil, "assistant preamble") }
        if digits(out) != digits(input) { return (nil, "numbers changed") }
        let outText = " " + TextCleanup.replace(out, "[^\\p{L}\\p{N}'’]+", " ") + " "
        if names(input).contains(where: { !outText.contains(" \($0) ") && !outText.contains(" \($0)'s ") && !outText.contains(" \($0)’s ") }) {
            return (nil, "dropped a name")   // never the name: reasons go to the log, transcripts must not
        }
        let sim = similarity(input, out)
        if sim < minSimilarity { return (nil, String(format: "similarity %.2f", sim)) }
        let flags = kept(tokens(input), in: tokens(out))
        var run = 0, longest = 0
        for k in flags { run = k ? 0 : run + 1; longest = max(longest, run) }
        if longest > maxDroppedRun { return (nil, "dropped \(longest) words in a row") }
        let share = flags.isEmpty ? 1 : Double(flags.filter { $0 }.count) / Double(flags.count)
        if share < minKept { return (nil, String(format: "kept %.0f%% of the words", share * 100)) }
        return (out, "ok")
    }

    static func accept(_ reply: String, for input: String) -> String? { verdict(reply, for: input).text }
}
