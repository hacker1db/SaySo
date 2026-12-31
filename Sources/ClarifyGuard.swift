import CSaysoCore
import Foundation

/// The pure parts of Clarify: how text is split into pieces for the model, and whether a rewrite is safe to paste.
/// Backed by the pure-Rust core (`core/src/clarify_guard.rs`), with zero `NSRegularExpression` compilation.
enum ClarifyGuard {
    static let minSimilarity = 0.55
    static let maxDroppedRun = 5
    static let minKept = 0.7

    /// Splits text into pieces of about 25–40 words, at sentence ends where it can (then at commas, then anywhere).
    static func pieces(_ text: String, minWords: Int = 25, maxWords: Int = 40) -> [String] {
        var out = SaysoStrList(items: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_clarify_pieces(p, n, max(0, minWords), max(0, maxWords), &out) }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_pieces failed with \(rc)")
        return RustCore.takeStringList(out)
    }

    static func splitSentences(_ text: String) -> [String] {
        var out = SaysoStrList(items: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_clarify_split_sentences(p, n, &out) }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_split_sentences failed with \(rc)")
        return RustCore.takeStringList(out)
    }

    static func words(_ text: String) -> [String] {
        var out = SaysoStrList(items: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_clarify_words(p, n, &out) }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_words failed with \(rc)")
        return RustCore.takeStringList(out)
    }

    static func tokens(_ text: String) -> [String] {
        var out = SaysoStrList(items: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_clarify_tokens(p, n, &out) }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_tokens failed with \(rc)")
        return RustCore.takeStringList(out)
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        var out: Double = 0
        let rc = RustCore.withUTF8(a) { ap, an in
            RustCore.withUTF8(b) { bp, bn in
                sayso_clarify_similarity(ap, an, bp, bn, &out)
            }
        }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_similarity failed with \(rc)")
        return out
    }

    static func kept(_ input: [String], in output: [String]) -> [Bool] {
        guard !input.isEmpty else { return [] }
        let bytes = Array<UInt8>(unsafeUninitializedCapacity: input.count) { dst, initialized in
            let rc = RustCore.withUTF8Views(input) { ip, inLen in
                RustCore.withUTF8Views(output) { op, outLen in
                    sayso_clarify_kept(ip, inLen, op, outLen, dst.baseAddress)
                }
            }
            precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_kept failed with \(rc)")
            initialized = input.count
        }
        return bytes.map { $0 != 0 }
    }

    static func digits(_ text: String) -> [String] {
        var out = SaysoStrList(items: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_clarify_digits(p, n, &out) }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_digits failed with \(rc)")
        return RustCore.takeStringList(out)
    }

    static func names(_ text: String) -> Set<String> {
        var out = SaysoStrList(items: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(text) { p, n in sayso_clarify_names(p, n, &out) }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_names failed with \(rc)")
        return Set(RustCore.takeStringList(out))
    }

    static func clean(_ reply: String) -> String {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(reply) { p, n in sayso_clarify_clean(p, n, &out) }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_clean failed with \(rc)")
        return RustCore.takeString(out)
    }

    static func verdict(_ reply: String, for input: String) -> (text: String?, reason: String) {
        var accepted = false
        var outText = SaysoBuf(ptr: nil, len: 0, cap: 0)
        var outReason = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(reply) { rp, rn in
            RustCore.withUTF8(input) { ip, inLen in
                sayso_clarify_verdict(rp, rn, ip, inLen, &accepted, &outText, &outReason)
            }
        }
        precondition(rc == SAYSO_OK.rawValue, "sayso_clarify_verdict failed with \(rc)")
        let reason = RustCore.takeString(outReason)
        if accepted {
            return (RustCore.takeString(outText), reason)
        }
        sayso_buf_free(outText)
        return (nil, reason)
    }

    static func accept(_ reply: String, for input: String) -> String? { verdict(reply, for: input).text }
}
