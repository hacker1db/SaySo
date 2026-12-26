import AppKit
import AVFoundation
import SwiftUI

// MARK: - Model

/// UI state shared by the menu, the home window and the recording pill.
/// Stores settings and word/time counters only — never transcripts.
final class AppModel: ObservableObject {
    enum Phase { case idle, starting, listening, finishing }

    @Published var phase: Phase = .idle
    @Published var level: Float = 0
    @Published var status = "Ready"
    @Published var micGranted = false
    @Published var modelReady = false
    @Published var axGranted = false
    @Published var trigger: ShortcutTrigger { didSet { save(trigger.rawValue, "trigger") } }
    @Published var cleanupMode: CleanupMode { didSet { save(cleanupMode.rawValue, "cleanupMode"); onCleanupModeChanged() } }
    @Published var customWords: String { didSet { save(customWords, "customWords") } }
    @Published var fixCorrections: Bool { didSet { save(fixCorrections, "fixCorrections") } }
    @Published var clarifyWait: Double { didSet { save(clarifyWait, "clarifyWait") } }
    @Published var trimSilence: Bool { didSet { save(trimSilence, "trimSilence") } }
    @Published var normalizeLevel: Bool { didSet { save(normalizeLevel, "normalizeLevel") } }
    @Published var speechEngine: SpeechEngineChoice { didSet { save(speechEngine.rawValue, "speechEngine"); onEngineChanged() } }
    @Published var foundryResource: String { didSet { save(foundryResource, "foundryResource") } }
    @Published var foundryModel: String { didSet { save(foundryModel, "foundryModel"); onEngineChanged() } }
    @Published var foundryProtocol: FoundryProtocol { didSet { save(foundryProtocol.rawValue, "foundryProtocol"); onEngineChanged() } }
    @Published private(set) var totalWords: Int
    @Published private(set) var totalSeconds: Double
    @Published private(set) var streak: Int
    private var lastDay: String
    private let persist: Bool

    var onToggle: () -> Void = {}
    var onCancel: () -> Void = {}
    var onPermissions: () -> Void = {}
    var onAccessibility: () -> Void = {}
    var onCopyLast: () -> Void = {}
    var onCloseWindow: () -> Void = {}
    var onQuit: () -> Void = {}
    var onDownloadModel: () -> Void = {}
    @Published var downloadProgress: Double?
    var onTriggerChanged: () -> Void = {}
    var onEngineChanged: () -> Void = {}
    var onCleanupModeChanged: () -> Void = {}

    init(persist: Bool = true) {
        let d = UserDefaults.standard
        self.persist = persist
        trigger = persist ? (ShortcutTrigger(rawValue: d.string(forKey: "trigger") ?? "") ?? AppInfo.defaultTrigger) : AppInfo.defaultTrigger
        cleanupMode = persist ? (CleanupMode(rawValue: d.string(forKey: "cleanupMode") ?? "") ?? .tidy) : .tidy
        customWords = persist ? (d.string(forKey: "customWords") ?? "say so => SaySo") : "say so => SaySo"
        fixCorrections = persist ? (d.object(forKey: "fixCorrections") as? Bool ?? true) : true
        clarifyWait = persist ? (d.object(forKey: "clarifyWait") as? Double).flatMap { AppModel.clarifyWaits.contains($0) ? $0 : nil } ?? 2 : 2
        trimSilence = persist ? (d.object(forKey: "trimSilence") as? Bool ?? true) : true
        normalizeLevel = persist ? (d.object(forKey: "normalizeLevel") as? Bool ?? true) : true
        speechEngine = persist ? (SpeechEngineChoice(rawValue: d.string(forKey: "speechEngine") ?? "") ?? .local) : .local
        foundryResource = persist ? (d.string(forKey: "foundryResource") ?? "") : ""
        let savedModel = persist ? (d.string(forKey: "foundryModel") ?? FoundryConfig.defaultModel) : FoundryConfig.defaultModel
        foundryModel = savedModel
        foundryProtocol = persist
            ? (FoundryProtocol(rawValue: d.string(forKey: "foundryProtocol") ?? "") ?? FoundryConfig.inferredProtocol(forModel: savedModel))
            : FoundryConfig.inferredProtocol(forModel: savedModel)
        totalWords = persist ? d.integer(forKey: "statWords") : 0
        totalSeconds = persist ? d.double(forKey: "statSeconds") : 0
        streak = persist ? d.integer(forKey: "statStreak") : 0
        lastDay = persist ? (d.string(forKey: "statLastDay") ?? "") : ""
    }

    /// How long Clarify may keep working after you stop, in seconds.
    static let clarifyWaits: [Double] = [0, 1, 2, 4]

