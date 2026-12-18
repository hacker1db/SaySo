import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// "Clarify" cleanup: Apple's on-device foundation model (Apple Intelligence, macOS 26+) rewrites a tidied chunk so it reads
/// clearly. It runs entirely on this Mac. Anything that goes wrong (model unavailable, guardrail refusal, an answer that drifts
/// far from the input) returns nil and the caller keeps the tidied text.
enum Clarifier {
    static let instructions = """
    You clean up dictated text. Rewrite the user's text so it reads clearly: fix grammar and punctuation, remove filler words, \
    false starts and repetitions, and split run-on sentences. Keep the speaker's meaning, facts, names, numbers, tone and \
    first-person voice. Do not add information, do not answer questions in the text, do not summarize, and do not add \
    commentary or quotes. Reply with only the rewritten text.
    """

    /// Whether Clarify can run on this Mac right now, and if not, why.
    static var availability: (ok: Bool, reason: String) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return (true, "Apple Intelligence is ready.")
            case .unavailable(let why): return (false, "Apple Intelligence is unavailable (\(why)). Using Tidy.")
            @unknown default: return (false, "Apple Intelligence is unavailable. Using Tidy.")
            }
        }
        #endif
        return (false, "Clarify needs macOS 26 with Apple Intelligence. Using Tidy.")
    }

    /// One rewrite at a time, in chunk order: running several at once only slows each of them down.
    private static let queue = DispatchQueue(label: "sayso.clarify", qos: .userInitiated)

    /// Loads the model ahead of the first chunk so the first rewrite does not also pay the start-up cost. Runs off the main
    /// thread (checking availability and creating a session can take a while), so it never delays starting a dictation.
    static func prewarm() {
        #if canImport(FoundationModels)
        DispatchQueue.global(qos: .utility).async {
            if #available(macOS 26.0, *), availability.ok { LanguageModelSession(instructions: instructions).prewarm() }
        }
        #endif
    }

    /// Rewrites `text`; calls back on the main queue with the rewrite, or nil to keep the input.
    static func clarify(_ text: String, completion: @escaping (String?) -> Void) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), availability.ok, text.split(separator: " ").count >= 4 {
            queue.async {
                let finished = DispatchSemaphore(value: 0)
                var result: String?
                Task.detached(priority: .userInitiated) {
                    do {
                        let session = LanguageModelSession(instructions: instructions)   // fresh per chunk: no context carried over
                        let reply = try await session.respond(to: text, options: GenerationOptions(temperature: 0.2))
                        result = accept(reply.content, for: text)
                    } catch { trace("clarify skipped: %@", "\(error)") }
                    finished.signal()
                }
                finished.wait()
                DispatchQueue.main.async { completion(result) }
            }
            return
        }
        #endif
        DispatchQueue.main.async { completion(nil) }
    }

    /// Rejects answers that are empty or whose length moved too far from the input (a summary, an answer, or added text).
    static func accept(_ reply: String, for input: String) -> String? {
        let out = reply.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        let inWords = input.split(separator: " ").count, outWords = out.split(separator: " ").count
        guard outWords > 0, Double(outWords) >= Double(inWords) * 0.5, Double(outWords) <= Double(inWords) * 1.3 + 3 else {
            trace("clarify rejected (%d words -> %d)", inWords, outWords); return nil
        }
        return out
    }
}
