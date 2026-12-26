import AppKit
import PhononCoreML
import AVFoundation
import CoreAudio
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

final class DictationApp: NSObject, NSApplicationDelegate {
    private static let engineSetupTimeout: TimeInterval = 6.0
    /// Each timed-out setup leaves a thread blocked in CoreAudio; stop trying after this many in a row.
    private static let maxHungSetups = 3
    private static let defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private enum EngineSetupResult {
        case started(engine: AVAudioEngine, input: AVAudioInputNode, collector: AudioCollector, warm: Bool)
        case invalidFormat
        case failed(Error)
        case cancelled
    }

    /// Holds one stopped, pre-prepared AVAudioEngine on its owning `audioQueue` so dictation starts in ~65 ms
    /// instead of ~230 ms (measured with `--self-test`). `prepare()` does not start audio IO (CoreAudio DeviceIsRunningSomewhere stays 0,
    /// so macOS never shows the orange mic indicator while idle). Accessed only on its owning `audioQueue`.
    private final class WarmAudioPool {
        private struct Entry {
            let engine: AVAudioEngine
            let input: AVAudioInputNode
            let voiceIsolation: Bool
        }
        private var entry: Entry?

        func take(voiceIsolation: Bool) -> (AVAudioEngine, AVAudioInputNode)? {
            guard let existing = entry else { return nil }
            entry = nil
            guard existing.voiceIsolation == voiceIsolation else { return nil }
            return (existing.engine, existing.input)
        }

        func hasMatching(voiceIsolation: Bool) -> Bool {
            entry?.voiceIsolation == voiceIsolation
        }

        func store(_ engine: AVAudioEngine, input: AVAudioInputNode, voiceIsolation: Bool) {
            entry = Entry(engine: engine, input: input, voiceIsolation: voiceIsolation)
        }

        func clear() { entry = nil }
        func owns(_ engine: AVAudioEngine) -> Bool { entry?.engine === engine }
    }

    private final class SetupToken {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }

    private var status: NSStatusItem!
    private let menu = NSMenu()
    private var toggleItem: NSMenuItem!
    private var stateItem: NSMenuItem!
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var audioQueue = DispatchQueue(label: "sayso.audio", qos: .userInteractive)
    private var audioPool = WarmAudioPool()
    private var engine: AVAudioEngine?
    private var inputNode: AVAudioInputNode?
    private var engineQueue: DispatchQueue?
    private var enginePool: WarmAudioPool?
    private var engineVoiceIsolation = false
    private let transcriber = LocalTranscriber()
    private var collector: AudioCollector?
    private var stream: DictationSession?
    private var progressTimer: Timer?
    private var foundryNote = ""
    private var recoverItem: NSMenuItem?
    private var wordsCaptured = 0
    static let maxSessionSeconds: Double = 7_200
    private var tapInstalled = false
    private var starting = false
    private var recording = false
    private var finishing = false
    private var speechReady = false        // Phonon-2 loaded and verified
    private var speechError: String?       // why the last load failed, if it did
    private var speechLoading = false
    private var warmLoad = false           // this load found a compiled, signed model: recording may start before it finishes
    private var transcript = ""
    private var lastTranscript = ""
    private var generation = UUID()
    private var setupToken: SetupToken?
    private var hungSetups = 0
    private var startTimeout: DispatchWorkItem?
    private var timeout: DispatchWorkItem?
    private var target: NSRunningApplication?
    private var previousApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    private var audioObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var sessionObserver: NSObjectProtocol?
    private var activityToken: NSObjectProtocol?
    private var activityRelease: DispatchWorkItem?
    /// Monotonic timestamps (`systemUptime` seconds) for the latency traces in the log. Never content, only timings.
    private var gestureAt: TimeInterval?
    private var stopGestureAt: TimeInterval?
    private var toggleAt: TimeInterval = 0
    private var stopAt: TimeInterval = 0
    private var pendingSession: FoundryStreamingSession?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var modalVisible = false
    private var interruption: String?
    private var dockItem: NSMenuItem!
    private var showInDock: Bool { UserDefaults.standard.bool(forKey: "showInDock") }
    private var isolationItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    /// Echo cancellation + noise suppression (Apple voice processing). Off by default: macOS always ducks other audio while it runs.
    private var voiceIsolation: Bool { UserDefaults.standard.bool(forKey: "voiceIsolation") }
    private let model = AppModel()
    private let pill = PillController()
    private let window = MainWindowController()
    private var gesture = TapGesture()
    private var gestureMonitors: [Any] = []
    private var gestureTrusted = false
    private var holdTimer: DispatchSourceTimer?
    private var permissionTimer: Timer?
    private var startedAt = Date()
    /// `--self-test <seconds>`: record from the microphone, transcribe locally, log the text and quit. Never copies or pastes.
    private let selfTestSeconds: Double? = CommandLine.arguments.firstIndex(of: "--self-test").flatMap {
        CommandLine.arguments.count > $0 + 1 ? Double(CommandLine.arguments[$0 + 1]) : nil
    }
    private var readyHint: String { "Ready · \(model.trigger.startHint) to dictate" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setMenuBar(.idle)
        menu.autoenablesItems = false
        // Which build this is, so testers always know: "SaySo 0.2.4", or "SaySo Nightly 0.2.3-nightly.…" plus branch @ commit.
        let versionItem = item(AppInfo.title, action: nil); versionItem.isEnabled = false
        if let source = AppInfo.source { let s = item("Built from \(source)", action: nil); s.isEnabled = false }
        menu.addItem(.separator())
        stateItem = item(readyHint, action: nil)
        stateItem.isEnabled = false
        toggleItem = item("Start dictation", action: #selector(toggle))
        menu.addItem(.separator())
        _ = item("Open SaySo…", action: #selector(openWindow))
        _ = item("Enable microphone…", action: #selector(permissions))
        if !LocalTranscriber.modelInstalled { _ = item("Download speech model (330 MB)…", action: #selector(downloadModel)) }
        _ = item("Enable automatic paste…", action: #selector(accessibility))
        isolationItem = item("Isolate my voice (lowers music slightly)", action: #selector(toggleIsolation))
        isolationItem.state = voiceIsolation ? .on : .off
        loginItem = item("Open at login (runs in background)", action: #selector(toggleLogin))
        if !UserDefaults.standard.bool(forKey: "loginItemConfigured") {
            // Background dictation is the point of SaySo: start at login unless the user turns it off.
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "loginItemConfigured")
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        dockItem = item("Always show Dock icon", action: #selector(toggleDock))
        applyDockPolicy()
        _ = item("Copy last transcript", action: #selector(copyLast))
        Draft.keepInterrupted()   // before any dictation can write to the live draft
        if Draft.recoverable() != nil { recoverItem = item("Recover unfinished dictation", action: #selector(recoverDraft)) }
        _ = item("Show last transcript…", action: #selector(showLast))
        menu.addItem(.separator())
        let quitItem = item("Quit \(AppInfo.name) completely", action: #selector(quit))
        quitItem.keyEquivalent = "q"
        status.menu = menu
        previousApp = NSWorkspace.shared.frontmostApplication
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            self?.previousApp = app
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        wakeObserver = wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.cancelHoldTimer()
            self.gesture.reset()
            self.releaseActivitySoon()
            self.resetWarmEngine()
            self.prefetchFoundryToken()
        }
        sessionObserver = wsCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.cancelHoldTimer()
            self.gesture.reset()
            self.releaseActivitySoon()
        }
        audioObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            guard let self = self, let changed = note.object as? AVAudioEngine else { return }
            let isCurrent = changed === self.engine
            let running = isCurrent ? changed.isRunning : false
            trace("audio configuration changed (current: %d, recording: %d, starting: %d, running: %d)",
                  isCurrent ? 1 : 0, self.recording ? 1 : 0, self.starting ? 1 : 0, running ? 1 : 0)
            if isCurrent {
                if self.recording {
                    // macOS often posts this right after the input starts; only a stopped engine is a real interruption.
                    guard !running else { return }
                    self.interruption = "The microphone configuration changed."
                    self.stop()
                } else if !self.starting {
                    self.teardownEngine()
                }
            } else if !self.recording && !self.starting {
                let pool = self.audioPool
                self.audioQueue.async { if pool.owns(changed) { pool.clear() } }
            }
        }
        installDefaultInputListener()
        installShortcut()
        installMainMenu()
        wireModel()
        installGestureMonitors()
        pill.prewarm(model)
        prewarmEngine()
        updatePermissionTimer()
        prefetchFoundryToken()
        if model.cleanupMode == .clarify { Clarifier.prewarm(ClarifyJob(customWords: model.customWords)) }
        if let seconds = selfTestSeconds {
            // Record only once Phonon-2 is loaded; the readiness guard in toggle() would otherwise skip the test.
            guard LocalTranscriber.modelInstalled else { trace("self-test: Phonon-2 model missing"); NSApp.terminate(nil); return }
            startPreload { [weak self] error in
                guard let self = self else { return }
                if let error = error { trace("self-test: Phonon-2 failed to load: %@", error.localizedDescription); NSApp.terminate(nil); return }
                trace("self-test recording for %.0f s", seconds)
                self.toggle()
                if !(self.starting || self.recording) { trace("self-test could not start recording"); NSApp.terminate(nil) }
            }
            return
        }
        if LocalTranscriber.modelInstalled { startPreload() } else { setState("Phonon-2 model missing") }
        if !UserDefaults.standard.bool(forKey: "hasSeenWelcome") {
            openWindow()
            UserDefaults.standard.set(true, forKey: "hasSeenWelcome")
        }
    }

    private func wireModel() {
        model.refreshPermissions()
        model.onToggle = { [weak self] in self?.toggle() }
        model.onCancel = { [weak self] in self?.cancel() }
        model.onPermissions = { [weak self] in self?.permissions() }
        model.onAccessibility = { [weak self] in self?.accessibility() }
        model.onCopyLast = { [weak self] in self?.copyLast() }
        model.onCloseWindow = { NSApp.keyWindow?.performClose(nil) }
        model.onQuit = { [weak self] in self?.quit() }
        model.onDownloadModel = { [weak self] in self?.downloadModel() }
        model.onTriggerChanged = { [weak self] in
            guard let self = self else { return }
            self.cancelHoldTimer()
            self.gesture = TapGesture()
            if self.speechReady && !self.starting && !self.recording && !self.finishing { self.setState(self.readyHint) }
        }
        model.onEngineChanged = { [weak self] in self?.prefetchFoundryToken() }
        model.onCleanupModeChanged = { [weak self] in
            if let m = self?.model, m.cleanupMode == .clarify { Clarifier.prewarm(ClarifyJob(customWords: m.customWords)) }
        }
    }

    /// Warms the Azure CLI token cache while the Azure AI Foundry engine is selected, so the first dictation does not wait for
    /// `az`. Nothing runs (and nothing touches Azure) with the default local engine.
    private func prefetchFoundryToken() {
        guard model.speechEngine == .foundry, FoundryConfig.resourceName(from: model.foundryResource) != nil else { return }
        AzureCLI.prefetch(scope: model.foundryProtocol == .maiRealtime ? AzureCLI.preferredRealtimeScope : AzureCLI.speechScope)
    }

    /// Keeps App Nap from delaying the hold timer and audio start while a gesture or dictation is in progress. Scoped to that
    /// window only (not the whole app lifetime); `.userInitiatedAllowingIdleSystemSleep` never keeps the Mac awake.
    private func holdActivity() {
        activityRelease?.cancel(); activityRelease = nil
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                              reason: "Dictation shortcut and recording")
    }

    /// Ends the activity a moment after the gesture or dictation is over (long enough to cover a pending double-tap).
    private func releaseActivitySoon() {
        activityRelease?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.starting, !self.recording, !self.finishing, !self.gesture.isPressed else { return }
            self.activityRelease = nil
            if let token = self.activityToken { ProcessInfo.processInfo.endActivity(token); self.activityToken = nil }
        }
        activityRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + gesture.maxGap + 0.25, execute: work)
    }

    /// The dictation session for a new recording: Phonon-2 locally, Azure AI Foundry Realtime WebSocket when
    /// `maiRealtime` is selected, or chunked Azure Speech / Azure OpenAI transcription otherwise. All Foundry
    /// paths fall back to Phonon-2 automatically, so the local model stays loaded either way.
    private func makeSession(collector: AudioCollector, cleaner: Cleaner, prep: AudioPrep.Options) -> DictationSession {
        guard model.speechEngine == .foundry, let resource = FoundryConfig.resourceName(from: model.foundryResource) else {
            return DictationStream(transcriber: transcriber, collector: collector, cleaner: cleaner, prep: prep)
        }
        switch model.foundryProtocol {
        case .maiRealtime:
            return FoundryStreamingSession(resource: resource, model: model.foundryModel, collector: collector,
                                           cleaner: cleaner, fallback: transcriber, onFallback: foundryFallback, prep: prep)
        case .speechFast, .openaiAudio:
            let engine = FoundryEngine(resource: resource, model: model.foundryModel, proto: model.foundryProtocol,
                                       fallback: transcriber, onFallback: foundryFallback)
            return DictationStream(transcriber: engine, collector: collector, cleaner: cleaner, prep: prep)
        }
    }

    private var foundryFallback: (String) -> Void {
        { [weak self] reason in
            guard let self = self else { return }
            trace("foundry fallback: %@", reason)
            if self.recording || self.starting { self.foundryNote = " · Azure unavailable, using this Mac" }
        }
    }

    private func makeCleaner() -> Cleaner {
        Cleaner.make(mode: model.cleanupMode, customWords: model.customWords,
                     fixCorrections: model.fixCorrections, clarifyWait: model.clarifyWait)
    }

    /// With MAI-Transcribe-2-Streaming, the token fetch and WebSocket handshake start at the same moment as the audio engine
    /// instead of after it, so the session is usually ready by the time audio flows. Other engines need no early work.
    private func makeEarlySession() -> FoundryStreamingSession? {
        guard model.speechEngine == .foundry, model.foundryProtocol == .maiRealtime,
              let resource = FoundryConfig.resourceName(from: model.foundryResource) else { return nil }
        let session = FoundryStreamingSession(resource: resource, model: model.foundryModel, cleaner: makeCleaner(),
                                              fallback: transcriber, onFallback: foundryFallback)
        session.beginHandshake()
        return session
    }

    @objc private func openWindow() {
        window.onClose = { [weak self] in self?.applyDockPolicy() }
        window.show(model)
        applyDockPolicy()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func permissionTick() {
        model.refreshPermissions()
        // Global key monitors only deliver once Accessibility is granted; reinstall when it flips on.
        if model.axGranted != gestureTrusted { installGestureMonitors() }
        updatePermissionTimer()
    }

    /// Polls every 2 s only while something is still missing (microphone, model, Accessibility); once all three are granted
    /// the timer stops, so an idle SaySo does no periodic work. Places that can change a permission call this again.
    private func updatePermissionTimer() {
        let allGranted = model.micGranted && model.modelReady && model.axGranted
        if allGranted {
            permissionTimer?.invalidate(); permissionTimer = nil
        } else if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.permissionTick() }
        }
    }

    /// Watches modifier taps system-wide (passively — nothing is swallowed). Needs Accessibility.
    private func installGestureMonitors() {
        gestureMonitors.forEach(NSEvent.removeMonitor)
        gestureMonitors = []
        gestureTrusted = AXIsProcessTrusted()
        // Clicks are watched too so ⌘-click never counts as a tap. Nothing is swallowed or recorded.
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handleGesture($0) }) { gestureMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handleGesture($0); return $0 }) { gestureMonitors.append(m) }
    }

    private func cancelHoldTimer() {
        holdTimer?.cancel()
        holdTimer = nil
    }

    /// Fires `holdDelay` after the key event itself (not after this handler ran), with a strict 5 ms leeway. Event timestamps,
    /// `systemUptime` and `DispatchTime` all count the same monotonic clock, so the deadline and the check agree.
    private func scheduleHoldTimer(downEventTime: TimeInterval) {
        cancelHoldTimer()
        let remaining = max(0, downEventTime + gesture.holdDelay - ProcessInfo.processInfo.systemUptime)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + remaining, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.cancelHoldTimer()
            if self.gesture.holdCheck(at: ProcessInfo.processInfo.systemUptime, active: self.starting || self.recording || self.finishing) == .start {
                self.gestureAt = downEventTime + self.gesture.holdDelay
                self.toggle()
            }
        }
        holdTimer = timer
        timer.resume()
    }

    private static func genericModifierFlag(forKeyCode code: UInt16) -> NSEvent.ModifierFlags? {
        switch code {
        case 54, 55: return .command
        case 58, 61: return .option
        case 56, 60: return .shift
        case 59, 62: return .control
        case 63: return .function
        case 57: return .capsLock
        default: return nil
        }
    }

    private func handleGesture(_ event: NSEvent) {
        let trigger = model.trigger
        guard trigger.isModifierGesture else { return }
        let raw = event.modifierFlags.rawValue
        guard event.type == .flagsChanged, trigger.keyCodes.contains(event.keyCode) else {
            // Releasing an unrelated modifier (e.g. lifting Shift after typing or Left ⌘ after ⌘Tab)
            // must not wipe out a pending tap or cancel a Right ⌘ hold.
            if event.type == .flagsChanged,
               let otherFlag = Self.genericModifierFlag(forKeyCode: event.keyCode),
               !ShortcutTrigger.isKeyDown(keyCode: event.keyCode, rawFlags: raw, genericFlagPresent: event.modifierFlags.contains(otherFlag)) {
                return
            }
            cancelHoldTimer()
            if gesture.otherInput() == .cancel && (recording || starting) { cancel() }
            return
        }
        let flag: NSEvent.ModifierFlags = trigger == .fn ? .function : (trigger == .rightOption ? .option : .command)
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        let keyDown = ShortcutTrigger.isKeyDown(keyCode: event.keyCode, rawFlags: raw, genericFlagPresent: flags.contains(flag))
        let eventTime = event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime
        if keyDown {
            let otherSideHeld = trigger.keyCodes.contains { code in
                code != event.keyCode && ShortcutTrigger.isKeyDown(keyCode: code, rawFlags: raw, genericFlagPresent: flags.contains(flag))
            }
            if flags.subtracting(flag).isEmpty && !otherSideHeld {
                let busy = starting || recording || finishing
                holdActivity()
                if gesture.triggerDown(at: eventTime, keyCode: event.keyCode, active: busy) == .start {
                    cancelHoldTimer()
                    if !busy { gestureAt = eventTime; toggle() }
                } else if !busy {
                    scheduleHoldTimer(downEventTime: eventTime)
                }
            } else {
                cancelHoldTimer()
                if gesture.otherInput() == .cancel && (recording || starting) { cancel() }
            }
            return
        }
        cancelHoldTimer()
        switch gesture.triggerUp(at: eventTime, active: recording || starting) {
        case .start where !starting && !recording && !finishing: gestureAt = eventTime; toggle()
        case .stop where recording: stopGestureAt = eventTime; stop()
        case .stop where starting: cancel()
        default: break
        }
        releaseActivitySoon()
    }

    /// Closing the window never quits: SaySo keeps listening for the shortcut in the background.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !modalVisible && !starting && !recording && !finishing else { return false }
        openWindow()
        return false
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { show("Could not change login item", error.localizedDescription) }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        trace("login item status: %d", SMAppService.mainApp.status.rawValue)
    }

    @objc private func toggleIsolation() {
        UserDefaults.standard.set(!voiceIsolation, forKey: "voiceIsolation")
        isolationItem.state = voiceIsolation ? .on : .off
        resetWarmEngine()
    }

    @objc private func toggleDock() {
        UserDefaults.standard.set(!showInDock, forKey: "showInDock")
        applyDockPolicy()
    }

    /// SaySo lives in the menu bar. The Dock icon (and ⌘-Tab entry) appears only while the SaySo window is open, unless
    /// "Always show Dock icon" is on; closing the window puts SaySo back to menu-bar only, still running.
    private func applyDockPolicy() {
        NSApp.setActivationPolicy(showInDock || window.isVisible ? .regular : .accessory)
        dockItem.state = showInDock ? .on : .off
    }

    private enum MenuBarState { case idle, recording, transcribing }

    /// The menu-bar item: a waveform icon when idle, a red-dot timer while recording, and an ellipsis while transcribing.
    private func setMenuBar(_ state: MenuBarState, _ text: String = "") {
        guard let button = status.button else { return }
        let symbol: String
        switch state {
        case .idle: symbol = "waveform"; button.title = AppInfo.isNightly ? " N" : ""
        case .recording: symbol = "record.circle"; button.title = " " + text
        case .transcribing: symbol = "ellipsis.circle"; button.title = ""
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: AppInfo.name)
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.toolTip = AppInfo.title
    }

    private func item(_ title: String, action: Selector?) -> NSMenuItem {
        let value = NSMenuItem(title: title, action: action, keyEquivalent: "")
        value.target = self; menu.addItem(value); return value
    }

    private func installShortcut() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, pointer in
            guard let pointer = pointer else { return OSStatus(eventNotHandledErr) }
            let app = Unmanaged<DictationApp>.fromOpaque(pointer).takeUnretainedValue()
            DispatchQueue.main.async { app.toggle() }
            return noErr
        }, 1, &event, context, &handler)
        let id = EventHotKeyID(signature: OSType(0x50444943), id: 1)
        let registered = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey | (AppInfo.backupUsesShift ? shiftKey : 0)), id, GetApplicationEventTarget(), 0, &hotKey)
        if installed != noErr || registered != noErr { setState("Shortcut unavailable — use menu to dictate") }
    }

    private func setState(_ text: String) { stateItem.title = text; model.status = text }
    private func show(_ title: String, _ message: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message
        alert.addButton(withTitle: "OK")
        let prior = NSWorkspace.shared.frontmostApplication
        modalVisible = true; NSApp.activate(ignoringOtherApps: true); alert.runModal(); modalVisible = false
        if let prior = prior, !prior.isTerminated, prior.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            prior.activate(options: [])
        }
    }

    @objc private func permissions() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in DispatchQueue.main.async { self?.permissions() } }; return
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            show("Microphone access is needed", "Enable SaySo in System Settings → Privacy & Security → Microphone, then reopen the app."); return
        }
        model.refreshPermissions(); updatePermissionTimer()
        prewarmEngine()
        setState("Permissions ready · \(model.trigger.startHint) to dictate")
    }

    /// Registers SaySo with macOS (so it appears in the Accessibility list) and opens that pane, where the user turns it on.
    /// No SaySo alert here: a modal on top of macOS's own prompt hid it, and dismissing the alert sent focus back to the
    /// previous app, so the user never reached the switch. permissionTick() notices the grant within 2 s; no restart needed.
    @objc private func accessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        guard !AXIsProcessTrustedWithOptions([key: true] as CFDictionary) else { model.refreshPermissions(); updatePermissionTimer(); return }
        if let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(pane)
        }
        updatePermissionTimer()
        setState("Turn on SaySo in Privacy & Security › Accessibility")
    }

    private func installDefaultInputListener() {
        var address = Self.defaultInputAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleDefaultInputDeviceChanged()
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
        if status == noErr { defaultInputListener = listener }
        else { trace("default input device listener failed (status: %d)", status) }
    }

    private func removeDefaultInputListener() {
        guard let listener = defaultInputListener else { return }
        var address = Self.defaultInputAddress
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
        defaultInputListener = nil
    }

    private func handleDefaultInputDeviceChanged() {
        trace("default input device changed (recording: %d, starting: %d)", recording ? 1 : 0, starting ? 1 : 0)
        if recording {
            // A running engine is left to the configuration-change observer, which handles real interruptions.
            guard engine?.isRunning == false else { return }
            interruption = "The default microphone changed."
            stop()
        } else if starting {
            abandonAudioQueue()
            generation = UUID()
            cleanup()
            setState("Microphone changed · try again")
            if selfTestSeconds != nil { trace("self-test could not start recording"); NSApp.terminate(nil) }
        } else {
            teardownEngine()
            resetWarmEngine()
        }
    }

    /// Abandons a hung or stale audio queue so the next toggle creates a fresh engine without blocking.
    private func abandonAudioQueue() {
        setupToken?.cancel(); setupToken = nil
        audioQueue = DispatchQueue(label: "sayso.audio", qos: .userInteractive)
        audioPool = WarmAudioPool()
    }

    private static func buildAudioEngine(voiceIsolation: Bool) -> (AVAudioEngine, AVAudioInputNode) {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if voiceIsolation {
            // Removes audio this Mac is playing (music) from the mic and suppresses background noise.
            do {
                try input.setVoiceProcessingEnabled(true)
                if #available(macOS 14.0, *) {
                    // Do not turn the user's music down while dictating.
                    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                }
            } catch { trace("voice processing unavailable: %@", error.localizedDescription) }
        }
        return (engine, input)
    }

    private func resetWarmEngine() {
        let pool = audioPool
        audioQueue.async { pool.clear() }
        prewarmEngine()
    }

    /// Pre-creates and prepares one stopped AVAudioEngine off the main thread so the next dictation skips engine setup.
    /// Never runs until Microphone permission is already authorized, so it never triggers an unsolicited prompt.
    /// Not with voice isolation: a voice-processing engine claims the headset for a call, and just existing can switch Bluetooth
    /// headphones to call quality, so that engine is built for each dictation and released right after it.
    private func prewarmEngine() {
        guard !recording, !starting, !voiceIsolation,
              hungSetups < Self.maxHungSetups,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let queue = audioQueue
        let pool = audioPool
        let useVoiceIsolation = voiceIsolation
        queue.async {
            guard !pool.hasMatching(voiceIsolation: useVoiceIsolation) else { return }
            let started = CFAbsoluteTimeGetCurrent()
            let (newEngine, input) = Self.buildAudioEngine(voiceIsolation: useVoiceIsolation)
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 && format.channelCount > 0 else { return }
            newEngine.prepare()
            pool.store(newEngine, input: input, voiceIsolation: useVoiceIsolation)
            trace("audio engine prewarmed in %.0f ms (isolation: %d)", (CFAbsoluteTimeGetCurrent() - started) * 1000, useVoiceIsolation ? 1 : 0)
        }
    }

    /// Stops and removes any active tap on the engine's own audio queue without blocking the main thread.
    /// When `keepWarm` is true (normal stop/cancel), re-prepares the stopped engine so the next start stays fast.
    /// `drained` runs on the main queue once the engine is stopped and its tap removed (so every buffer the tap received is in
    /// the collector), or immediately when there is no engine.
    private func teardownEngine(keepWarm: Bool = false, drained: (() -> Void)? = nil) {
        let activeEngine = engine
        let activeInput = inputNode
        let activeQueue = engineQueue
        let activePool = enginePool
        let activeIsolation = engineVoiceIsolation
        let hadTap = tapInstalled
        engine = nil; inputNode = nil; engineQueue = nil; enginePool = nil; tapInstalled = false
        guard let activeEngine = activeEngine else { drained?(); return }
        let queue = activeQueue ?? audioQueue
        queue.async {
            activeEngine.stop()
            if hadTap { activeInput?.removeTap(onBus: 0) }
            if let drained = drained { DispatchQueue.main.async(execute: drained) }
            if keepWarm, !activeIsolation, let activeInput = activeInput, let activePool = activePool {
                activeEngine.prepare()
                activePool.store(activeEngine, input: activeInput, voiceIsolation: activeIsolation)
            }
        }
    }

    @objc fileprivate func toggle() {
        let now = ProcessInfo.processInfo.systemUptime
        trace("toggle (recording: %d, starting: %d, finishing: %d, modal: %d)", recording ? 1 : 0, starting ? 1 : 0, finishing ? 1 : 0, modalVisible ? 1 : 0)
        if let g = gestureAt { trace("timing: gesture→toggle %.1f ms", (now - g) * 1000); gestureAt = nil }
        guard !modalVisible else { return }
        if recording { stop(); return }
        guard !starting && !finishing else { return }
        guard hungSetups < Self.maxHungSetups else {
            trace("audio engine start refused after %d hung setups", hungSetups)
            show("Microphone not responding", "macOS audio stopped responding. Quit and reopen SaySo; if it keeps happening, restart the Mac.")
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { permissions(); return }
        guard LocalTranscriber.modelInstalled else {
            openWindow(); downloadModel(); return
        }
        // On a warm launch (compiled, signed model already on disk) recording may start while Phonon-2 is still loading: the
        // first chunk simply waits on the transcriber's queue behind the load. Only a first-run compile blocks dictation.
        guard speechReady || (speechLoading && warmLoad) else {
            if let reason = speechError {
                show("Phonon-2 could not load", "\(reason)\n\nSaySo will try loading it again now.")
                startPreload()
            } else {
                show("Phonon-2 is still preparing", "The first launch prepares the model for the Neural Engine, which takes a few minutes. Try again when the menu says Ready.")
            }
            return
        }
        let active = NSWorkspace.shared.frontmostApplication
        target = active?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? previousApp : active
        transcript = ""; interruption = nil
        starting = true
        let id = UUID(); generation = id
        let useVoiceIsolation = voiceIsolation
        let token = SetupToken(); setupToken = token
        let queue = audioQueue
        let pool = audioPool
        toggleAt = now
        let startedToggleAt = now
        holdActivity()
        // Show the pill and menu-bar indicator immediately (0 ms) so the shortcut feels instantaneous.
        model.phase = .starting; pill.show(model)
        setMenuBar(.recording, "0:00")
        setState("Starting microphone…")
        foundryNote = ""
        pendingSession?.cancel()
        pendingSession = makeEarlySession()
        let startGuard = DispatchWorkItem { [weak self] in
            guard let self = self, self.starting, self.generation == id else { return }
            trace("audio engine setup timed out after %.1f s", Self.engineSetupTimeout)
            self.hungSetups += 1
            self.abandonAudioQueue()
            self.generation = UUID()
            self.cleanup()
            self.setState(self.readyHint)
            if self.selfTestSeconds != nil {
                trace("self-test could not start recording")
                NSApp.terminate(nil)
                return
            }
            self.show("No microphone available", "Choose a working input device in System Settings → Sound.")
        }
        startTimeout = startGuard
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.engineSetupTimeout, execute: startGuard)
        queue.async { [weak self] in
            /// Level updates for the pill are capped at ~25 Hz; the tap itself can fire 40+ times a second.
            final class LevelThrottle { var last: UInt64 = 0 }
            func tryStart(engine newEngine: AVAudioEngine, input: AVAudioInputNode, preprepared: Bool) -> EngineSetupResult {
                if token.isCancelled { trace("aborting stale audio engine setup"); return .cancelled }
                let format = input.outputFormat(forBus: 0)
                trace("input format: %@ (isolation: %d, warm: %d)", format.description, input.isVoiceProcessingEnabled ? 1 : 0, preprepared ? 1 : 0)
                if token.isCancelled { trace("aborting stale audio engine setup"); return .cancelled }
                guard format.sampleRate > 0 && format.channelCount > 0, let buffer = AudioCollector(input: format, highPass: true) else {
                    return .invalidFormat
                }
                let throttle = LevelThrottle()
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] audio, _ in
                    // After stop or cancel, drop audio even if a teardown is stuck behind a hung queue.
                    guard !token.isCancelled else { return }
                    buffer.append(audio)
                    let nowNs = DispatchTime.now().uptimeNanoseconds
                    guard nowNs &- throttle.last >= 40_000_000 else { return }
                    throttle.last = nowNs
                    // Mic level for the pill's waveform: RMS of the first channel, mapped from -50…-10 dB to 0…1.
                    guard let samples = audio.floatChannelData?[0], audio.frameLength > 0 else { return }
                    var sum: Float = 0
                    for i in 0..<Int(audio.frameLength) { sum += samples[i] * samples[i] }
                    let db = 20 * log10(max(sqrt(sum / Float(audio.frameLength)), 1e-6))
                    let level = min(1, max(0, (db + 50) / 40))
                    DispatchQueue.main.async {
                        guard let self = self, self.recording, self.generation == id else { return }
                        self.model.level = level
                    }
                }
                do {
                    if !preprepared { newEngine.prepare() }
                    try newEngine.start()
                } catch {
                    newEngine.stop()
                    input.removeTap(onBus: 0)
                    return .failed(error)
                }
                if token.isCancelled {
                    // Cancelled while starting: stop here instead of queueing a stop behind later work.
                    trace("aborting stale audio engine setup after start")
                    newEngine.stop(); input.removeTap(onBus: 0)
                    return .cancelled
                }
                return .started(engine: newEngine, input: input, collector: buffer, warm: preprepared)
            }

            let setupResult: EngineSetupResult
            if let (warmEngine, warmInput) = pool.take(voiceIsolation: useVoiceIsolation) {
                let warmResult = tryStart(engine: warmEngine, input: warmInput, preprepared: true)
                switch warmResult {
                case .started, .cancelled:
                    setupResult = warmResult
                case .invalidFormat, .failed:
                    // Warm engine went stale (e.g. silent hardware change); rebuild fresh once.
                    trace("warm audio engine stale, retrying fresh")
                    let (freshEngine, freshInput) = Self.buildAudioEngine(voiceIsolation: useVoiceIsolation)
                    setupResult = tryStart(engine: freshEngine, input: freshInput, preprepared: false)
                }
            } else {
                let (freshEngine, freshInput) = Self.buildAudioEngine(voiceIsolation: useVoiceIsolation)
                setupResult = tryStart(engine: freshEngine, input: freshInput, preprepared: false)
            }
            if case .cancelled = setupResult { return }
            let elapsedMs = (ProcessInfo.processInfo.systemUptime - startedToggleAt) * 1000
            DispatchQueue.main.async {
                self?.finishEngineSetup(id: id, queue: queue, pool: pool, voiceIsolation: useVoiceIsolation, elapsedMs: elapsedMs, result: setupResult)
            }
        }
    }

    private func finishEngineSetup(id: UUID, queue: DispatchQueue, pool: WarmAudioPool, voiceIsolation: Bool, elapsedMs: Double, result: EngineSetupResult) {
        guard starting, generation == id else {
            if case .started(let lateEngine, let lateInput, _, _) = result {
                trace("discarding late audio engine setup")
                queue.async {
                    lateEngine.stop()
                    lateInput.removeTap(onBus: 0)
                }
            }
            return
        }
        startTimeout?.cancel(); startTimeout = nil
        starting = false
        switch result {
        case .cancelled:
            cleanup()
            setState(readyHint)
        case .invalidFormat:
            cleanup()
            setState(readyHint)
            if selfTestSeconds != nil { trace("self-test could not start recording"); NSApp.terminate(nil); return }
            show("No microphone available", "Choose a working input device in System Settings → Sound.")
        case .failed(let error):
            cleanup()
            setState(readyHint)
            if selfTestSeconds != nil { trace("self-test could not start recording"); NSApp.terminate(nil); return }
            show("Could not start recording", error.localizedDescription)
        case .started(let startedEngine, let startedInput, let buffer, let warm):
            // A configuration change can stop the engine before this result reaches main; don't record silence.
            guard startedEngine.isRunning else {
                trace("audio engine stopped during setup")
                queue.async { startedEngine.stop(); startedInput.removeTap(onBus: 0) }
                cleanup()
                setState("Microphone changed · try again")
                if selfTestSeconds != nil { trace("self-test could not start recording"); NSApp.terminate(nil) }
                return
            }
            trace("timing: toggle→engine.start %.1f ms · toggle→listening %.1f ms (warm engine: %d, model loaded: %d)", elapsedMs,
                  (ProcessInfo.processInfo.systemUptime - toggleAt) * 1000, warm ? 1 : 0, speechReady ? 1 : 0)
            hungSetups = 0
            engine = startedEngine
            inputNode = startedInput
            engineQueue = queue
            enginePool = pool
            engineVoiceIsolation = voiceIsolation
            tapInstalled = true
            collector = buffer
            // Voice isolation already levels the voice, so normalization is skipped while it is on.
            let prep = AudioPrep.Options(enabled: true, trimSilence: model.trimSilence,
                                         normalize: model.normalizeLevel && !startedInput.isVoiceProcessingEnabled)
            stream?.cancel()
            if let early = pendingSession {
                early.attach(buffer, prep: prep); stream = early; pendingSession = nil
            } else {
                stream = makeSession(collector: buffer, cleaner: makeCleaner(), prep: prep)
            }
            wordsCaptured = 0
            stream?.onProgress = { [weak self] words in self?.wordsCaptured = words; self?.showRecordingProgress() }
            stream?.start()
            recording = true; finishing = false; startedAt = Date()
            toggleItem.title = "Stop & paste"; setMenuBar(.recording, "0:00")
            setState("Listening · \(model.trigger.stopHint) to finish")
            model.phase = .listening; pill.show(model)
            // Memory stays flat (transcribed audio is dropped), so long sessions are fine. This only stops a dictation left
            // running by accident: after two hours it finishes and copies the transcript (no auto-paste, since you may have walked away).
            let limit = DispatchWorkItem { [weak self] in self?.interruption = "Reached the 2-hour limit."; self?.stop() }
            timeout = limit; DispatchQueue.main.asyncAfter(deadline: .now() + Self.maxSessionSeconds, execute: limit)
            progressTimer?.invalidate()
            progressTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.showRecordingProgress() }
            if let seconds = selfTestSeconds {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.stop() }
            }
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false; finishing = true
        stopAt = ProcessInfo.processInfo.systemUptime
        if let g = stopGestureAt { trace("timing: gesture→stop %.1f ms", (stopAt - g) * 1000); stopGestureAt = nil }
        timeout?.cancel(); timeout = nil
        let useFoundry = model.speechEngine == .foundry && FoundryConfig.resourceName(from: model.foundryResource) != nil
        setState(useFoundry ? "Transcribing…" : "Transcribing on this Mac…"); setMenuBar(.transcribing)
        model.phase = .finishing
        let id = generation
        collector = nil
        // Drain before finishing: stop the engine and remove the tap on its audio queue first, so the buffers already captured
        // (the last words) reach the collector before the session reads its tail. Only then is late audio dropped. If the queue
        // is stuck, finish anyway after a short grace period with whatever was captured.
        let token = setupToken; setupToken = nil
        var finished = false
        let finishOnce: () -> Void = { [weak self] in
            guard !finished else { return }
            finished = true
            token?.cancel()
            self?.finishSession(id: id)
        }
        teardownEngine(keepWarm: interruption == nil, drained: finishOnce)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if !finished { trace("audio drain timed out; finishing with captured audio") }
            finishOnce()
        }
    }

    private func finishSession(id: UUID) {
        guard generation == id, finishing else { return }
        trace("timing: stop→drained %.1f ms", (ProcessInfo.processInfo.systemUptime - stopAt) * 1000)
        guard let current = stream else { complete(id: id, error: nil); return }
        current.finish { [weak self] text, error in
            guard let self = self else { return }
            trace("timing: stop→text %.1f ms", (ProcessInfo.processInfo.systemUptime - self.stopAt) * 1000)
            self.transcript = text
            self.complete(id: id, error: error?.localizedDescription)
        }
    }

    private func cleanup(keepWarm: Bool = false) {
        startTimeout?.cancel(); startTimeout = nil
        timeout?.cancel(); timeout = nil
        setupToken?.cancel(); setupToken = nil
        teardownEngine(keepWarm: keepWarm)
        collector = nil
        stream?.cancel(); stream = nil
        pendingSession?.cancel(); pendingSession = nil
        progressTimer?.invalidate(); progressTimer = nil
        starting = false; recording = false; finishing = false
        toggleItem.title = "Start dictation"; setMenuBar(.idle)
        model.phase = .idle; model.level = 0; pill.hide()
        releaseActivitySoon()
    }

    /// ✕ in the pill: discard everything, paste nothing.
    private func cancel() {
        guard starting || recording || finishing else { return }
        let wasStarting = starting
        if wasStarting { abandonAudioQueue() }
        generation = UUID(); cleanup(keepWarm: !wasStarting)
        Draft.clear()
        setState("Cancelled · nothing pasted")
        if wasStarting { prewarmEngine() }
    }

    private func complete(id: UUID, error: String?) {
        guard generation == id, recording || finishing else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = interruption ?? (recording ? "Recording stopped unexpectedly." : nil) ?? error
        trace("complete (chars: %d, reason: %@, error: %@)", transcript.count, reason ?? "none", error ?? "none")
        generation = UUID(); let completedGeneration = generation
        cleanup()
        if selfTestSeconds != nil {
            trace("self-test transcript: %@", text.isEmpty ? "(empty)" : text)
            NSApp.terminate(nil); return
        }
        guard !text.isEmpty else { Draft.clear(); setState(reason == nil ? "No speech detected" : "No transcript · try again or check microphone"); return }
        lastTranscript = text
        model.record(words: text.split(whereSeparator: { $0.isWhitespace }).count, seconds: Date().timeIntervalSince(startedAt))
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        Draft.clear()   // the transcript is safe on the clipboard and in Copy last transcript now
        if let reason = reason { setState("\(reason) Transcript copied; paste manually."); return }
        trace("paste check (ax: %d, target: %@, front: %@)", AXIsProcessTrusted() ? 1 : 0, target?.bundleIdentifier ?? "none", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
        guard AXIsProcessTrusted(), let destination = target, !destination.isTerminated,
              destination.processIdentifier != ProcessInfo.processInfo.processIdentifier else { setState("Transcript copied · ⌘V to paste"); return }
        pasteWhenReleased(text: text, process: destination.processIdentifier, generation: completedGeneration, deadline: Date().addingTimeInterval(2))
    }

    private func pasteWhenReleased(text: String, process: pid_t, generation id: UUID, deadline: Date) {
        guard generation == id, !starting && !recording && !finishing else { return }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == process,
              NSPasteboard.general.string(forType: .string) == text else {
            trace("paste skipped: focus or clipboard changed (front: %@)", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
            setState("Focus or clipboard changed · paste manually"); return
        }
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        if !flags.intersection(modifiers).isEmpty {
            guard Date() < deadline else { trace("paste skipped: modifiers held (flags: %llu)", flags.rawValue); setState("Modifiers still held · transcript copied for manual paste"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.pasteWhenReleased(text: text, process: process, generation: id, deadline: deadline)
            }
            return
        }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            setState("Transcript copied · paste manually"); return
        }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        trace("paste: posted Cmd-V")
        trace("timing: stop→Cmd-V %.1f ms", (ProcessInfo.processInfo.systemUptime - stopAt) * 1000)
        setState("Paste requested · copy last transcript if needed")
    }

    /// Updates the menu-bar timer and the status line while recording: elapsed time and words already transcribed.
    private func showRecordingProgress() {
        guard recording else { return }
        let elapsed = Int(Date().timeIntervalSince(startedAt))
        let clock = String(format: "%d:%02d", elapsed / 60, elapsed % 60)
        setMenuBar(.recording, clock)
        let words = wordsCaptured == 0 ? (elapsed < 40 ? "" : " · transcribing as you talk") : " · \(wordsCaptured.formatted()) words captured"
        setState("Listening \(clock)\(words)\(foundryNote) · \(model.trigger.stopHint) to finish")
    }

    @objc private func recoverDraft() {
        guard let text = Draft.recoverable() else { recoverItem?.isHidden = true; return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        lastTranscript = text; Draft.clearRecoverable(); recoverItem?.isHidden = true
        setState("Recovered dictation copied · ⌘V to paste")
    }

    @objc private func copyLast() {
        guard !lastTranscript.isEmpty else { setState("No transcript in this session yet"); return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(lastTranscript, forType: .string)
        setState("Last transcript copied")
    }
    @objc private func showLast() { show("Last transcript", lastTranscript.isEmpty ? "No transcript in this session yet." : lastTranscript) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func downloadModel() {
        guard model.downloadProgress == nil else { return }
        // SaySo never connects anywhere on its own: each download is confirmed, and goes only to huggingface.co (see DownloadGate).
        let alert = NSAlert()
        alert.messageText = "Download the Phonon-2 speech model?"
        alert.informativeText = "SaySo will connect to huggingface.co once to download about 330 MB. This is the only network access SaySo makes; dictation itself never leaves this Mac."
        alert.addButton(withTitle: "Download"); alert.addButton(withTitle: "Not Now")
        modalVisible = true; NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal(); modalVisible = false
        guard answer == .alertFirstButtonReturn else { setState("Phonon-2 model missing · download from the menu"); return }
        model.downloadProgress = 0
        setState("Downloading Phonon-2 model…")
        LocalTranscriber.downloadModels(progress: { [weak self] p in
            self?.model.downloadProgress = p
            self?.stateItem.title = "Downloading model… \(Int(p * 100))%"
        }, completion: { [weak self] error in
            guard let self = self else { return }
            self.model.downloadProgress = nil
            self.model.refreshPermissions(); self.updatePermissionTimer()
            if let error = error { self.show("Model download failed", error.localizedDescription); self.setState("Phonon-2 model missing"); return }
            self.startPreload()
        })
    }

    /// Verifies and loads Phonon-2 off the main thread. Recording stays disabled until it succeeds; a failure is shown in the
    /// menu, and damaged files are deleted so the download is offered again.
    private func startPreload(then done: ((Error?) -> Void)? = nil) {
        guard !speechLoading && !speechReady else { return }
        if Draft.recoverable() != nil { trace("an unfinished dictation can be recovered from the menu") }
        speechLoading = true; speechError = nil
        // A compiled, signed copy on disk means this is not the first run: the load is still fully verified, but dictation can
        // start right away (see toggle()). Only a first-run compile keeps the "preparing" message and blocks recording.
        warmLoad = ModelCache.hasCompiledCopy
        let warm = warmLoad
        setState(warm ? readyHint : "Preparing Phonon-2… (first run takes a few minutes)")
        let loadStart = ProcessInfo.processInfo.systemUptime
        transcriber.preload(progress: { [weak self] text in
            guard let self = self, !self.starting && !self.recording && !self.finishing else { return }
            if warm && !text.contains("a few minutes") { return }
            self.setState(text)
        }) { [weak self] error in
            guard let self = self else { return }
            trace("timing: Phonon-2 ready in %.1f ms (warm: %d, ok: %d)", (ProcessInfo.processInfo.systemUptime - loadStart) * 1000, warm ? 1 : 0, error == nil ? 1 : 0)
            self.speechLoading = false
            self.speechReady = error == nil
            self.speechError = error?.localizedDescription
            self.model.refreshPermissions(); self.updatePermissionTimer()
            done?(error)
            guard !self.recording && !self.finishing && !self.starting else { return }
            if let error = error {
                self.setState(LocalTranscriber.modelInstalled ? "Phonon-2 failed to load · start dictation to retry" : "Phonon-2 model damaged · download it again")
                trace("Phonon-2 unavailable: %@", error.localizedDescription)
            } else { self.setState(self.readyHint) }
        }
    }

    /// ⌘W closes the window (SaySo keeps running in the menu bar); ⌘Q quits completely.
    private func installMainMenu() {
        let main = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu(title: AppInfo.name)
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        let quitItem = appMenu.addItem(withTitle: "Quit \(AppInfo.name)", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        appItem.submenu = appMenu; main.addItem(appItem)
        NSApp.mainMenu = main
    }
    func applicationWillTerminate(_ notification: Notification) {
        cancelHoldTimer()
        generation = UUID(); cleanup(keepWarm: false)
        if let token = activityToken { ProcessInfo.processInfo.endActivity(token); activityToken = nil }
        if let hotKey = hotKey { UnregisterEventHotKey(hotKey) }
        if let handler = handler { RemoveEventHandler(handler) }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let observer = activationObserver { wsCenter.removeObserver(observer) }
        if let observer = wakeObserver { wsCenter.removeObserver(observer) }
        if let observer = sessionObserver { wsCenter.removeObserver(observer) }
        if let observer = audioObserver { NotificationCenter.default.removeObserver(observer) }
        removeDefaultInputListener()
        gestureMonitors.forEach(NSEvent.removeMonitor)
        transcriber.shutdown()
    }
}

private let traceLock = NSLock()

/// Monotonic milliseconds (the clock NSEvent timestamps use), for the latency traces.
func uptimeMs() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

/// Diagnostics (never transcript text, except in --self-test) to ~/Library/Logs/Sayso.log and stderr.
func trace(_ format: String, _ args: CVarArg...) {
    let line = "\(Date()) SaySo: " + String(format: format, arguments: args) + "\n"
    let data = line.data(using: .utf8)!
    traceLock.lock()
    defer { traceLock.unlock() }
    FileHandle.standardError.write(data)
    let url = AppInfo.logURL
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
    else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}

// `Sayso --foundry-lookup <resource name or URL>` runs the same lookup as Speech engine › Look up models and prints the result.
if let i = CommandLine.arguments.firstIndex(of: "--foundry-lookup"), CommandLine.arguments.count > i + 1 {
    let r = FoundryDiscovery.run(CommandLine.arguments[i + 1])
    if let res = r.resource { print("resource: \(res.name) · \(res.kind) · \(res.location) · subdomain \(res.subdomain.isEmpty ? "(none)" : res.subdomain)") }
    if let w = r.warning { print("warning: \(w)") }
    for m in r.models {
        let src = m.source == .deployed ? "deployed" : "built-in"
        print("\(m.available ? "available  " : "unavailable") [\(src) · \(m.proto.rawValue)] \(m.name) (\(m.note)): \(m.detail)")
    }
    if let p = r.problem { print("problem: \(p)") }
    exit(r.models.contains { $0.available } ? 0 : 1)
}

// `Sayso --stream-test <audio file> [speed] [off|tidy|clarify] [prep|noprep]` replays a file into the live dictation path at
// `speed`× real time (default 1), then prints how long stopping took, the real-time factor, and the transcript. It is how long
// sessions are tested. `prep` (the default, as in the app) filters, trims, compacts and levels the audio and cuts chunks at
// pauses; `noprep` replays the raw audio with Phonon's 25–35 s windows, for comparison.
if let i = CommandLine.arguments.firstIndex(of: "--stream-test"), CommandLine.arguments.count > i + 1 {
    let speed = CommandLine.arguments.count > i + 2 ? Double(CommandLine.arguments[i + 2]) ?? 1 : 1
    let mode = CommandLine.arguments.count > i + 3 ? CleanupMode(rawValue: CommandLine.arguments[i + 3]) ?? .off : .off
    let prep: AudioPrep.Options = CommandLine.arguments.count > i + 4 && CommandLine.arguments[i + 4] == "noprep" ? .off : AudioPrep.Options()
    Draft.folder = FileManager.default.temporaryDirectory.appendingPathComponent("sayso-stream-test-\(ProcessInfo.processInfo.processIdentifier)")
    MainActor.assumeIsolated {
        do {
            let samples = try FileSource(url: URL(fileURLWithPath: CommandLine.arguments[i + 1])).readAll()
            let engine = LocalTranscriber()
            let loadStart = Date()
            engine.preload(completion: { error in
                if let error = error { print("load failed: \(error)"); exit(1) }
                print(String(format: "model ready in %.2f s", Date().timeIntervalSince(loadStart)))
                let collector = AudioCollector(input: AudioCollector.format, highPass: prep.enabled)!
                let stream = DictationStream(transcriber: engine, collector: collector, cleaner: Cleaner.make(mode: mode, customWords: ""), prep: prep)
                stream.onProgress = { words in print(String(format: "progress %.0f s: %d words", Date().timeIntervalSince(loadStart), words)) }
                stream.start()
                let step = 1_600, start = Date()   // 100 ms of audio per tick
                var fed = 0
                Timer.scheduledTimer(withTimeInterval: 0.1 / speed, repeats: true) { timer in
                    let end = min(fed + step, samples.count)
                    collector.append(samples: samples[fed..<end]); fed = end
                    guard fed == samples.count else { return }
                    timer.invalidate()
                    let stopped = Date()
                    stream.finish { text, error in
                        let wait = Date().timeIntervalSince(stopped), audio = Double(samples.count) / 16_000
                        print(String(format: "audio %.1f s · replay %.1f s · stop-to-text %.2f s · words %d · error %@", audio, stopped.timeIntervalSince(start), wait, text.split(separator: " ").count, error.map { "\($0)" } ?? "none"))
                        print(text); Draft.clear(); exit(error == nil ? 0 : 1)
                    }
                }
            })
            RunLoop.main.run()
        } catch { print("\(error)"); exit(1) }
    }
}

// `Sayso --transcribe <audio file>` prints the Phonon-2 transcript, to check the model install without the microphone.
if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), CommandLine.arguments.count > i + 1 {
    do {
        let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        // Same 2-hour ceiling as dictation. Phonon reads the file in 10 s windows rather than all at once.
        let file = try FileSource.open(url)
        guard Double(file.length) / file.processingFormat.sampleRate <= DictationApp.maxSessionSeconds else { throw NSError(domain: "Sayso", code: 5, userInfo: [NSLocalizedDescriptionKey: "Audio longer than 2 hours is not supported."]) }
        try LocalTranscriber.verifyAndSign()
        print(try Transcriber(bundle: LocalTranscriber.modelURL).transcribe(url: url).text); exit(0)
    } catch { FileHandle.standardError.write("\(error)\n".data(using: .utf8)!); exit(1) }
}

if AppInfo.backupUsesShift { ShortcutTrigger.backupLabel = "⌃⌥⇧Space"; ShortcutTrigger.backupTitle = "Control–Option–Shift–Space" }

if let i = CommandLine.arguments.firstIndex(of: "--render-previews"), CommandLine.arguments.count > i + 1 {
    exit(MainActor.assumeIsolated { PreviewRenderer.run(to: CommandLine.arguments[i + 1]) })
}

let app = NSApplication.shared
let delegate = DictationApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