    var wordsPerMinute: Int { totalSeconds < 1 ? 0 : Int((Double(totalWords) / (totalSeconds / 60)).rounded()) }
    var userFirstName: String { NSFullUserName().split(separator: " ").first.map(String.init) ?? "" }

    func refreshPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let model = LocalTranscriber.modelInstalled
        let ax = AXIsProcessTrusted()
        if micGranted != mic { micGranted = mic }
        if modelReady != model { modelReady = model }
        if axGranted != ax { axGranted = ax }
    }

    /// Counts only. `seconds` is how long the microphone was open.
    func record(words: Int, seconds: Double, now: Date = Date()) {
        guard words > 0 else { return }
        totalWords += words
        totalSeconds += max(seconds, 1)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: now)
        let yesterday = f.string(from: now.addingTimeInterval(-86_400))
        if lastDay != today { streak = lastDay == yesterday ? streak + 1 : 1; lastDay = today }
        save(totalWords, "statWords"); save(totalSeconds, "statSeconds"); save(streak, "statStreak"); save(lastDay, "statLastDay")
    }

    func resetStats() {
        totalWords = 0; totalSeconds = 0; streak = 0; lastDay = ""
        for k in ["statWords", "statSeconds", "statStreak", "statLastDay"] where persist { UserDefaults.standard.removeObject(forKey: k) }
    }

    private func save(_ value: Any, _ key: String) { if persist { UserDefaults.standard.set(value, forKey: key) } }

    static func preview() -> AppModel {
        let m = AppModel(persist: false)
        m.totalWords = 12_840; m.totalSeconds = 5_640; m.streak = 6
        m.micGranted = true; m.modelReady = true; m.axGranted = true
        m.status = "Ready · Double-tap ⌘ to dictate"
        return m
    }
}

// MARK: - Theme

struct Theme {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }
    var canvas: Color { dark ? Color(hex: 0x141318) : Color(hex: 0xF3EFE9) }
    var sheet: Color { dark ? Color(hex: 0x1D1C22) : Color(hex: 0xFCFBF8) }
    var card: Color { dark ? Color(hex: 0x26252C) : Color(hex: 0xF4F1EC) }
    var line: Color { dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07) }
    var ink: Color { dark ? Color(hex: 0xF2EFEA) : Color(hex: 0x1E1B22) }
    var muted: Color { dark ? Color(hex: 0xA19EA8) : Color(hex: 0x6E6A73) }
    var selection: Color { dark ? Color.white.opacity(0.07) : Color(hex: 0xE8E2D9) }
    static let ember = Color(hex: 0xF08A5D)
    static let honey = Color(hex: 0xF9C784)
    static let ok = Color(hex: 0x3BAA7A)
    static let warn = Color(hex: 0xE0A23B)
    static let hero = LinearGradient(colors: [Color(hex: 0x17112E), Color(hex: 0x2E1A4A), Color(hex: 0x123F52)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Shared pieces

/// Bars that breathe with `level` (0…1). Used in the pill (live mic) and the hero (decorative).
/// Microphone with rings that grow with the input level. Completely still when the mic hears nothing.
struct MicPulse: View {
    var level: Float
    var color: Color = .white
    var glyph: CGFloat = 12

    var body: some View {
        // Ignore room noise so the rings only react to real sound.
        let v = CGFloat(level < 0.15 ? 0 : min(1, (level - 0.15) / 0.85))
        ZStack {
            Circle().stroke(color.opacity(0.35 * v), lineWidth: 1.5).scaleEffect(1 + 0.9 * v)
            Circle().stroke(color.opacity(0.6 * v), lineWidth: 1.5).scaleEffect(1 + 0.45 * v)
            Image(systemName: "mic.fill").font(.system(size: glyph, weight: .semibold)).foregroundStyle(color)
        }
        .frame(width: glyph * 1.9, height: glyph * 1.9)
        .animation(.easeOut(duration: 0.12), value: v)
        .accessibilityHidden(true)
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.25)))
    }
}

struct SoftButton: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Capsule().fill(prominent ? Color.white : Color.primary.opacity(0.08)))
            .foregroundStyle(prominent ? Color.black : Color.primary)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Main window

