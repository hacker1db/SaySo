import AVFoundation
import CryptoKit
import Foundation
import PhononCoreML

/// Turns one chunk of 16 kHz mono samples into text. Completion runs on the main queue. `DictationStream` talks only to this,
/// so the engine (Phonon-2 on this Mac, or a cloud service) can change without touching chunking, cleanup or the draft.
protocol SpeechEngine: AnyObject {
    func transcribe(_ samples: [Float], completion: @escaping (Result<String, Error>) -> Void)
}

/// Local speech-to-text with Phonon-2 (Fermion Research) on the Neural Engine. Audio never leaves this Mac.
final class LocalTranscriber: SpeechEngine {
    static let modelURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(AppInfo.supportURL.lastPathComponent)/models/Phonon-2-CoreML", isDirectory: true)
    static var modelInstalled: Bool { files.allSatisfy { FileManager.default.fileExists(atPath: modelURL.appendingPathComponent($0.path).path) } }

    /// The runtime files of huggingface.co/FermionResearch/Phonon-2-CoreML at a pinned commit, with sha256 from its SHA256SUMS.
    static let revision = "48af304c8db8bcc25307c206c199612f48479954"
    static let files: [(path: String, sha256: String)] = [
        ("manifest.json", "ab3fb5dfd3fc07b1d8a24379d04418f458d0443ba6359d3a5ab2f098a7d64089"),
        ("decoder.bin", "36fa7202dda85c603af60d930ab88d7e9f0d2a619490aff46f5384db924cfa70"),
        ("NOTICE", "b468a23a1ce2c5181ea4050432bb68713a6468ce2e452927228d24f3d56226be"),
        ("LICENSE-WEIGHTS-CC-BY-4.0.txt", "9ba9550ad48438d0836ddab3da480b3b69ffa0aac7b7878b5a0039e7ab429411"),
        ("Phonon-2.mlpackage/Manifest.json", "6ebc9309aea0e16bda9c7558521fef6307fac0afba9a5b4959fea45ed7cd0429"),
        ("Phonon-2.mlpackage/Data/com.apple.CoreML/model.mlmodel", "4f6790ec94fe4429b10397c013563d0a51119953ff6d3da466bbcb23a25dee2a"),
        ("Phonon-2.mlpackage/Data/com.apple.CoreML/weights/weight.bin", "93aa991318a00ed492fdbb724e7bca4e6a69c6cf671ab4f14a14ef6101e7648b"),
    ]

    private let queue = DispatchQueue(label: "sayso.phonon", qos: .userInitiated)
    private var engine: Transcriber?

