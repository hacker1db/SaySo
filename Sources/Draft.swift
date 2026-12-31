import CSaysoCore
import Foundation

/// The transcript of a dictation in progress, saved after every chunk so a crash, force quit or restart cannot lose a long
/// session. Both files are owner-only (`0o600`). Recovery is in the Rust core (`core/src/draft.rs`); the save on the hot path is here.
enum Draft {
    /// Where the files live. Tests and `--stream-test` use a temporary folder, so they never touch the user's real draft.
    static var folder = AppInfo.supportURL
    static var url: URL { folder.appendingPathComponent("unfinished-dictation.txt") }
    static var recoveredURL: URL { folder.appendingPathComponent("recovered-dictation.txt") }

    /// Written in Swift, not through the Rust core: this runs on the main queue before every delivery, and Rust's
    /// `sync_all` is F_FULLFSYNC on macOS (about 6 ms a save). A plain fsync is about 0.3 ms.
    /// The temporary file is owner-only from creation and never follows a link; launch cleanup in the Rust core removes
    /// a `.sayso-draft-*.tmp` left by a crash.
    static func save(_ text: String) {
        guard !text.isEmpty else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = folder.appendingPathComponent(".sayso-draft-\(UUID().uuidString).tmp").path
        let fd = open(temp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        var bytes = Array(text.utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + written, bytes.count - written) }
            if n < 0 { if errno == EINTR { continue }; break }
            written += n
        }
        let ok = written == bytes.count && fsync(fd) == 0
        close(fd)
        bytes.removeAll()
        if !ok || rename(temp, url.path) != 0 { unlink(temp) }
    }

    static func clear() {
        let rc = RustCore.withUTF8(folder.path) { fp, fl in sayso_draft_clear(fp, fl) }
        RustCore.ok(rc, "sayso_draft_clear")
    }

    /// Call once at launch, before any dictation: moves any live draft aside into `recovered-dictation.txt`.
    static func keepInterrupted() {
        let rc = RustCore.withUTF8(folder.path) { fp, fl in sayso_draft_keep_interrupted(fp, fl) }
        RustCore.ok(rc, "sayso_draft_keep_interrupted")
    }

    static func recoverable() -> String? {
        var has = false
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(folder.path) { fp, fl in sayso_draft_recoverable(fp, fl, &has, &out) }
        guard RustCore.ok(rc, "sayso_draft_recoverable"), has else {
            sayso_buf_free(out)
            return nil
        }
        return RustCore.takeString(out)
    }

    static func clearRecoverable() {
        let rc = RustCore.withUTF8(folder.path) { fp, fl in sayso_draft_clear_recoverable(fp, fl) }
        RustCore.ok(rc, "sayso_draft_clear_recoverable")
    }
}