enum Page: String, CaseIterable, Identifiable {
    case home, statistics, shortcut, engine, cleanup, permissions, privacy
    var id: String { rawValue }
    var title: String { ["Home", "Statistics", "Shortcut", "Speech engine", "Cleanup", "Permissions", "Privacy"][Page.allCases.firstIndex(of: self)!] }
    var icon: String {
        switch self {
        case .home: return "house"
        case .statistics: return "chart.bar"
        case .shortcut: return "command"
        case .engine: return "cpu"
        case .cleanup: return "wand.and.stars"
        case .permissions: return "checkmark.shield"
        case .privacy: return "lock"
        }
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @State private var page: Page
    @Environment(\.colorScheme) private var scheme
    private let scrolls: Bool // ImageRenderer draws ScrollView content blank, so previews lay out flat

    init(model: AppModel, page: Page = .home, scrolls: Bool = true) {
        self.model = model
        self.scrolls = scrolls
        _page = State(initialValue: page)
    }

    var body: some View {
        let theme = Theme(scheme)
        HStack(spacing: 0) {
            sidebar(theme)
            Group {
                if scrolls { ScrollView { content } } else { content.frame(maxHeight: .infinity, alignment: .top) }
            }
            .background(RoundedRectangle(cornerRadius: 22).fill(theme.sheet))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(theme.line))
            .padding(.vertical, 12).padding(.trailing, 12)
        }
        .foregroundStyle(theme.ink)
        .background(theme.canvas)
        .frame(minWidth: 860, minHeight: 580)
    }

    private var content: some View {
        Group {
            switch page {
            case .home: HomePage(model: model, go: { page = $0 })
            case .statistics: StatisticsPage(model: model)
            case .shortcut: ShortcutPage(model: model)
            case .permissions: PermissionsPage(model: model)
            case .engine: EnginePage(model: model)
            case .cleanup: CleanupPage(model: model)
            case .privacy: PrivacyPage(model: model)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sidebar(_ theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "mic.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ember).frame(width: 22, height: 20)
                Text(AppInfo.name).font(.system(size: 22, weight: .semibold, design: .serif))
            }
            .padding(.horizontal, 12).padding(.top, 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppInfo.version).font(.system(size: 11, design: .monospaced))
                if let source = AppInfo.source { Text(source).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle) }
            }
            .foregroundStyle(theme.muted).textSelection(.enabled)
            .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 22)

            ForEach(Page.allCases) { p in
                Button { page = p } label: {
                    HStack(spacing: 12) {
                        Image(systemName: p.icon).frame(width: 18)
                        Text(p.title)
                        Spacer()
                        if p == .permissions && !(model.micGranted && model.modelReady && model.axGranted) {
                            Circle().fill(Theme.warn).frame(width: 7, height: 7)
                        }
                    }
                    .font(.system(size: 14, weight: page == p ? .semibold : .regular))
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10).fill(page == p ? theme.selection : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            statusChip(theme)
            Button { model.onCopyLast() } label: {
                Label("Copy last transcript", systemImage: "doc.on.clipboard").font(.system(size: 13))
            }
            .buttonStyle(.plain).foregroundStyle(theme.muted).padding(.horizontal, 12).padding(.top, 12)
            Button { model.onCloseWindow() } label: {
                Label("Close window (keep running)", systemImage: "xmark.square").font(.system(size: 13))
            }
            .buttonStyle(.plain).foregroundStyle(theme.muted).padding(.horizontal, 12).padding(.top, 8)
            .help("SaySo stays in the menu bar and the shortcut keeps working")
            Button { model.onQuit() } label: {
                Label("Quit \(AppInfo.name)", systemImage: "power").font(.system(size: 13))
            }
            .buttonStyle(.plain).foregroundStyle(theme.muted).padding(.horizontal, 12).padding(.vertical, 8)
            .help("Stop SaySo completely; the shortcut stops working until you reopen it")
        }
        .padding(.horizontal, 12)
        .frame(width: 228)
    }

    private func statusChip(_ theme: Theme) -> some View {
        HStack(spacing: 8) {
            Circle().fill(model.phase == .idle ? Theme.ok : Theme.ember).frame(width: 8, height: 8)
            Text(model.status).font(.system(size: 12)).foregroundStyle(theme.muted).lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(theme.sheet))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.line))
    }
}

