import CSaysoCore
import Foundation

/// The transcript of a dictation in progress, saved after every chunk so a crash, force quit or restart cannot lose a long
/// session. Both files are owner-only (`0o600`), managed atomically by the Rust core (`core/src/draft.rs`).
enum Draft {
    /// Where the files live. Tests and `--stream-test` use a temporary folder, so they never touch the user's real draft.
    static var folder = AppInfo.supportURL
    static var url: URL { folder.appendingPathComponent("unfinished-dictation.txt") }
    static var recoveredURL: URL { folder.appendingPathComponent("recovered-dictation.txt") }

    static func save(_ text: String) {
        guard !text.isEmpty else { return }
        let rc = RustCore.withUTF8(folder.path) { fp, fl in
            RustCore.withUTF8(text) { tp, tl in
                sayso_draft_save(fp, fl, tp, tl)
            }
        }
        RustCore.ok(rc, "sayso_draft_save")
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