    /// Downloads Phonon-2 Core ML (~330 MB) from Hugging Face into Application Support, verifying each file's sha256.
    static func downloadModels(progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        let pending = files.filter { !FileManager.default.fileExists(atPath: modelURL.appendingPathComponent($0.path).path) }
        func next(_ i: Int) {
            guard i < pending.count else { DispatchQueue.main.async { completion(nil) }; return }
            let file = pending[i], destination = modelURL.appendingPathComponent(file.path)
            let source = URL(string: "https://huggingface.co/FermionResearch/Phonon-2-CoreML/resolve/\(revision)/\(file.path)")!
            guard DownloadGate.allows(source) else { DispatchQueue.main.async { completion(NSError(domain: "Sayso", code: 8, userInfo: [NSLocalizedDescriptionKey: "Blocked a download outside huggingface.co."])) }; return }
            var observation: NSKeyValueObservation?
            let task = DownloadGate.session.downloadTask(with: source) { temp, response, error in
                observation?.invalidate()
                if let error = error { DispatchQueue.main.async { completion(error) }; return }
                guard let temp = temp, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    DispatchQueue.main.async { completion(NSError(domain: "Sayso", code: 2, userInfo: [NSLocalizedDescriptionKey: "Model download failed."])) }; return
                }
                do {
                    guard try sha256(of: temp) == file.sha256 else {
                        try? FileManager.default.removeItem(at: temp)
                        throw NSError(domain: "Sayso", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(file.path) failed its checksum; nothing was installed."])
                    }
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: temp, to: destination)
                } catch { DispatchQueue.main.async { completion(error) }; return }
                next(i + 1)
            }
            observation = task.progress.observe(\.fractionCompleted) { p, _ in
                // weight.bin is ~95% of the bytes, so weigh progress by size rather than file count.
                let done = pending[..<i].reduce(0.0) { $0 + weight($1.path) }, total = pending.reduce(0.0) { $0 + weight($1.path) }
                DispatchQueue.main.async { progress((done + weight(file.path) * p.fractionCompleted) / total) }
            }
            task.resume()
        }
        next(0)
    }

    private static func weight(_ path: String) -> Double { path.hasSuffix("weight.bin") ? 329 : path.hasSuffix("decoder.bin") ? 13 : path.hasSuffix(".mlmodel") ? 2.5 : 0.05 }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Loads the model in the background so the first dictation is not delayed. The first run on a Mac compiles it for the
    /// Neural Engine (a minute or two per encoder size). `completion` runs on the main queue: nil once it can transcribe,
    /// or the reason it cannot (files that failed their checksum are deleted, so the download is offered again).
    func preload(progress: ((String) -> Void)? = nil, completion: ((Error?) -> Void)? = nil) {
        queue.async {
            let result = Result { try self.loadEngine(progress: progress) }
            if let completion = completion { DispatchQueue.main.async { completion(result.failure) } }
        }
    }

    /// Verifies every model file against its pinned sha256, then loads it. Runs on `queue` only.
    private func loadEngine(progress: ((String) -> Void)? = nil) throws -> Transcriber {
        if let engine = engine { return engine }
        let loadStart = uptimeMs()
        progress.map { p in DispatchQueue.main.async { p("Checking Phonon-2 model files…") } }
        try LocalTranscriber.verifyAndSign(progress: progress.map { p in { text in DispatchQueue.main.async { p(text) } } })
        let verifiedAt = uptimeMs()
        trace("phonon: verify + signature %.0f ms", verifiedAt - loadStart)
        // The 15 s and 35 s encoders load before SaySo reports Ready: dictation chunks are up to 35 s, so neither path can stall
        // on a first-use Neural Engine compile. The 5 and 10 s encoders compile in the background; the 15 s one serves until then.
        var options = Transcriber.Options(); options.backgroundLoad = true; options.eagerFunctions = [15, 35]
        if let progress = progress {
            options.progress = { phase, _ in
                let text: String? = phase == "compiling" ? "Preparing Phonon-2 for this Mac (once, a few minutes)…"
                    : phase.hasPrefix("loading") && phase.hasSuffix("15s") ? "Preparing Phonon-2 · step 1 of 2…"
                    : phase.hasPrefix("loading") && phase.hasSuffix("35s") ? "Preparing Phonon-2 · step 2 of 2…" : nil
                if let text = text { DispatchQueue.main.async { progress(text) } }
            }
        }
        do { engine = try Transcriber(bundle: LocalTranscriber.modelURL, options: options) }
        catch {
            // A damaged compiled model can make Core ML reject valid files: drop it and compile once more from the verified package.
            trace("Phonon-2 load failed, rebuilding compiled model: %@", "\(error)")
            ModelCache.remove()
            try ModelCache.ensureSigned()
            engine = try Transcriber(bundle: LocalTranscriber.modelURL, options: options)
        }
        let loadedAt = uptimeMs()
        trace("phonon: model load %.0f ms · total %.0f ms", loadedAt - verifiedAt, loadedAt - loadStart)
        return engine!
    }

    /// Checks the package hashes and the compiled model's signature at the same time (each reads ~330 MB), then compiles only
    /// if the signature did not match. Same guarantees as running them one after the other: nothing is compiled or loaded
    /// unless `verifyInstall()` passed, and a compiled copy is used only if its HMAC matches.
    static func verifyAndSign(progress: ((String) -> Void)? = nil) throws {
        let group = DispatchGroup()
        var verifyError: Error?
        var signature: Result<Bool, Error> = .success(false)
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            do { try verifyInstall() } catch { verifyError = error }
        }
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            signature = Result { try ModelCache.hasValidSignature() }
        }
        group.wait()
        if let verifyError = verifyError { throw verifyError }
        if case .success(true) = signature { return }
        try ModelCache.compileAndSign(progress: progress)
    }

    /// Hashes every installed file. Mismatches are deleted so `modelInstalled` turns false and the app offers the download again.
    /// The compiled model beside the package is checked separately, by its signature (see `ModelCache`).
    static func verifyInstall() throws {
        var bad: [String] = []
        for file in files {
            let url = modelURL.appendingPathComponent(file.path)
            guard FileManager.default.fileExists(atPath: url.path) else { bad.append(file.path); continue }
            if (try? sha256(of: url)) != file.sha256 { try? FileManager.default.removeItem(at: url); bad.append(file.path) }
        }
        guard bad.isEmpty else {
            ModelCache.remove()
            throw NSError(domain: "Sayso", code: 4, userInfo: [NSLocalizedDescriptionKey: "The Phonon-2 model is missing or damaged (\(bad.joined(separator: ", "))). Download it again."])
        }
    }

    /// Never blocks quitting: a first-run compile can take minutes, and the process exit frees the model anyway.
    func shutdown() { queue.async { self.engine = nil } }

    /// Loudest 30 ms window, as RMS. Near-silent clips are skipped instead of transcribed.
    static func peakLevel(_ samples: [Float]) -> Float {
        var peak: Float = 0, i = 0
        while i < samples.count {
            let end = min(i + 480, samples.count)
            var sum: Float = 0
            for j in i..<end { sum += samples[j] * samples[j] }
            peak = max(peak, (sum / Float(end - i)).squareRoot()); i = end
        }
        return peak
    }

    /// `samples` are 16 kHz mono floats. Calls back on the main queue.
    func transcribe(_ samples: [Float], completion: @escaping (Result<String, Error>) -> Void) {
        let peak = LocalTranscriber.peakLevel(samples)
        trace("peak level %.4f", peak)
        guard peak >= 0.01 else { DispatchQueue.main.async { completion(.success("")) }; return }
        queue.async {
            let result: Result<String, Error>
            result = Result { try self.loadEngine().transcribe(samples).text.trimmingCharacters(in: .whitespacesAndNewlines) }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

/// Converts microphone buffers to the 16 kHz mono float audio Phonon-2 expects. With `highPass`, the audio also goes through
/// `AudioPrep.HighPass` as it arrives. Either way the collector keeps the energy of every 30 ms frame (see `AudioPrep`), so
/// sessions can find pauses and speech without scanning the audio again.
final class AudioCollector {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let converter: AVAudioConverter
    private let mono: AVAudioFormat
    private let lock = NSLock()
    private var samples: [Float] = []
    private var base = 0   // absolute index of samples[0]; audio before it was transcribed and dropped
    private var filter: AudioPrep.HighPass?
    private var frameEnergies: [Float] = []
    private var energyBase = 0   // absolute frame index of frameEnergies[0]

    /// Uses only channel 0: with voice processing on, macOS delivers several channels and the cleaned voice is the first.
    init?(input: AVAudioFormat, highPass: Bool = false) {
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono, to: AudioCollector.format) else { return nil }
        self.mono = mono; self.converter = converter
        filter = highPass ? AudioPrep.HighPass() : nil
    }

    func append(_ input: AVAudioPCMBuffer) {
        guard let source = input.floatChannelData?[0],
              let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: input.frameLength) else { return }
        buffer.frameLength = input.frameLength
        buffer.floatChannelData![0].update(from: source, count: Int(input.frameLength))
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: AudioCollector.format, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        guard error == nil, let data = out.floatChannelData?[0] else { return }
        store(Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength))))
    }

    private func store(_ more: [Float]) {
        lock.lock(); defer { lock.unlock() }
        var more = more
        filter?.process(&more)
        samples.append(contentsOf: more)
        let size = AudioPrep.frameSamples
        var frame = energyBase + frameEnergies.count
        while (frame + 1) * size <= base + samples.count {
            let lo = frame * size - base
            var sum: Float = 0
            for i in lo..<(lo + size) { sum += samples[i] * samples[i] }
            frameEnergies.append((sum / Float(size)).squareRoot())
            frame += 1
        }
    }

    /// Total samples recorded since the start, including ones already dropped.
    var count: Int { lock.lock(); defer { lock.unlock() }; return base + samples.count }
    /// Samples by absolute index. Only ranges at or after the last `discard(before:)` are still held.
    func slice(_ range: Range<Int>) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return Array(samples[(range.lowerBound - base)..<(range.upperBound - base)])
    }
    /// RMS of the complete 30 ms frames inside `range` (absolute sample indices; frame aligned at the start). Only frames at
    /// or after the last `discard(before:)` are still held.
    func energies(_ range: Range<Int>) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let size = AudioPrep.frameSamples
        let lo = max(range.lowerBound / size, energyBase), hi = min(range.upperBound / size, energyBase + frameEnergies.count)
        return lo < hi ? Array(frameEnergies[(lo - energyBase)..<(hi - energyBase)]) : []
    }
    /// Drops audio that has already been handed to the model, so memory stays flat however long the dictation runs.
    func discard(before index: Int) {
        lock.lock(); defer { lock.unlock() }
        let n = min(max(0, index - base), samples.count)
        samples.removeFirst(n); base += n
        let size = AudioPrep.frameSamples
        let drop = min(frameEnergies.count, max(0, base / size - energyBase))
        frameEnergies.removeFirst(drop); energyBase += drop
        // Frames are only measured from audio still held: skip a frame cut in half by the discard.
        if frameEnergies.isEmpty { energyBase = max(energyBase, (base + size - 1) / size) }
    }
    /// Test hook: appends samples that are already 16 kHz mono.
    func append(samples more: ArraySlice<Float>) { store(Array(more)) }
}

