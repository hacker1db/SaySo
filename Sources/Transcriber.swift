import AVFoundation
import CryptoKit
import Foundation
import PhononCoreML

/// Local speech-to-text with Phonon-2 (Fermion Research) on the Neural Engine. Audio never leaves this Mac.
final class LocalTranscriber {
    static let modelURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Sayso/models/Phonon-2-CoreML", isDirectory: true)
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
            var observation: NSKeyValueObservation?
            let task = URLSession.shared.downloadTask(with: source) { temp, response, error in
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
    func preload(completion: ((Error?) -> Void)? = nil) {
        queue.async {
            let result = Result { try self.loadEngine() }
            if let completion = completion { DispatchQueue.main.async { completion(result.failure) } }
        }
    }

    /// Verifies every model file against its pinned sha256, then loads it. Runs on `queue` only.
    private func loadEngine() throws -> Transcriber {
        if let engine = engine { return engine }
        try LocalTranscriber.verifyInstall()
        // The 15 s encoder loads now; the 5, 10 and 35 s ones compile in the background, and the 15 s one serves until then.
        var options = Transcriber.Options(); options.backgroundLoad = true
        do { engine = try Transcriber(bundle: LocalTranscriber.modelURL, options: options) }
        catch {
            // A damaged compiled cache can make Core ML reject valid files: drop it and compile once more from the verified package.
            trace("Phonon-2 load failed, rebuilding compiled cache: %@", "\(error)")
            LocalTranscriber.removeCompiledModel()
            engine = try Transcriber(bundle: LocalTranscriber.modelURL, options: options)
        }
        return engine!
    }

    /// Hashes every installed file. Mismatches are deleted so `modelInstalled` turns false and the app offers the download again.
    /// A compiled model beside the package is never one SaySo wrote, so it is removed rather than trusted by path.
    static func verifyInstall() throws {
        try? FileManager.default.removeItem(at: modelURL.appendingPathComponent("Phonon-2.mlmodelc"))
        var bad: [String] = []
        for file in files {
            let url = modelURL.appendingPathComponent(file.path)
            guard FileManager.default.fileExists(atPath: url.path) else { bad.append(file.path); continue }
            if (try? sha256(of: url)) != file.sha256 { try? FileManager.default.removeItem(at: url); bad.append(file.path) }
        }
        // A replaced source file changes Phonon's cache key, so its old compiled entry is never reused; no cache cleanup needed.
        guard bad.isEmpty else {
            throw NSError(domain: "Sayso", code: 4, userInfo: [NSLocalizedDescriptionKey: "The Phonon-2 model is missing or damaged (\(bad.joined(separator: ", "))). Download it again."])
        }
    }

    /// Removes only this model's compiled entry in ~/Library/Caches/phonon-coreml/<key>/, so the next load compiles it again.
    /// Other revisions, and other apps' entries, are left alone.
    static func removeCompiledModel() {
        guard let data = try? Data(contentsOf: modelURL.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: caches.appendingPathComponent("phonon-coreml").appendingPathComponent(Transcriber.cacheKey(bundle: modelURL, manifest: manifest)))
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

/// Converts microphone buffers to the 16 kHz mono float audio Phonon-2 expects.
final class AudioCollector {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let converter: AVAudioConverter
    private let mono: AVAudioFormat
    private let lock = NSLock()
    private var samples: [Float] = []

    /// Uses only channel 0: with voice processing on, macOS delivers several channels and the cleaned voice is the first.
    init?(input: AVAudioFormat) {
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono, to: AudioCollector.format) else { return nil }
        self.mono = mono; self.converter = converter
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
        lock.lock(); samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength))); lock.unlock()
    }

    func take() -> [Float] { lock.lock(); defer { lock.unlock() }; return samples }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { return e }; return nil }
}