struct HomePage: View {
    @ObservedObject var model: AppModel
    var go: (Page) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 26) {
            Text(model.userFirstName.isEmpty ? "Welcome back" : "Welcome back, \(model.userFirstName)")
                .font(.system(size: 30, weight: .semibold))

            HStack(alignment: .top, spacing: 18) {
                hero
                stats(theme)
            }

            HStack(spacing: 12) {
                check("Microphone", model.micGranted)
                check("Local model", model.modelReady)
                check("Auto-paste", model.axGranted)
                Spacer()
            }

            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "lock.shield").font(.system(size: 22)).foregroundStyle(theme.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nothing you say is kept").font(.system(size: 15, weight: .semibold))
                    Text("Audio is transcribed on this Mac by Phonon-2 and is never saved or sent anywhere. SaySo keeps only word counts for the stats above — no transcript history.")
                        .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
        }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                (Text("Talk, ") + Text("don’t type.").italic())
                    .font(.system(size: 30, weight: .regular, design: .serif))
                    .fixedSize(horizontal: false, vertical: true) // wrap rather than truncate in narrow windows
                HStack(spacing: 6) {
                    Text(model.trigger.isModifierGesture ? "Double-tap" : "Press")
                    KeyCap(text: model.trigger.keyCap)
                    Text("to talk.")
                }
                .font(.system(size: 14))
                Text("\(model.trigger.stopHint.capitalizedFirst) to finish and paste.")
                    .font(.system(size: 14)).opacity(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                Button(model.phase == .idle ? "Try it now" : "Stop & paste") { model.onToggle() }
                    .buttonStyle(SoftButton(prominent: true))
                    .padding(.top, 8)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            ZStack {
                ForEach(1...3, id: \.self) { i in
                    Circle().stroke(Theme.honey.opacity(0.5 / Double(i)), lineWidth: 2).frame(width: 30 + CGFloat(i) * 18, height: 30 + CGFloat(i) * 18)
                }
                Image(systemName: "mic.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.honey)
            }
                .frame(width: 84, height: 84)
        }
        .foregroundStyle(.white)
        .padding(30)
        .frame(maxWidth: .infinity, minHeight: 230, maxHeight: 230)
        .background(Theme.hero)
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private func stats(_ theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            stat(compact(model.totalWords), "words dictated")
            stat("\(model.wordsPerMinute)", "wpm")
            stat("\(model.streak)", model.streak == 1 ? "day streak" : "day streak")
        }
        .padding(24)
        .frame(width: 230, height: 230, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(theme.card))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(value).font(.system(size: 34, weight: .regular, design: .serif))
            Text(label).font(.system(size: 14)).foregroundStyle(.secondary)
        }
    }

    private func check(_ title: String, _ ok: Bool) -> some View {
        Button { go(.permissions) } label: {
            HStack(spacing: 6) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(ok ? Theme.ok : Theme.warn)
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(Theme(scheme).card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title): \(ok ? "ready" : "needs attention")")
    }

    private func compact(_ n: Int) -> String {
        n >= 1_000 ? String(format: "%.1fK", Double(n) / 1_000) : "\(n)"
    }
}

struct ShortcutPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 20) {
            Text("Shortcut").font(.system(size: 30, weight: .semibold))
            Text("Double-tap the key to start talking, then tap it once more to finish and paste. Or hold it down while you talk and let go to finish. Only the key on its own counts, so ⌘C, ⌘V and other shortcuts never start dictation; pressing another key while holding cancels.")
                .font(.system(size: 14)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(ShortcutTrigger.allCases) { t in
                    Button { model.trigger = t; model.onTriggerChanged() } label: {
                        HStack(spacing: 12) {
                            Text(t.keyCap)
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .frame(width: 84).padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 9).fill(theme.sheet))
                                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(theme.line))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                Text(t.isModifierGesture ? "Double-tap or hold" : "Press, then press again")
                                    .font(.system(size: 12)).foregroundStyle(theme.muted).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: model.trigger == t ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(model.trigger == t ? Theme.ember : theme.muted)
                        }
                        .padding(14)
                        .frame(height: 76)
                        .background(RoundedRectangle(cornerRadius: 14).fill(theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(model.trigger == t ? Theme.ember : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }

            if model.trigger == .fn {
                Label("If macOS Dictation is set to “Press fn twice” (System Settings › Keyboard › Dictation), both would start. Change that shortcut first.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
            if model.trigger.isModifierGesture && !model.axGranted {
                Label("Key gestures need Accessibility access (the same permission as auto-paste). Until it is granted, \(ShortcutTrigger.backupLabel) still works.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13)).foregroundStyle(Theme.warn)
                Button("Grant Accessibility…") { model.onAccessibility() }.buttonStyle(SoftButton())
            }
            Text("\(ShortcutTrigger.backupLabel) always works as a backup.").font(.system(size: 12)).foregroundStyle(theme.muted)
        }
    }
}

struct PermissionsPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Permissions").font(.system(size: 30, weight: .semibold))
            row("Microphone", "Needed to hear you. Phonon-2 turns speech into text on this Mac.", model.micGranted, "Enable…", model.onPermissions)
            row("Phonon-2 speech model", model.modelReady ? "Installed: Phonon-2 Core ML (Fermion Research, CC-BY-4.0)." : (model.downloadProgress.map { "Downloading… \(Int($0 * 100))%" } ?? "Not downloaded yet. One-time 330 MB download from Hugging Face; then everything runs offline."), model.modelReady, model.downloadProgress == nil ? "Download" : "Downloading…", model.onDownloadModel)
            row("Accessibility", "Lets SaySo paste for you and notice key gestures like double-tap ⌘. Without it, transcripts are copied and \(ShortcutTrigger.backupLabel) still works.", model.axGranted, "Open Settings…", model.onAccessibility)
            Text("macOS keeps these permissions across updates. It asks again only if SaySo\u{2019}s signing identity changes, for example after switching from a local build to the Homebrew release.").font(.system(size: 12)).foregroundStyle(Theme(scheme).muted)
        }
    }

