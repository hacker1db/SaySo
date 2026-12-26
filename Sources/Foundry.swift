import Foundation
import PhononCoreML

/// Microsoft Entra tokens from the Azure CLI (`az account get-access-token`). No keys are stored: the CLI's own login is used,
/// tokens stay in memory and are refreshed five minutes before they expire. Apps opened from the Dock do not get a shell PATH,
/// so the usual install locations are searched.
enum AzureCLI {
    static let speechScope = "https://cognitiveservices.azure.com/.default"
    static let aiScope = "https://ai.azure.com/.default"
    static let managementScope = "https://management.azure.com/.default"
    private static let lock = NSLock()
    private static var cache: [String: (token: String, expires: Date)] = [:]
    private static let scopeDefaultsKey = "foundryRealtimeScope"
    /// The scope the Realtime WebSocket last accepted, remembered across launches so the first dictation does not try the
    /// wrong one first (a failed `az` call or a 401 handshake costs a second or more).
    private static var realtimeScope: String = {
        let saved = UserDefaults.standard.string(forKey: scopeDefaultsKey)
        return saved == speechScope ? speechScope : aiScope
    }()
    private static let prefetchQueue = DispatchQueue(label: "sayso.azure.prefetch", qos: .utility)

    static var path: String? {
        ["/opt/homebrew/bin/az", "/usr/local/bin/az", "/usr/bin/az"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var preferredRealtimeScope: String {
        lock.lock(); defer { lock.unlock() }; return realtimeScope
    }

    static func setPreferredRealtimeScope(_ scope: String) {
        lock.lock(); let changed = realtimeScope != scope; realtimeScope = scope; lock.unlock()
        if changed { UserDefaults.standard.set(scope, forKey: scopeDefaultsKey) }
    }

    /// Fetches (and caches) a token for `scope` in the background, so the next dictation does not wait about a second for `az`.
    /// Only called while the Azure AI Foundry engine is selected. Failures are ignored here; the dictation reports them.
    static func prefetch(scope: String) {
        prefetchQueue.async {
            let started = uptimeMs()
            do { _ = try token(scope: scope); trace("azure token ready in %.0f ms", uptimeMs() - started) }
            catch { trace("azure token prefetch failed: %@", error.localizedDescription) }
        }
    }

    /// A bearer token for `scope`. Blocks while `az` runs (about a second on a cache miss), so call it off the main thread.
    static func token(scope: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[scope], hit.expires.timeIntervalSinceNow > 300 { return hit.token }
        guard let az = path else {
            throw NSError(domain: "Sayso", code: 20, userInfo: [NSLocalizedDescriptionKey: "Azure CLI not found. Install it with `brew install azure-cli`, then run `az login`."])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: az)
        process.arguments = ["account", "get-access-token", "--scope", scope, "--output", "json"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out; process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["accessToken"] as? String else {
            let hint = errText.contains("az login") || errText.lowercased().contains("login") ? " Run `az login`." : ""
            throw NSError(domain: "Sayso", code: 21, userInfo: [NSLocalizedDescriptionKey: "Azure CLI could not get a token.\(hint) \(errText.split(separator: "\n").first ?? "")"])
        }
        let expires = (json["expires_on"] as? Double).map(Date.init(timeIntervalSince1970:))
            ?? (json["expires_on"] as? Int).map { Date(timeIntervalSince1970: Double($0)) }
            ?? Date().addingTimeInterval(1800)
        cache[scope] = (token, expires)
        return token
    }
}

/// The only network path for the Foundry engine. Like `DownloadGate`, it refuses any request or redirect outside its hosts:
/// Azure Resource Manager (resource & deployment lookup), `*.cognitiveservices.azure.com` (fast transcription),
/// `*.openai.azure.com` (OpenAI `/audio/transcriptions`), and `wss://*.services.ai.azure.com/mai/v1/realtime`
/// (MAI-Transcribe-2-Streaming). It is used only while the Azure AI Foundry engine is selected; with the default local
/// engine SaySo makes no Azure calls at all.
final class AzureGate: NSObject, URLSessionTaskDelegate {
    static func allows(_ url: URL?) -> Bool {   // AzureGate
        FoundryConfig.isAllowedAzureURL(url)
    }
    static let session: URLSession = {   // AzureGate session
        let config = URLSessionConfiguration.ephemeral   // AzureGate
        config.httpCookieStorage = nil; config.urlCache = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config, delegate: AzureGate(), delegateQueue: nil)   // AzureGate
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,   // AzureGate
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {   // AzureGate
        guard AzureGate.allows(request.url) else { trace("blocked redirect to %@", request.url?.host ?? "?"); task.cancel(); completionHandler(nil); return }
        completionHandler(request)
    }

    /// Sends a request through the gate and waits for it. Call off the main thread.
    static func send(_ request: URLRequest) throws -> (Int, Data) {   // AzureGate
        guard allows(request.url) else { throw NSError(domain: "Sayso", code: 22, userInfo: [NSLocalizedDescriptionKey: "Blocked a request outside Azure."]) }
        let done = DispatchSemaphore(value: 0)
        var result: Result<(Int, Data), Error> = .failure(NSError(domain: "Sayso", code: 23))
        session.dataTask(with: request) { data, response, error in   // AzureGate
            if let error = error { result = .failure(error) }
            else { result = .success(((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data())) }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }

    /// Opens a Realtime WebSocket through the gate.
    static func webSocketTask(with request: URLRequest) throws -> URLSessionWebSocketTask {   // AzureGate
        guard allows(request.url) else { throw NSError(domain: "Sayso", code: 22, userInfo: [NSLocalizedDescriptionKey: "Blocked a WebSocket outside Azure."]) }
        return session.webSocketTask(with: request)   // AzureGate
    }
}

/// Transcribes one chunk with Azure AI Foundry (Azure Speech fast transcription or Azure OpenAI `/audio/transcriptions`).
/// Any failure, including not being signed in, a network error or throttling, falls back to Phonon-2 on this Mac for that
/// chunk, so a dictation never fails because of the cloud. `onFallback` reports why (on the main queue) so the status line
/// can say so.
final class FoundryEngine: SpeechEngine {
    let resource: String, model: String, proto: FoundryProtocol
    private let fallback: SpeechEngine
    private let onFallback: (String) -> Void
    private let queue = DispatchQueue(label: "sayso.foundry", qos: .userInitiated, attributes: .concurrent)

    init(resource: String, model: String, proto: FoundryProtocol = .speechFast, fallback: SpeechEngine, onFallback: @escaping (String) -> Void) {
        self.resource = resource; self.model = model; self.proto = proto; self.fallback = fallback; self.onFallback = onFallback
    }

    func transcribe(_ samples: [Float], completion: @escaping (Result<String, Error>) -> Void) {
        // Nothing but silence or a key click: no upload. (`AudioPrep.hasSpeech` also covers the old −40 dBFS peak gate.)
        guard AudioPrep.hasSpeech(AudioPrep.frameEnergies(samples)) else {
            trace("foundry: skipped %.1f s without speech", Double(samples.count) / 16_000)
            DispatchQueue.main.async { completion(.success("")) }; return
        }
        queue.async {
            do {
                let text = try FoundryEngine.request(samples: samples, resource: self.resource, model: self.model, proto: self.proto)
                DispatchQueue.main.async { completion(.success(text)) }
            } catch {
                trace("foundry chunk failed, using Phonon-2: %@", error.localizedDescription)
                DispatchQueue.main.async {
                    self.onFallback(error.localizedDescription)
                    self.fallback.transcribe(samples, completion: completion)
                }
            }
        }
    }

    /// One transcription call, retried on 429 and 5xx (1 s, then 3 s). Throws with a readable reason otherwise.
    static func request(samples: [Float], resource: String, model: String, proto: FoundryProtocol = .speechFast) throws -> String {
        let boundary = "sayso-\(UUID().uuidString)"
        let wavData = FoundryConfig.wav(samples)
        let url: URL
        let body: Data
        switch proto {
        case .speechFast:
            url = FoundryConfig.transcribeURL(resource: resource)
            body = FoundryConfig.multipart(wav: wavData, definition: FoundryConfig.definition(model: model), boundary: boundary)
        case .openaiAudio:
            guard let openAIURL = FoundryConfig.openAITranscribeURL(resource: resource, deployment: model) else {
                throw NSError(domain: "Sayso", code: 24, userInfo: [NSLocalizedDescriptionKey: "Invalid deployment name \u{201C}\(model)\u{201D}."])
            }
            url = openAIURL
            body = FoundryConfig.openAIMultipart(wav: wavData, boundary: boundary)
        case .maiRealtime:
            throw NSError(domain: "Sayso", code: 24, userInfo: [NSLocalizedDescriptionKey: "MAI Realtime requires a streaming session."])
        }
        var lastError = ""
        for (attempt, delay) in [0.0, 1.0, 3.0].enumerated() {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            var req = URLRequest(url: url)   // AzureGate
            req.httpMethod = "POST"
            req.setValue("Bearer \(try AzureCLI.token(scope: AzureCLI.speechScope))", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (status, data) = try AzureGate.send(req)
            if status == 200 {
                let parsed = proto == .openaiAudio
                    ? FoundryConfig.openAITranscript(fromResponse: data)
                    : FoundryConfig.transcript(fromResponse: data)
                guard let text = parsed else {
                    let service = proto == .openaiAudio ? "Azure OpenAI" : "Azure Speech"
                    throw NSError(domain: "Sayso", code: 24, userInfo: [NSLocalizedDescriptionKey: "Unexpected response from \(service)."])
                }
                return text
            }
            lastError = FoundryConfig.errorReason(status: status, body: data, proto: proto)
            guard status == 429 || status >= 500, attempt < 2 else { break }
        }
        throw NSError(domain: "Sayso", code: 25, userInfo: [NSLocalizedDescriptionKey: lastError])
    }
}

/// Real-time streaming dictation over Azure AI Foundry's `/mai/v1/realtime` WebSocket (`MAI-Transcribe-2-Streaming`).
/// Streams 16 kHz mono PCM16 audio as you talk so stopping only commits the tail. With audio preparation on, stretches of
/// silence are not sent at all (speech is sent with 210 ms around it), turns are committed in a pause 15–35 s apart, and the
/// silence after your last word is not sent when you stop. Any auth, connection, or protocol failure transparently falls back
/// to Phonon-2 on this Mac for all uncommitted audio so no speech is lost. All public methods run on main.
final class FoundryStreamingSession: DictationSession {
    private enum State { case connecting, ready, failed }

    private let resource: String
    private let model: String
    private var collector: AudioCollector?
    private let cleaner: Cleaner
    private let fallback: SpeechEngine
    private let onFallback: (String) -> Void
    private var connectStarted = false
    private var connectAt = 0.0
    private var prep: AudioPrep.Options
    private let connectQueue = DispatchQueue(label: "sayso.foundry.realtime", qos: .userInitiated)

    private var task: URLSessionWebSocketTask?   // AzureGate
    private var state: State = .connecting
    private var currentScope = AzureCLI.preferredRealtimeScope
    private var retriedScope = false
    private var sentSamples = 0
    private var committedSamples = 0
    private var pendingCommitEnds: [Int] = []
    private var commitMark = 0        // where the current turn started (sample index), committed or skipped as silence
    private var sentSinceCommit = 0   // samples actually sent since the last commit
    private var skippedSamples = 0
    private var currentDeltas = ""
    private var turnIndex = 0
    private var texts: [Int: String] = [:]
    private var refining: Set<Int> = []
    private var refineCutoff = false
    private var pendingFallbackChunks = 0
    private var firstError: Error?
    private var tickTimer: Timer?
    private var finishTimeout: DispatchWorkItem?
    private var done: ((String, Error?) -> Void)?
    private var finishing = false
    private var cancelled = false
    private var reportedFallback = false

    var onProgress: ((Int) -> Void)?

    private static let rate = 16_000
    private static let tickSeconds = 0.15
    private static let minChunkSamples = 1_600       // 100 ms
    private static let maxChunkSamples = 4_800       // 300 ms
    private static let autoCommitSamples = 35 * 16_000
    private static let minCommitSamples = 15 * 16_000
    /// Audio this recent is held back one tick, so the speech detector sees what follows it before it is sent or skipped.
    private static let lookaheadSamples = AudioPrep.padFrames * AudioPrep.frameSamples
    private static let finishGraceSeconds = 6.0

    /// `collector` may be nil when the session is created before the microphone is running: call `beginHandshake()` right away so the
    /// token and WebSocket handshake overlap with audio engine setup, then `attach(_:prep:)` and `start()` once audio flows.
    init(resource: String, model: String, collector: AudioCollector? = nil, cleaner: Cleaner = .none,
         fallback: SpeechEngine, onFallback: @escaping (String) -> Void, prep: AudioPrep.Options = .off) {
        self.resource = resource
        self.model = model
        self.collector = collector
        self.cleaner = cleaner
        self.fallback = fallback
        self.onFallback = onFallback
        self.prep = prep
    }

    /// Starts fetching the token and opening the WebSocket. Safe to call more than once.
    func beginHandshake() {
        guard !connectStarted, !cancelled else { return }
        connectStarted = true; connectAt = uptimeMs()
        openSession(scope: currentScope)
    }

    /// Audio preparation is decided once the microphone is running (voice isolation turns normalization off).
    func attach(_ collector: AudioCollector, prep: AudioPrep.Options) { self.collector = collector; self.prep = prep }

    func start() {
        tickTimer = Timer.scheduledTimer(withTimeInterval: Self.tickSeconds, repeats: true) { [weak self] _ in
            self?.pumpAudio(flushAll: false)
        }
        beginHandshake()
        pumpAudio(flushAll: false)
    }

    private func openSession(scope: String) {
        currentScope = scope
        let resource = self.resource
        connectQueue.async { [weak self] in
            let tokenResult = Result { try AzureCLI.token(scope: scope) }
            DispatchQueue.main.async {
                guard let self = self, !self.cancelled, !self.finishing else { return }
                switch tokenResult {
                case .failure(let error):
                    let alt = scope == AzureCLI.aiScope ? AzureCLI.speechScope : AzureCLI.aiScope
                    if !self.retriedScope {
                        self.retriedScope = true
                        self.openSession(scope: alt)
                        return
                    }
                    self.handleFailure(error.localizedDescription)
                case .success(let token):
                    var req = URLRequest(url: FoundryConfig.realtimeURL(resource: resource))   // AzureGate
                    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    do {
                        let ws = try AzureGate.webSocketTask(with: req)
                        self.task = ws
                        ws.resume()
                        self.receiveNext(on: ws)
                    } catch {
                        self.handleFailure(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func receiveNext(on ws: URLSessionWebSocketTask) {   // AzureGate
        ws.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, !self.cancelled, self.task === ws else { return }
                switch result {
                case .failure(let error):
                    let status = (ws.response as? HTTPURLResponse)?.statusCode
                    if let status = status, (status == 401 || status == 403), !self.retriedScope, self.state == .connecting, !self.finishing {
                        self.retriedScope = true
                        self.closeSocket()
                        let alt = self.currentScope == AzureCLI.aiScope ? AzureCLI.speechScope : AzureCLI.aiScope
                        self.openSession(scope: alt)
                        return
                    }
                    let reason = status.map { FoundryConfig.errorReason(status: $0, body: Data(), proto: .maiRealtime) } ?? error.localizedDescription
                    self.handleFailure(reason)
                case .success(let message):
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let raw): data = raw
                    @unknown default: data = Data()
                    }
                    self.handleServerData(data, on: ws)
                    if !self.cancelled, self.task === ws { self.receiveNext(on: ws) }
                }
            }
        }
    }

    private func sendJSON(_ data: Data, on ws: URLSessionWebSocketTask) {   // AzureGate
        guard let text = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(text)) { [weak self] error in
            guard let error = error else { return }
            DispatchQueue.main.async {
                guard let self = self, !self.cancelled, self.task === ws else { return }
                self.handleFailure(error.localizedDescription)
            }
        }
    }

    private func handleServerData(_ data: Data, on ws: URLSessionWebSocketTask) {   // AzureGate
        guard let event = FoundryConfig.parseRealtimeEvent(data) else { return }
        switch event {
        case .sessionCreated:
            AzureCLI.setPreferredRealtimeScope(currentScope)
            sendJSON(FoundryConfig.realtimeSessionUpdate(model: model), on: ws)
        case .sessionUpdated:
            state = .ready
            trace("foundry realtime session ready in %.0f ms (%@)", uptimeMs() - connectAt, model)
            pumpAudio(flushAll: false)
        case .bufferCommitted:
            break
        case .delta(let text):
            currentDeltas += text
        case .intermediate:
            break
        case .completed(let transcript):
            let raw = transcript.isEmpty ? currentDeltas.trimmingCharacters(in: .whitespacesAndNewlines) : transcript
            currentDeltas = ""
            let end = pendingCommitEnds.isEmpty ? sentSamples : pendingCommitEnds.removeFirst()
            committedSamples = max(committedSamples, end)
            collector?.discard(before: committedSamples)
            recordSegment(raw)
            if finishing && pendingCommitEnds.isEmpty {
                finishTimeout?.cancel(); finishTimeout = nil
                closeSocket()
                deliverIfDone()
            }
        case .failed(let reason):
            handleFailure(reason)
        case .ignored:
            break
        }
    }

    private func pumpAudio(flushAll: Bool, until limit: Int? = nil) {
        guard !cancelled, state == .ready, let ws = task, let collector = collector else { return }
        if prep.enabled { pumpPrepared(flushAll: flushAll, until: limit ?? collector.count, on: ws); return }
        let n = limit ?? collector.count
        let minSize = flushAll ? 1 : Self.minChunkSamples
        while n - sentSamples >= minSize {
            let end = min(sentSamples + Self.maxChunkSamples, n)
            let chunk = collector.slice(sentSamples..<end)
            sendJSON(FoundryConfig.realtimeAudioAppend(chunk), on: ws)
            sentSamples = end
        }
        let lastCommittedOrPending = pendingCommitEnds.last ?? committedSamples
        if !flushAll && sentSamples - lastCommittedOrPending >= Self.autoCommitSamples {
            sendJSON(FoundryConfig.realtimeAudioCommit, on: ws)
            pendingCommitEnds.append(sentSamples)
        }
    }

    /// First frame-aligned sample at or after `index`: frame energies exist only from there (see `AudioCollector`).
    private static func frameCeil(_ index: Int) -> Int {
        (index + AudioPrep.frameSamples - 1) / AudioPrep.frameSamples * AudioPrep.frameSamples
    }

    /// Sends speech and skips silence, judging each 30 ms frame against the last few seconds; commits a turn once 15 s have
    /// gone by and you pause, or at 35 s whatever happens.
    private func pumpPrepared(flushAll: Bool, until n: Int, on ws: URLSessionWebSocketTask) {   // AzureGate
        guard let collector = collector else { return }
        let size = AudioPrep.frameSamples
        let contextStart = Self.frameCeil(max(committedSamples, sentSamples - 5 * Self.rate))
        let energies = collector.energies(contextStart..<n)
        let speech = AudioPrep.speechMask(energies, hangover: AudioPrep.padFrames)
        let sendable = flushAll ? n : max(sentSamples, (n - Self.lookaheadSamples) / size * size)
        while sendable - sentSamples >= (flushAll ? 1 : Self.minChunkSamples) {
            let end = min(sentSamples + Self.maxChunkSamples, sendable)
            let f0 = max(0, (sentSamples - contextStart) / size), f1 = min(speech.count, (end - contextStart + size - 1) / size)
            let hasSpeech = f0 < f1 ? speech[f0..<f1].contains(true) : (speech.last ?? false)
            if hasSpeech {
                sendJSON(FoundryConfig.realtimeAudioAppend(collector.slice(sentSamples..<end)), on: ws)
                sentSinceCommit += end - sentSamples
            } else {
                skippedSamples += end - sentSamples
            }
            sentSamples = end
        }
        guard !flushAll else { return }
        let turn = sentSamples - commitMark
        let heard = Array(energies.prefix(max(0, (sentSamples - contextStart) / size)))
        if turn >= Self.autoCommitSamples || (turn >= Self.minCommitSamples && AudioPrep.endsInPause(heard)) { commitTurn(on: ws) }
    }

    /// Ends the current turn. A turn with no speech in it is not sent for transcription; its audio is dropped right away
    /// unless an earlier turn is still out (that audio is kept for the Phonon-2 fallback until its transcript arrives).
    private func commitTurn(on ws: URLSessionWebSocketTask) {   // AzureGate
        if sentSinceCommit >= Self.minChunkSamples {
            sendJSON(FoundryConfig.realtimeAudioCommit, on: ws)
            pendingCommitEnds.append(sentSamples)
            sentSinceCommit = 0
        } else if sentSinceCommit == 0 && pendingCommitEnds.isEmpty {
            committedSamples = sentSamples
            collector?.discard(before: committedSamples)
        }
        commitMark = sentSamples
    }

    /// Where the speech ends in the last ten seconds (210 ms after the last word, a stop-key click not counted), so the
    /// silence before you stopped is not sent.
    private func trimmedEnd(_ n: Int) -> Int {
        let start = Self.frameCeil(max(committedSamples, n - 10 * Self.rate))
        guard start < n, let collector = collector else { return n }
        let energies = collector.energies(start..<n)
        guard let range = AudioPrep.trimRange(energies, count: n - start) else { return max(sentSamples, start) }
        return max(sentSamples, min(n, start + range.upperBound))
    }

    private func recordSegment(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let index = turnIndex; turnIndex += 1
        let base = cleaner.prepare(trimmed)
        texts[index] = cleaner.finish(base)
        if let refine = cleaner.refine, !refineCutoff, !base.isEmpty {
            refining.insert(index)
            refine(base) { [weak self] better in
                guard let self = self, !self.cancelled, self.refining.remove(index) != nil else { return }
                if let better = better { self.texts[index] = better; self.checkpoint() }
                self.deliverIfDone()
            }
        }
        checkpoint()
    }

    private var joined: String { cleaner.join((0..<turnIndex).compactMap { texts[$0] }) }

    private func checkpoint() {
        let text = joined
        Draft.save(text)
        onProgress?(text.split(whereSeparator: { $0.isWhitespace }).count)
    }

    private func handleFailure(_ reason: String) {
        guard state != .failed else { return }
        state = .failed
        closeSocket()
        trace("foundry realtime failed, using Phonon-2: %@", reason)
        if !reportedFallback {
            reportedFallback = true
            onFallback(reason)
        }
        if finishing {
            finishTimeout?.cancel(); finishTimeout = nil
            pendingCommitEnds.removeAll()
            fallbackRemainingAudio()
        }
    }

    private func fallbackRemainingAudio() {
        guard let collector = collector else { deliverIfDone(); return }
        let n = collector.count
        guard n > committedSamples, n >= 8_000 else {
            committedSamples = n
            collector.discard(before: n)
            deliverIfDone()
            return
        }
        let tail = collector.slice(committedSamples..<n)
        committedSamples = n
        collector.discard(before: n)
        let windows = Segmenter.plan(tail).compactMap { w -> [Float]? in
            prep.enabled ? AudioPrep.prepare(tail[w.0..<w.1], options: prep) : Array(tail[w.0..<w.1])
        }
        guard !windows.isEmpty else { deliverIfDone(); return }
        for chunk in windows {
            let index = turnIndex; turnIndex += 1
            pendingFallbackChunks += 1
            fallback.transcribe(chunk) { result in
                guard !self.cancelled else { return }
                switch result {
                case .success(let text) where !text.isEmpty:
                    let base = self.cleaner.prepare(text)
                    self.texts[index] = self.cleaner.finish(base)
                    if let refine = self.cleaner.refine, !self.refineCutoff, !base.isEmpty {
                        self.refining.insert(index)
                        refine(base) { better in
                            guard !self.cancelled, self.refining.remove(index) != nil else { return }
                            if let better = better { self.texts[index] = better; self.checkpoint() }
                            self.deliverIfDone()
                        }
                    }
                    self.checkpoint()
                case .success: break
                case .failure(let error): if self.firstError == nil { self.firstError = error }
                }
                self.pendingFallbackChunks -= 1
                self.deliverIfDone()
            }
        }
    }

    func finish(_ completion: @escaping (String, Error?) -> Void) {
        tickTimer?.invalidate(); tickTimer = nil
        finishing = true
        done = completion
        let n = collector?.count ?? 0
        trace("foundry realtime finish: %d samples, %d committed, %d silent skipped, state: %@", n, committedSamples, skippedSamples, "\(state)")
        cleaner.stopped()
        if cleaner.refine != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + cleaner.refineWait) {
                guard !self.cancelled else { return }
                self.refineCutoff = true
                if !self.refining.isEmpty { trace("clarify: %d chunks kept their Tidy text", self.refining.count) }
                self.refining.removeAll()
                self.deliverIfDone()
            }
        }
        if n < 8_000 && texts.isEmpty {
            closeSocket()
            collector?.discard(before: n)
            deliverIfDone()
            return
        }
        switch state {
        case .ready:
            if prep.enabled {
                pumpAudio(flushAll: true, until: trimmedEnd(n))
                if sentSinceCommit > 0, let ws = task {
                    sendJSON(FoundryConfig.realtimeAudioCommit, on: ws)
                    pendingCommitEnds.append(sentSamples)
                    sentSinceCommit = 0
                }
            } else {
                pumpAudio(flushAll: true)
                let lastCommittedOrPending = pendingCommitEnds.last ?? committedSamples
                if sentSamples > lastCommittedOrPending, let ws = task {
                    sendJSON(FoundryConfig.realtimeAudioCommit, on: ws)
                    pendingCommitEnds.append(sentSamples)
                }
            }
            if pendingCommitEnds.isEmpty {
                closeSocket()
                deliverIfDone()
                return
            }
            let guardWork = DispatchWorkItem { [weak self] in
                guard let self = self, !self.cancelled, self.done != nil else { return }
                self.handleFailure("Timed out waiting for Azure Realtime transcription.")
            }
            finishTimeout = guardWork
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.finishGraceSeconds, execute: guardWork)
        case .connecting:
            // If the WebSocket hasn't finished connecting by the time the user stops, fall back immediately instead of stalling.
            handleFailure("Azure Realtime was still connecting.")
        case .failed:
            fallbackRemainingAudio()
        }
    }

    private func deliverIfDone() {
        guard let done = done, pendingCommitEnds.isEmpty, pendingFallbackChunks == 0,
              refining.isEmpty || refineCutoff else { return }
        self.done = nil
        finishTimeout?.cancel(); finishTimeout = nil
        done(joined, firstError)
    }

    private func closeSocket() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    func cancel() {
        cancelled = true
        tickTimer?.invalidate(); tickTimer = nil
        finishTimeout?.cancel(); finishTimeout = nil
        closeSocket()
        done = nil
    }
}

/// Probes `MAI-Transcribe-2-Streaming` over `/mai/v1/realtime` with one second of silence so "Look up models" and
/// `--foundry-lookup` confirm auth, deployment, and WebSocket reachability. Call off the main thread.
enum FoundryStreamingProbe {
    static func probe(resource: String, model: String) throws {
        let primary = AzureCLI.preferredRealtimeScope
        let secondary = primary == AzureCLI.aiScope ? AzureCLI.speechScope : AzureCLI.aiScope
        do {
            try attempt(resource: resource, model: model, scope: primary)
            AzureCLI.setPreferredRealtimeScope(primary)
        } catch let err as NSError where err.code == 401 || err.code == 403 || err.code == 21 {
            try attempt(resource: resource, model: model, scope: secondary)
            AzureCLI.setPreferredRealtimeScope(secondary)
        }
    }

    private static func attempt(resource: String, model: String, scope: String) throws {
        let token = try AzureCLI.token(scope: scope)
        var req = URLRequest(url: FoundryConfig.realtimeURL(resource: resource))   // AzureGate
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let ws = try AzureGate.webSocketTask(with: req)
        let lock = NSLock()
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<Void, Error>?
        var committed = false

        func finish(_ r: Result<Void, Error>) {
            lock.lock()
            let first = outcome == nil
            if first { outcome = r }
            lock.unlock()
            if first {
                ws.cancel(with: .normalClosure, reason: nil)
                sem.signal()
            }
        }

        func send(_ data: Data) {
            guard let text = String(data: data, encoding: .utf8) else { return }
            ws.send(.string(text)) { error in
                if let error = error { finish(.failure(error)) }
            }
        }

        func next() {
            ws.receive { result in
                switch result {
                case .failure(let error):
                    let status = (ws.response as? HTTPURLResponse)?.statusCode
                    if let status = status {
                        finish(.failure(NSError(domain: "Sayso", code: status, userInfo: [NSLocalizedDescriptionKey: FoundryConfig.errorReason(status: status, body: Data(), proto: .maiRealtime)])))
                    } else {
                        finish(.failure(error))
                    }
                case .success(let message):
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let raw): data = raw
                    @unknown default: data = Data()
                    }
                    if let event = FoundryConfig.parseRealtimeEvent(data) {
                        switch event {
                        case .sessionCreated:
                            send(FoundryConfig.realtimeSessionUpdate(model: model))
                        case .sessionUpdated:
                            let silence = [Float](repeating: 0, count: 16_000)
                            send(FoundryConfig.realtimeAudioAppend(silence))
                            send(FoundryConfig.realtimeAudioCommit)
                        case .bufferCommitted:
                            lock.lock(); committed = true; lock.unlock()
                            DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
                                finish(.success(()))
                            }
                        case .completed:
                            finish(.success(()))
                        case .failed(let reason):
                            finish(.failure(NSError(domain: "Sayso", code: 27, userInfo: [NSLocalizedDescriptionKey: reason])))
                        case .delta, .intermediate, .ignored:
                            break
                        }
                    }
                    lock.lock(); let done = outcome != nil; lock.unlock()
                    if !done { next() }
                }
            }
        }

        ws.resume()
        next()
        if sem.wait(timeout: .now() + 10) == .timedOut {
            lock.lock(); let wasCommitted = committed; lock.unlock()
            let reason = wasCommitted ? "Timed out after commit." : "Timed out connecting to \(FoundryConfig.realtimeURL(resource: resource).host ?? resource)."
            finish(wasCommitted ? .success(()) : .failure(NSError(domain: "Sayso", code: 28, userInfo: [NSLocalizedDescriptionKey: reason])))
        }
        lock.lock(); let finalResult = outcome!; lock.unlock()
        try finalResult.get()
    }
}

/// "Look up models": finds the resource with Azure Resource Graph (all subscriptions the CLI login can see), lists its
/// ARM speech-to-text deployments (e.g. Whisper, GPT-4o Transcribe), checks eligible built-in MAI-Transcribe models for
/// its region, and probes each candidate concurrently with one second of silence to confirm that this login can use it.
enum FoundryDiscovery {
    enum ModelSource: Equatable { case deployed, builtIn }
    struct Resource { let id: String, name: String, kind: String, location: String, subdomain: String }
    struct ModelStatus: Identifiable {
        let name: String
        let note: String
        let proto: FoundryProtocol
        let source: ModelSource
        let available: Bool
        let detail: String
        var id: String { "\(source)-\(name)" }
    }
    struct Report { let resource: Resource?; let models: [ModelStatus]; let warning: String?; let problem: String? }