/// The only network access SaySo makes: the model download, started by an explicit click. The session refuses any request or
/// redirect outside huggingface.co and its CDN (*.hf.co), keeps no cookies or cache, and is never used for anything else.
final class DownloadGate: NSObject, URLSessionTaskDelegate {
    static let allowedHosts = ["huggingface.co"], allowedSuffixes = [".hf.co", ".huggingface.co"]
    static func allows(_ url: URL?) -> Bool {
        guard let url = url, url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return allowedHosts.contains(host) || allowedSuffixes.contains { host.hasSuffix($0) }
    }
    static let session: URLSession = {   // DownloadGate session
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCache = nil; config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: DownloadGate(), delegateQueue: nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard DownloadGate.allows(request.url) else { trace("blocked redirect to %@", request.url?.host ?? "?"); task.cancel(); completionHandler(nil); return }
        completionHandler(request)
    }
}

/// The transcript of a dictation in progress, saved after every chunk so a crash, force quit or restart cannot lose a long
/// session. It lives in ~/Library/Application Support/Sayso/unfinished-dictation.txt (owner-only), and is deleted as soon as
/// the transcript reaches the clipboard or the dictation is cancelled. On the next launch SaySo offers to recover it.
enum Draft {
    static var url: URL {
        AppInfo.supportURL.appendingPathComponent("unfinished-dictation.txt")
    }
    static func save(_ text: String) {
        guard !text.isEmpty else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func load() -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }
    static func clear() { try? FileManager.default.removeItem(at: url) }
}