    private func row(_ title: String, _ detail: String, _ ok: Bool, _ action: String, _ run: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 22)).foregroundStyle(ok ? Theme.ok : Theme.warn)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme(scheme).muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !ok { Button(action, action: run).buttonStyle(SoftButton()) }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme(scheme).card))
    }
}

struct EnginePage: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @State private var looking = false
    @State private var report: FoundryDiscovery.Report?
    @State private var pending: DispatchWorkItem?
    @State private var customDeployment = ""
    @State private var customProtocol: FoundryProtocol = .openaiAudio
    @State private var probingCustom = false
    @State private var customResult: FoundryDiscovery.ModelStatus?
    @State private var customExpanded = false

    private struct PickerChoice: Hashable {
        let name: String
        let proto: FoundryProtocol
        let label: String
    }

    private var pickerChoices: [PickerChoice] {
        var choices: [PickerChoice] = []
        var seen: Set<String> = []
        if let models = report?.models {
            for m in models {
                guard seen.insert(m.name.lowercased()).inserted else { continue }
                let label = m.available ? "\(m.name) (\(m.proto.shortNote))" : "\(m.name) (not available)"
                choices.append(PickerChoice(name: m.name, proto: m.proto, label: label))
            }
        }
        for m in FoundryConfig.models {
            guard seen.insert(m.name.lowercased()).inserted else { continue }
            let proto = FoundryConfig.inferredProtocol(forModel: m.name)
            choices.append(PickerChoice(name: m.name, proto: proto, label: m.name))
        }
        if !model.foundryModel.isEmpty, seen.insert(model.foundryModel.lowercased()).inserted {
            choices.append(PickerChoice(name: model.foundryModel, proto: model.foundryProtocol,
                                        label: "\(model.foundryModel) (\(model.foundryProtocol.shortNote))"))
        }
        return choices
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { model.foundryModel },
            set: { newName in
                model.foundryModel = newName
                if let match = pickerChoices.first(where: { $0.name == newName }) {
                    model.foundryProtocol = match.proto
                } else {
                    model.foundryProtocol = FoundryConfig.inferredProtocol(forModel: newName)
                }
            }
        )
    }

    private var isSelectedReady: Bool {
        if let r = report, r.models.contains(where: { $0.available && $0.name == model.foundryModel && $0.proto == model.foundryProtocol }) {
            return true
        }
        if let c = customResult, c.available && c.name == model.foundryModel && c.proto == model.foundryProtocol {
            return true
        }
        return false
    }

    /// Paste the resource and stop typing: the lookup runs by itself after a short pause, and picks the best available model.
    private func scheduleLookUp() {
        pending?.cancel(); report = nil; customResult = nil
        guard FoundryConfig.resourceName(from: model.foundryResource) != nil else { return }
        let work = DispatchWorkItem { lookUp() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func lookUp() {
        pending?.cancel()
        guard !looking, !model.foundryResource.isEmpty else { return }
        looking = true; report = nil; customResult = nil
        FoundryDiscovery.lookUp(model.foundryResource) { r in
            report = r; looking = false
            let currentAvailable = r.models.contains(where: { $0.available && $0.name == model.foundryModel && $0.proto == model.foundryProtocol })
            if !currentAvailable, let best = r.models.first(where: { $0.available }) {
                model.foundryModel = best.name
                model.foundryProtocol = best.proto
            }
        }
    }

    private func testCustomDeployment() {
        guard !probingCustom, !model.foundryResource.isEmpty, !customDeployment.isEmpty else { return }
        probingCustom = true; customResult = nil
        let targetResource = report?.resource?.subdomain.isEmpty == false ? report!.resource!.subdomain : model.foundryResource
        FoundryDiscovery.probeSingle(resource: targetResource, deployment: customDeployment, proto: customProtocol) { status in
            customResult = status
            probingCustom = false
            if status.available {
                model.foundryModel = status.name
                model.foundryProtocol = status.proto
            }
        }
    }

    @ViewBuilder
    private func discoveryGroup(title: String, items: [FoundryDiscovery.ModelStatus], theme: Theme) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.muted).textCase(.uppercase)
                    .padding(.top, 4)
                ForEach(items) { m in
                    let selected = model.foundryModel == m.name && model.foundryProtocol == m.proto
                    Button {
                        model.foundryModel = m.name
                        model.foundryProtocol = m.proto
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: m.available ? "checkmark.circle.fill" : "xmark.circle")
                                .foregroundStyle(m.available ? Theme.ok : Theme.warn)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(m.name) (\(m.note))").font(.system(size: 13, weight: selected ? .semibold : .medium))
                                Text(m.detail).font(.system(size: 12)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if selected {
                                Text("Selected").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ok)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Capsule().fill(Theme.ok.opacity(0.14)))
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? theme.selection : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!m.available)
                }
            }
        }
    }

    var body: some View {
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 16) {
            Text("Speech engine").font(.system(size: 30, weight: .semibold))
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $model.speechEngine) {
                    ForEach(SpeechEngineChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                Text(model.speechEngine == .local
                     ? "Phonon-2 runs on this Mac\u{2019}s Neural Engine. Audio never leaves the Mac."
                     : "Audio is sent to your Azure AI Foundry or Azure OpenAI resource (live over WebSocket for MAI-Transcribe-2-Streaming, or in chunks for MAI-Transcribe, Whisper, GPT-4o Transcribe, or any other deployed STT model). If Azure fails (not signed in, offline, throttled), SaySo transcribes on this Mac instead.")
                    .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
            if model.speechEngine == .foundry {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Azure AI Foundry resource").font(.system(size: 15, weight: .semibold))
                    Text("Paste the resource name or its URL. SaySo lists deployed speech-to-text models, checks built-in MAI-Transcribe models, and picks one for you. It signs in with your Azure CLI login (run `az login` once); no keys are stored.")
                        .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField("my-resource or https://my-resource.openai.azure.com", text: $model.foundryResource)
                            .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                            .onSubmit { lookUp() }
                            .onChange(of: model.foundryResource) { _ in scheduleLookUp() }
                        Button(looking ? "Checking…" : (report == nil ? "Look up models" : "Check again")) { lookUp() }
                            .buttonStyle(SoftButton()).disabled(looking || model.foundryResource.isEmpty)
                    }
                    if isSelectedReady {
                        let resName = report?.resource?.name ?? (FoundryConfig.resourceName(from: model.foundryResource) ?? "your resource")
                        Label("Ready: dictation uses \(model.foundryModel) (\(model.foundryProtocol.shortNote)) on \(resName)", systemImage: "checkmark.seal.fill")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ok)
                    }
                    if let r = report {
                        if let res = r.resource {
                            Text("Found \(res.name) · \(res.kind) · \(res.location)").font(.system(size: 12)).foregroundStyle(theme.muted)
                        }
                        if let warning = r.warning {
                            Label(warning, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(Theme.warn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        discoveryGroup(title: "Deployed on this resource", items: r.models.filter { $0.source == .deployed }, theme: theme)
                        discoveryGroup(title: "Built-in MAI-Transcribe", items: r.models.filter { $0.source == .builtIn }, theme: theme)
                        if let problem = r.problem {
                            Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Theme.warn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Picker("Model", selection: modelSelection) {
                        ForEach(pickerChoices, id: \.name) { choice in
                            Text(choice.label).tag(choice.name)
                        }
                    }
                    .frame(maxWidth: 420)
                    DisclosureGroup("Custom deployment", isExpanded: $customExpanded) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Use any deployed speech-to-text model by deployment name if it isn\u{2019}t listed above.")
                                .font(.system(size: 12)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                TextField("Deployment name (e.g. whisper, gpt-4o-transcribe)", text: $customDeployment)
                                    .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                                    .onSubmit { testCustomDeployment() }
                                Button(probingCustom ? "Testing…" : "Test & use") { testCustomDeployment() }
                                    .buttonStyle(SoftButton())
                                    .disabled(probingCustom || model.foundryResource.isEmpty || customDeployment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            Picker("Protocol", selection: $customProtocol) {
                                ForEach(FoundryProtocol.allCases) { p in
                                    Text(p.title).tag(p)
                                }
                            }
                            .frame(maxWidth: 380)
                            if let res = customResult {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: res.available ? "checkmark.circle.fill" : "xmark.circle")
                                        .foregroundStyle(res.available ? Theme.ok : Theme.warn)
                                    Text("\(res.name): \(res.detail)").font(.system(size: 12)).foregroundStyle(theme.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.system(size: 13, weight: .medium))
                }
                .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Audio").font(.system(size: 15, weight: .semibold))
                Text("Prepared on this Mac before transcription, for either engine. Chunks are always cut in pauses, so no word is split.")
                    .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: $model.trimSilence) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trim silence").font(.system(size: 13, weight: .medium))
                        Text("Drops the quiet before your first word and after your last (and the click of the stop key), and shortens long pauses. Faster, and fewer made-up words in the silence.")
                            .font(.system(size: 12)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                Toggle(isOn: $model.normalizeLevel) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Even out a quiet microphone").font(.system(size: 13, weight: .medium))
                        Text("Raises quiet speech to a steady level (never louder than needed, never clipped). Skipped while \u{201C}Isolate my voice\u{201D} is on, which levels your voice already.")
                            .font(.system(size: 12)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
            }
            .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
        }
    }
}

struct CleanupPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 16) {
            Text("Cleanup").font(.system(size: 30, weight: .semibold))
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $model.cleanupMode) {
                    ForEach(CleanupMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                Text(model.cleanupMode.detail).font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                if model.cleanupMode == .clarify {
                    let state = Clarifier.availability
                    Label(state.reason, systemImage: state.ok ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(state.ok ? Theme.ok : Theme.warn)
                    Picker("Wait for rewrites after you stop", selection: $model.clarifyWait) {
                        ForEach(AppModel.clarifyWaits, id: \.self) { Text($0 == 0 ? "Don\u{2019}t wait" : "\(Int($0)) s").tag($0) }
                    }
                    .frame(maxWidth: 420)
                    Text("Text you dictated earlier is rewritten while you keep talking. Longer waits rewrite more of the end; pieces that would not finish in time keep their Tidy text.")
                        .font(.system(size: 12)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                if model.cleanupMode != .off {
                    Toggle(isOn: $model.fixCorrections) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Apply spoken corrections").font(.system(size: 13, weight: .medium))
                            Text("\u{201C}Scratch that\u{201D}, \u{201C}delete that\u{201D} or \u{201C}strike that\u{201D} remove what you just said; \u{201C}Tuesday, no, Wednesday\u{201D} and \u{201C}at 3, I mean 4\u{201D} keep the correction.")
                                .font(.system(size: 12)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch).padding(.top, 4)
                }
            }
            .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
            VStack(alignment: .leading, spacing: 8) {
                Text("Custom words").font(.system(size: 15, weight: .semibold))
                Text("One per line: what Phonon-2 writes => what you want. Whole words, any case. Applied in every mode.")
                    .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $model.customWords)
                    .font(.system(size: 13, design: .monospaced)).frame(minHeight: 90)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(theme.muted.opacity(0.4)))
            }
            .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
        }
    }
}

struct PrivacyPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 16) {
            Text("Privacy").font(.system(size: 30, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                Text("Local only").font(.system(size: 15, weight: .semibold))
                Text("Speech is transcribed by Phonon-2 on this Mac\u{2019}s Neural Engine. SaySo never uses Apple Speech or any cloud service. The only network access is the one-time model download from huggingface.co, which asks first.")
                    .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
            VStack(alignment: .leading, spacing: 8) {
                Text("Credits").font(.system(size: 15, weight: .semibold))
                Text("Phonon-2 by Fermion Research, derived from NVIDIA Parakeet TDT 0.6B v3 (CC-BY-4.0). Runs through phonon-coreml (Apache 2.0). Licenses are in SaySo.app/Contents/Resources/ThirdParty.")
                    .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
            VStack(alignment: .leading, spacing: 8) {
                Text("Stored on this Mac").font(.system(size: 15, weight: .semibold))
                Text("Your shortcut choice and three counters (words, minutes, streak). No audio, no transcripts. The last transcript lives in memory until you quit, and on the clipboard until replaced.")
                    .font(.system(size: 13)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                Button("Reset stats") { model.resetStats() }.buttonStyle(SoftButton()).padding(.top, 4)
            }
            .padding(18).background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Recording pill

/// Quiet but noticeable indicator: translucent capsule, level bars, and always-visible cancel / finish buttons.
struct RecordingPill: View {
    @ObservedObject var model: AppModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            control("xmark", "Cancel — nothing is pasted", "Cancel dictation", primary: false) { model.onCancel() }
            Group {
                if model.phase == .finishing {
                    HStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.7)).frame(width: 4, height: 4) }
                    }
                } else {
                    MicPulse(level: model.level, color: .white.opacity(0.9), glyph: 12)
                }
            }
            .frame(width: 54, height: 18)
            control("checkmark", "Finish and paste", "Finish and paste", primary: true) { model.onToggle() }
                .disabled(model.phase != .listening)
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(Color.black.opacity(0.5)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
        .environment(\.colorScheme, .dark)
        .opacity(hovering ? 1 : 0.92)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
        .padding(6)
        .fixedSize()
    }

    private func control(_ symbol: String, _ help: String, _ label: String, primary: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                .foregroundStyle(primary ? Color.black.opacity(0.85) : Color.white.opacity(0.9))
                .frame(width: 24, height: 24)
                .background(Circle().fill(primary ? Color.white.opacity(0.9) : Color.white.opacity(0.18)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(label)
    }
}

private final class ClickThroughHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Bottom-of-screen indicator. Non-activating, so the app you are dictating into keeps focus.
final class PillController {
    private var panel: NSPanel?

    /// Builds the panel and SwiftUI host ahead of time so the first dictation pops up without layout lag.
    func prewarm(_ model: AppModel) {
        if panel == nil { panel = make(model) }
    }

    func show(_ model: AppModel) {
        let panel = self.panel ?? make(model)
        self.panel = panel
        // Room for the hover controls so the capsule can grow without clipping.
        let size = CGSize(width: 170, height: 52)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + 18, width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    private func make(_ model: AppModel) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 170, height: 52), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.becomesKeyOnlyIfNeeded = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = ClickThroughHost(rootView: RecordingPill(model: model))
        return p
    }
}

// MARK: - Window

final class MainWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// Called after the window closes (⌘W, the close button, or Close Window), so the app can leave the Dock.
    var onClose: (() -> Void)?
    var isVisible: Bool { window?.isVisible ?? false }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.onClose?() }
    }

    func show(_ model: AppModel) {
        model.refreshPermissions()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.title = AppInfo.name
            w.contentView = NSHostingView(rootView: MainView(model: model))
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Offscreen previews (no desktop interaction)

/// `Sayso --render-previews <dir>` writes PNGs of the main screens and the pill, for design review and CI.
enum PreviewRenderer {
    @MainActor static func run(to dir: String) -> Int32 {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let model = AppModel.preview()
        let listening = AppModel.preview(); listening.phase = .listening; listening.level = 0.7
        let clarify = AppModel.preview(); clarify.cleanupMode = .clarify
        let jobs: [(String, AnyView)] = [
            ("home-light", AnyView(MainView(model: model, scrolls: false).frame(width: 960, height: 640).environment(\.colorScheme, .light))),
            ("home-dark", AnyView(MainView(model: model, scrolls: false).frame(width: 960, height: 640).environment(\.colorScheme, .dark))),
            ("shortcut-light", AnyView(MainView(model: model, page: .shortcut, scrolls: false).frame(width: 960, height: 640).environment(\.colorScheme, .light))),
            ("engine-light", AnyView(MainView(model: model, page: .engine, scrolls: false).frame(width: 960, height: 640).environment(\.colorScheme, .light))),
            ("cleanup-dark", AnyView(MainView(model: clarify, page: .cleanup, scrolls: false).frame(width: 960, height: 640).environment(\.colorScheme, .dark))),
            ("pill-listening", AnyView(RecordingPill(model: listening).padding(24).background(Color(hex: 0x2A2A30)))),
        ]
        var failed = false
        for (name, view) in jobs {
            let r = ImageRenderer(content: view)
            r.scale = 2
            guard let tiff = r.nsImage?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { print("failed: \(name)"); failed = true; continue }
            try? png.write(to: url.appendingPathComponent("\(name).png"))
            print("wrote \(name).png")
        }
        return failed ? 1 : 0
    }
}

// Lifetime totals reuse the existing local counters; no transcript history is stored.
struct StatisticsPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    private func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    var body: some View {
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 24) {
            Text("Statistics").font(.system(size: 32, weight: .semibold, design: .serif))
            Text("Your lifetime dictation totals on this Mac").foregroundStyle(theme.muted)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                metric("Estimated time saved", duration(DictationStatistics.savedSeconds(words: model.totalWords, seconds: model.totalSeconds)), theme)
                metric("Words dictated", model.totalWords.formatted(), theme)
                metric("Dictation time", duration(model.totalSeconds), theme)
                metric("Average words per minute", "\(model.wordsPerMinute)", theme)
            }
            Text("Time saved compares typing at 40 words per minute with your recorded dictation time, including transcription processing. It is an estimate, excludes editing time, and never goes below zero.")
                .font(.callout).foregroundStyle(theme.muted)
            if model.totalWords == 0 {
                Text("Finish your first dictation to start tracking your savings.").foregroundStyle(theme.muted)
            }
            Text("Counters stay on this Mac. Reset them from Privacy; no audio or transcript history is stored.")
                .font(.caption).foregroundStyle(theme.muted)
        }
    }

    private func metric(_ title: String, _ value: String, _ theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.callout).foregroundStyle(theme.muted)
            Text(value).font(.system(size: 30, weight: .semibold, design: .rounded))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        .background(RoundedRectangle(cornerRadius: 16).fill(theme.card))
    }
}
