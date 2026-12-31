import AVFoundation
import Foundation

/// Converts microphone buffers to the 16 kHz mono float audio Phonon-2 expects. With `highPass`, the audio also goes through
/// `AudioPrep.HighPass` as it arrives. Either way the collector keeps the energy of every 30 ms frame (see `AudioPrep`), so
/// sessions can find pauses and speech without scanning the audio again.
final class AudioCollector {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let converter: AVAudioConverter
    private let mono: AVAudioFormat
    private var outScratch: AVAudioPCMBuffer?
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
        // Pre-reserve for typical dictations (median 7.7 s) so live capture avoids repeated reallocations.
        samples.reserveCapacity(16_000 * 10)
        frameEnergies.reserveCapacity(340)
    }

    func append(_ input: AVAudioPCMBuffer) {
        guard let source = input.floatChannelData?[0], input.frameLength > 0 else { return }
        // Allocate a fresh input buffer per callback: AVAudioConverter may keep reading a previously supplied input buffer
        // across convert() calls until it requests more data, so reusing/overwriting the input buffer corrupts resampled audio.
        guard let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: input.frameLength) else { return }
        buffer.frameLength = input.frameLength
        buffer.floatChannelData![0].update(from: source, count: Int(input.frameLength))

        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 32
        let out: AVAudioPCMBuffer
        if let existing = outScratch, existing.frameCapacity >= capacity {
            out = existing
        } else {
            guard let created = AVAudioPCMBuffer(pcmFormat: AudioCollector.format, frameCapacity: capacity) else { return }
            outScratch = created
            out = created
        }
        out.frameLength = 0
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        guard error == nil, let data = out.floatChannelData?[0], out.frameLength > 0 else { return }
        store(UnsafeMutableBufferPointer(start: data, count: Int(out.frameLength)))
    }

    private func store(_ more: UnsafeMutableBufferPointer<Float>) {
        lock.lock(); defer { lock.unlock() }
        filter?.process(more)
        samples.append(contentsOf: more)
        let size = AudioPrep.frameSamples
        var frame = energyBase + frameEnergies.count
        let total = base + samples.count
        guard (frame + 1) * size <= total else { return }
        samples.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            while (frame + 1) * size <= total {
                let lo = frame * size - base
                frameEnergies.append(AudioPrep.rms(UnsafeBufferPointer(start: ptr + lo, count: size)))
                frame += 1
            }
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
    func append(samples more: ArraySlice<Float>) {
        var copy = Array(more)
        copy.withUnsafeMutableBufferPointer { store($0) }
    }
}