/// Per-chunk cleanup. `prepare` (Off: unchanged, Tidy/Clarify: tidied and, optionally, spoken corrections applied) and `finish`
/// (custom words) are instant, so every chunk is usable at once. `refine` (Clarify only) is slow and best-effort: it takes the
/// prepared text and returns the final text (custom words included), and the stream swaps it in when it arrives in time.
struct Cleaner {
    let prepare: (String) -> String
    let finish: (String) -> String
    let refine: ((String, @escaping (String?) -> Void) -> Void)?
    /// Joins the finished chunks (Tidy and Clarify fix capitals at chunk boundaries; Off pastes them as heard).
    var join: ([String]) -> String = { $0.filter { !$0.isEmpty }.joined(separator: " ") }
    /// How long after you stop the session waits for `refine` before pasting.
    var refineWait: Double = 0
    /// Called when recording stops, so `refine` knows its deadline.
    var stopped: () -> Void = {}

    static let none = Cleaner(prepare: { $0 }, finish: { $0 }, refine: nil)

    static func make(mode: CleanupMode, customWords: String, fixCorrections: Bool = true, clarifyWait: Double = 2) -> Cleaner {
        let custom: (String) -> String = { TextCleanup.applyCustomWords($0, rules: customWords) }
        let tidy: (String) -> String = fixCorrections ? { TextCleanup.corrections(TextCleanup.tidy($0)) } : TextCleanup.tidy
        switch mode {
        case .off: return Cleaner(prepare: { $0 }, finish: custom, refine: nil)
        case .tidy: return Cleaner(prepare: tidy, finish: custom, refine: nil, join: TextCleanup.join)
        case .clarify:
            let job = ClarifyJob(customWords: customWords)
            Clarifier.prewarm(job)
            // Custom words go in before the rewrite, so the model sees "SaySo" rather than "say so", and again after it in case
            // the model undid one, unless a rule would expand a second time ("deck => deck slides").
            let after: (String) -> String = TextCleanup.customWordsIdempotent(customWords) ? custom : { $0 }
            return Cleaner(prepare: tidy, finish: custom, refine: { base, done in
                Clarifier.clarify(custom(base), job: job) { better in done(better.map(after)) }
            }, join: TextCleanup.join, refineWait: clarifyWait, stopped: { job.stop(wait: clarifyWait) })
        }
    }
}