    /// Runs the whole lookup off the main thread and reports on the main queue.
    static func lookUp(_ input: String, completion: @escaping (Report) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let report = run(input)
            DispatchQueue.main.async { completion(report) }
        }
    }

    /// Probes one custom deployment off the main thread and reports on the main queue.
    static func probeSingle(resource: String, deployment: String, proto: FoundryProtocol, completion: @escaping (ModelStatus) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let status = probeSingle(resource: resource, deployment: deployment, proto: proto)
            DispatchQueue.main.async { completion(status) }
        }
    }

    /// Synchronously probes a single deployment with one second of silence. Call off the main thread.
    static func probeSingle(resource input: String, deployment: String, proto: FoundryProtocol) -> ModelStatus {
        guard let sub = FoundryConfig.resourceName(from: input) else {
            return ModelStatus(name: deployment, note: proto.shortNote, proto: proto, source: .deployed, available: false,
                               detail: "Enter a valid Azure resource name or URL first.")
        }
        guard let dep = FoundryConfig.deploymentName(from: deployment) else {
            return ModelStatus(name: deployment, note: proto.shortNote, proto: proto, source: .deployed, available: false,
                               detail: "Invalid deployment name. Use 1–64 letters, digits, dots, underscores, or hyphens.")
        }
        do {
            try probe(subdomain: sub, model: dep, proto: proto)
            return ModelStatus(name: dep, note: proto.shortNote, proto: proto, source: .deployed, available: true, detail: "Available")
        } catch {
            return ModelStatus(name: dep, note: proto.shortNote, proto: proto, source: .deployed, available: false, detail: error.localizedDescription)
        }
    }

    private static func probe(subdomain: String, model: String, proto: FoundryProtocol) throws {
        let silence = [Float](repeating: 0, count: 16_000)
        switch proto {
        case .maiRealtime:
            try FoundryStreamingProbe.probe(resource: subdomain, model: model)
        case .speechFast, .openaiAudio:
            _ = try FoundryEngine.request(samples: silence, resource: subdomain, model: model, proto: proto)
        }
    }

    static func run(_ input: String) -> Report {
        guard let name = FoundryConfig.resourceName(from: input) else {
            return Report(resource: nil, models: [], warning: nil,
                          problem: "Enter a resource name or its URL, like https://my-resource.services.ai.azure.com.")
        }
        let resource: Resource
        do {
            guard let found = try find(name) else {
                return Report(resource: nil, models: [], warning: nil,
                              problem: "No Azure AI resource named \u{201C}\(name)\u{201D} in the subscriptions your Azure CLI login can see.")
            }
            resource = found
        } catch { return Report(resource: nil, models: [], warning: nil, problem: error.localizedDescription) }

        let kind = resource.kind.lowercased()
        let location = resource.location.lowercased()
        var problems: [String] = []
        if !FoundryConfig.kinds.contains(kind) {
            problems.append("It is a \(resource.kind) resource; Azure AI Foundry speech needs an AIServices, OpenAI, or SpeechServices resource.")
        }
        if resource.subdomain.isEmpty { problems.append("It has no custom subdomain, which Microsoft Entra sign-in requires.") }
        guard problems.isEmpty else { return Report(resource: resource, models: [], warning: nil, problem: problems.joined(separator: " ")) }

        let (deployments, warning) = listDeployments(resourceId: resource.id)

        struct Candidate {
            let name: String, note: String, proto: FoundryProtocol, source: ModelSource, skipDetail: String?
        }
        var candidates: [Candidate] = []
        var seen: Set<String> = []

        for d in deployments {
            let key = d.name.lowercased()
            guard seen.insert(key).inserted else { continue }
            let modelLabel = d.modelVersion.isEmpty ? d.modelName : "\(d.modelName) \(d.modelVersion)"
            let note = modelLabel.isEmpty ? d.proto.shortNote : "\(modelLabel) · \(d.proto.shortNote)"
            candidates.append(Candidate(name: d.name, note: note, proto: d.proto, source: .deployed, skipDetail: nil))
        }

        // Built-in MAI-Transcribe models live on AIServices and SpeechServices resources (not pure OpenAI resources).
        if kind != "openai" {
            for m in FoundryConfig.models {
                let key = m.name.lowercased()
                guard seen.insert(key).inserted else { continue }
                let proto = FoundryConfig.inferredProtocol(forModel: m.name)
                let allowed = FoundryConfig.regions(forModel: m.name)
                let skip = allowed.contains(location) ? nil
                    : "Not offered in \(resource.location) (available in \(allowed.sorted().joined(separator: ", ")))"
                candidates.append(Candidate(name: m.name, note: m.note, proto: proto, source: .builtIn, skipDetail: skip))
            }
        }

        var results = [ModelStatus?](repeating: nil, count: candidates.count)
        let lock = NSLock()
        let group = DispatchGroup()
        let probeQueue = DispatchQueue.global(qos: .userInitiated)

        for (index, c) in candidates.enumerated() {
            if let skip = c.skipDetail {
                results[index] = ModelStatus(name: c.name, note: c.note, proto: c.proto, source: c.source, available: false, detail: skip)
                continue
            }
            group.enter()
            probeQueue.async {
                let status: ModelStatus
                do {
                    try probe(subdomain: resource.subdomain, model: c.name, proto: c.proto)
                    status = ModelStatus(name: c.name, note: c.note, proto: c.proto, source: c.source, available: true, detail: "Available")
                } catch {
                    status = ModelStatus(name: c.name, note: c.note, proto: c.proto, source: c.source, available: false, detail: error.localizedDescription)
                }
                lock.lock(); results[index] = status; lock.unlock()
                group.leave()
            }
        }
        group.wait()

        let models = results.compactMap { $0 }
        let problem = models.contains { $0.available } ? nil
            : "No speech-to-text model answered for this resource. Deploy a model (such as whisper or gpt-4o-transcribe) or enter a custom deployment below."
        return Report(resource: resource, models: models, warning: warning, problem: problem)
    }

    /// Lists ARM deployments on a Cognitive Services resource (up to 5 pages). Non-fatal on 403 or ARM errors.
    static func listDeployments(resourceId: String) -> (deployments: [FoundryConfig.Deployment], warning: String?) {
        guard resourceId.hasPrefix("/") else { return ([], nil) }
        var all: [FoundryConfig.Deployment] = []
        var nextURL: URL? = URL(string: "https://management.azure.com\(resourceId)/deployments?api-version=2024-10-01")
        for _ in 0..<5 {
            guard let url = nextURL, AzureGate.allows(url) else { break }
            do {
                var req = URLRequest(url: url)   // AzureGate
                req.httpMethod = "GET"
                req.setValue("Bearer \(try AzureCLI.token(scope: AzureCLI.managementScope))", forHTTPHeaderField: "Authorization")
                let (status, data) = try AzureGate.send(req)
                if status == 403 {
                    return (all, "Could not list deployments on this resource (403). You can still use built-in MAI models or enter a custom deployment below.")
                }
                guard status == 200 else {
                    return (all, "Could not list deployments (\(FoundryConfig.errorReason(status: status, body: data))).")
                }
                let page = FoundryConfig.parseDeployments(data)
                all.append(contentsOf: page.deployments)
                nextURL = page.nextLink.flatMap { URL(string: $0) }
            } catch {
                return (all, "Could not list deployments: \(error.localizedDescription)")
            }
        }
        return (all, nil)
    }

    /// Azure Resource Graph query by account name or custom subdomain.
    static func find(_ name: String) throws -> Resource? {
        let query = """
        resources | where type =~ 'microsoft.cognitiveservices/accounts' and (name =~ '\(name)' or tostring(properties.customSubDomainName) =~ '\(name)') \
        | project id, name, kind, location, subdomain = tostring(properties.customSubDomainName) | take 1
        """
        var req = URLRequest(url: URL(string: "https://management.azure.com/providers/Microsoft.ResourceGraph/resources?api-version=2021-03-01")!)   // AzureGate
        req.httpMethod = "POST"
        req.setValue("Bearer \(try AzureCLI.token(scope: AzureCLI.managementScope))", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": query])
        let (status, data) = try AzureGate.send(req)
        guard status == 200 else { throw NSError(domain: "Sayso", code: 26, userInfo: [NSLocalizedDescriptionKey: "Resource lookup failed: \(FoundryConfig.errorReason(status: status, body: data))"]) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [[String: Any]], let row = rows.first else { return nil }
        return Resource(id: row["id"] as? String ?? "",
                        name: row["name"] as? String ?? name,
                        kind: row["kind"] as? String ?? "",
                        location: row["location"] as? String ?? "",
                        subdomain: (row["subdomain"] as? String ?? "").lowercased())
    }
}
