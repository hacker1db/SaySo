import Foundation

/// Which build this is, from Info.plist keys that scripts/build.sh sets.
///
/// A **nightly** build (`SAYSO_CHANNEL=nightly`) is a separate app that runs side by side with the stable one. It has its own
/// bundle identifier (`dev.hacker1db.personal-dictation.nightly`, so its own settings and macOS permissions), its own
/// Application Support folder (model, compiled model, draft), log file and Keychain signing key, and a different default
/// shortcut so one key press never starts both apps.
enum AppInfo {
    private static let info = Bundle.main.infoDictionary ?? [:]
    private static func value(_ key: String) -> String? {
        guard let s = info[key] as? String, !s.isEmpty, !s.hasPrefix("$(") else { return nil }
        return s
    }

    static var isNightly: Bool { value("SaysoChannel") == "nightly" }
    static var name: String { isNightly ? "SaySo Nightly" : "SaySo" }
    static var version: String { value("CFBundleShortVersionString") ?? "dev" }
    static var build: String? { value("CFBundleVersion") }
    /// Branch or tag the build came from, and its commit (short), when the build recorded them.
    static var ref: String? { value("SaysoRef") }
    static var commit: String? { value("SaysoCommit").map { String($0.prefix(7)) } }

    /// "SaySo 0.2.4" or "SaySo Nightly 0.2.3-nightly.20261201.7".
    static var title: String { "\(name) \(version)" }
    /// "feat/foundry-speech-engine @ abc1234", or nil for a plain local build.
    static var source: String? {
        switch (ref, commit) {
        case let (r?, c?): return "\(r) @ \(c)"
        case let (r?, nil): return r
        case let (nil, c?): return c
        default: return nil
        }
    }

    /// ~/Library/Application Support/Sayso (stable) or …/Sayso Nightly.
    static var supportURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(isNightly ? "Sayso Nightly" : "Sayso", isDirectory: true)
    }
    static var logURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(isNightly ? "Logs/Sayso Nightly.log" : "Logs/Sayso.log")
    }
    static var keychainService: String { isNightly ? "dev.hacker1db.sayso.nightly.model-cache" : "dev.hacker1db.sayso.model-cache" }

    /// Nightly defaults to right ⌥ and ⌃⌥⇧Space so it never answers the stable app's ⌘ double-tap or ⌃⌥Space.
    static var defaultTrigger: ShortcutTrigger { isNightly ? .rightOption : .eitherCommand }
    static var backupUsesShift: Bool { isNightly }
}