/// One dictation recording from start to final cleaned transcript. All methods run on the main thread.
protocol DictationSession: AnyObject {
    var onProgress: ((Int) -> Void)? { get set }
    func start()
    func finish(_ completion: @escaping (String, Error?) -> Void)
    func cancel()
}

/// Transcribes a dictation while it is still being recorded. With audio preparation on (`AudioPrep.Options.enabled`), every half
/// second the pending audio is checked for a pause 12–30 s after the last cut; each finished chunk has its silence trimmed and
/// its level evened out (see `AudioPrep`) and is transcribed in the background. Without it, every two seconds audio beyond 35 s
/// past the last cut is split with Phonon's own long-audio rule (cuts in the longest quiet run 25–35 s after the previous cut).
/// Stopping then only transcribes the tail, so the wait after you stop stays about the same for a 20-second note and a
/// 10-minute one. All methods run on the main thread.
final class DictationStream: DictationSession {
    private let transcriber: SpeechEngine
    private let collector: AudioCollector
    private let cleaner: Cleaner
    private let prep: AudioPrep.Options
    static let minChunkSeconds = 12.0, maxChunkSeconds = 30.0
    private var refining: Set<Int> = []     // chunks Clarify is still rewriting
    private var refineCutoff = false        // set `cleaner.refineWait` after stop: from then on, unrefined chunks keep their Tidy text
    private var committed = 0               // samples already handed to the model (frame aligned while recording)
    private var submitted = 0, received = 0
    private var texts: [Int: String] = [:]
    private var firstError: Error?
    private var timer: Timer?
    private var done: ((String, Error?) -> Void)?
    /// Called on the main queue after each chunk with the number of words captured so far.
    var onProgress: ((Int) -> Void)?
    private var cancelled = false
    private static let rate = 16_000, tickSeconds = 2.0

