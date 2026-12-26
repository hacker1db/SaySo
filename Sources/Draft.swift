import Foundation

/// The transcript of a dictation in progress, saved after every chunk so a crash, force quit or restart cannot lose a long
/// session. Both files are owner-only, in ~/Library/Application Support/Sayso (or Sayso Nightly):
/// - `unfinished-dictation.txt`: the dictation running now. Deleted once its text reaches the clipboard or you cancel it.
/// - `recovered-dictation.txt`: text an earlier run left behind, moved here at launch. Only the user recovering it deletes it,
///   so starting, finishing or cancelling a new dictation can never lose it.
enum Draft {
    /// Where the files live. Tests and `--stream-test` use a temporary folder, so they never touch the user's real draft.
    static var folder = AppInfo.supportURL
    static var url: URL { folder.appendingPathComponent("unfinished-dictation.txt") }
    static var recoveredURL: URL { folder.appendingPathComponent("recovered-dictation.txt") }

    static func save(_ text: String) {
        guard !text.isEmpty else { return }
        _ = write(text, to: url)
    }
    static func clear() { try? FileManager.default.removeItem(at: url) }

    /// Call once at launch, before any dictation: whatever is in the live file belongs to a run that never finished. Text
    /// recovered earlier and not collected yet is kept in front of it. The live file is deleted only after the move succeeded.
    static func keepInterrupted() {
        guard let interrupted = read(url) else { return }
        let text = [recoverable(), interrupted].compactMap { $0 }.joined(separator: "\n\n")
        if write(text, to: recoveredURL) { clear() }
    }
    static func recoverable() -> String? { read(recoveredURL) }
    static func clearRecoverable() { try? FileManager.default.removeItem(at: recoveredURL) }

    private static func read(_ url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }
    private static func write(_ text: String, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try Data(text.utf8).write(to: url, options: [.atomic]) } catch { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    }
}