    /// Each chunk is cleaned the moment its transcript arrives (see `Cleaner`). Clarify refinements may still be running when you
    /// stop; the stream waits at most `cleaner.refineWait` for them, so the wait after stopping stays short and predictable.
    init(transcriber: SpeechEngine, collector: AudioCollector, cleaner: Cleaner = .none, prep: AudioPrep.Options = .off) {
        self.transcriber = transcriber; self.collector = collector; self.cleaner = cleaner; self.prep = prep
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: prep.enabled ? 0.5 : Self.tickSeconds, repeats: true) { [weak self] _ in self?.cutFinishedChunks() }
    }

    /// Where the next chunk ends (samples after `committed`), or nil while no pause has come up yet.
    private func nextCut() -> Int? {
        AudioPrep.planCut(collector.energies(committed..<collector.count), minSeconds: Self.minChunkSeconds, maxSeconds: Self.maxChunkSeconds)
    }

    /// Hands `length` samples after `committed` to the model and drops them from the collector.
    private func take(_ length: Int) {
        let end = committed + length
        let chunk = collector.slice(committed..<end), energies = collector.energies(committed..<end)
        committed = end; collector.discard(before: committed)
        submitPrepared(chunk[...], energies: energies)
    }

    private func submitPrepared(_ chunk: ArraySlice<Float>, energies: [Float]?) {
        guard let audio = AudioPrep.prepare(chunk, energies: energies, options: prep) else {
            trace("dictation stream: skipped %.1f s without speech", Double(chunk.count) / Double(Self.rate)); return
        }
        trace("dictation stream: chunk %.1f s -> %.1f s", Double(chunk.count) / Double(Self.rate), Double(audio.count) / Double(Self.rate))
        submit(audio[...])
    }

    /// Chunks that are final. Prepared audio: every pause-aligned chunk so far. Otherwise every Segmenter window except the
    /// last, once more than 35 s is pending.
    private func cutFinishedChunks() {
        if prep.enabled {
            while let cut = nextCut() { take(cut) }
            return
        }
        let n = collector.count
        guard n - committed > Int(Segmenter.singleShotMaxS) * Self.rate else { return }
        let pending = collector.slice(committed..<n)
        let windows = Segmenter.plan(pending)
        for w in windows.dropLast() { submit(pending[w.0..<w.1]) }
        committed += windows.last!.0
        collector.discard(before: committed)
    }

    private func submit(_ chunk: ArraySlice<Float>) {
        let index = submitted; submitted += 1
        // Strong capture on purpose: the stream stays alive until every chunk it sent has come back, even if its owner lets go.
        transcriber.transcribe(Array(chunk)) { result in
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
                self.received += 1
                self.checkpoint()
                self.deliverIfDone()
                return
            case .success: break
            case .failure(let error): if self.firstError == nil { self.firstError = error }
            }
            self.received += 1
            self.deliverIfDone()
        }
    }

    private var joined: String { cleaner.join((0..<submitted).compactMap { texts[$0] }) }

    /// Saves the transcript so far (see `Draft`) and reports progress, so a crash mid-dictation loses at most one chunk.
    private func checkpoint() {
        let text = joined
        Draft.save(text)
        onProgress?(text.split(whereSeparator: { $0.isWhitespace }).count)
    }

    /// Stops cutting, transcribes what is left, and calls back on the main queue with the joined transcript. If a chunk failed,
    /// the error comes with every chunk that did succeed, so nothing already transcribed is thrown away.
    func finish(_ completion: @escaping (String, Error?) -> Void) {
        timer?.invalidate(); timer = nil
        let n = collector.count
        trace("dictation stream: %d samples, %d chunks already sent", n, submitted)
        if n >= 8_000 && prep.enabled {
            while n - committed > Int(Self.maxChunkSeconds) * Self.rate, let cut = nextCut() { take(cut) }
            if n > committed { submitPrepared(collector.slice(committed..<n)[...], energies: nil) }
        } else if n >= 8_000 {
            let tail = collector.slice(committed..<n)
            if !tail.isEmpty { for w in Segmenter.plan(tail) { submit(tail[w.0..<w.1]) } }
        }
        committed = n; collector.discard(before: n); done = completion
        cleaner.stopped()
        if cleaner.refine != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + cleaner.refineWait) {
                guard !self.cancelled else { return }
                self.refineCutoff = true
                if !self.refining.isEmpty { trace("clarify: %d chunks kept their Tidy text", self.refining.count) }
                self.refining.removeAll(); self.deliverIfDone()
            }
        }
        deliverIfDone()
    }

    private func deliverIfDone() {
        // Transcription must be complete; Clarify rewrites are waited for only until the cutoff.
        guard let done = done, received == submitted, refining.isEmpty || refineCutoff else { return }
        self.done = nil
        done(joined, firstError)
    }

    func cancel() { cancelled = true; timer?.invalidate(); timer = nil; done = nil }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { return e }; return nil }
}
