import Foundation

/// Audio clean-up before speech-to-text, for 16 kHz mono float samples. Pure Swift (no AppKit or AVFoundation) so
/// `scripts/test.sh` checks it with synthetic audio.
///
/// - A DC-blocking high-pass filter removes offset and rumble below about 40 Hz.
/// - A frame-energy voice activity detector (30 ms frames, threshold adapted to the room's noise floor) finds speech.
/// - Silence before the first and after the last word is trimmed (keeping 210 ms either side), and a short click at the
///   very end (the stop key) is dropped. Pauses longer than 800 ms inside the speech are shortened to 300 ms.
/// - Chunks are cut in pauses, 12–30 s apart, so a word is never split and each chunk can be transcribed while you talk.
/// - Quiet microphones are raised toward −23 dBFS (speech RMS), by at most +18 dB and never above full scale.
enum AudioPrep {
    static let rate = 16_000
    static let frameSamples = 480                  // 30 ms
    static let frameSeconds = 0.03
    static let padFrames = 7                       // 210 ms kept around speech
    static let longPauseFrames = 27                // > 800 ms is a pause worth shortening…
    static let keptPauseFrames = 10                // …to 300 ms (150 ms after the last word, 150 ms before the next)
    static let minCutPauseFrames = 10              // a pause of at least 300 ms is a good place to cut
    static let absoluteFloor: Float = 0.004        // about −48 dBFS RMS: never speech
    static let minSpeechPeak: Float = 0.01         // loudest frame below this (−40 dBFS) is near silence, as LocalTranscriber
    static let targetDBFS: Float = -23, maxGainDB: Float = 18

    /// What to do to the audio. `enabled` turns on the high-pass filter and pause-aligned chunking; the others need it.
    struct Options: Equatable {
        var enabled = true
        var trimSilence = true
        var normalize = true
        static let off = Options(enabled: false, trimSilence: false, normalize: false)
    }

    // MARK: Filter

    /// One-pole DC blocker, y[n] = x[n] − x[n−1] + r·y[n−1]. With r = 0.985 the cutoff is about 38 Hz at 16 kHz: offset and
    /// handling rumble go, speech (from ~85 Hz) is untouched. Keeps its state between calls, so it can filter a live stream.
    struct HighPass {
        var r: Float = 0.985
        private var x1: Float = 0, y1: Float = 0
        init(r: Float = 0.985) { self.r = r }

        mutating func process(_ buffer: UnsafeMutableBufferPointer<Float>) {
            var x1 = self.x1, y1 = self.y1
            for i in buffer.indices {
                let x = buffer[i]
                let y = x - x1 + r * y1
                buffer[i] = y; x1 = x; y1 = y
            }
            self.x1 = x1; self.y1 = y1
        }

        mutating func process(_ samples: inout [Float]) { samples.withUnsafeMutableBufferPointer { process($0) } }
    }

    static func highPass(_ samples: [Float]) -> [Float] {
        var out = samples, filter = HighPass()
        filter.process(&out)
        return out
    }

    // MARK: Voice activity

    /// RMS of each complete 30 ms frame.
    static func frameEnergies(_ samples: ArraySlice<Float>) -> [Float] {
        let frames = samples.count / frameSamples
        var out = [Float](repeating: 0, count: frames)
        var i = samples.startIndex
        for f in 0..<frames {
            var sum: Float = 0
            for j in i..<(i + frameSamples) { sum += samples[j] * samples[j] }
            out[f] = (sum / Float(frameSamples)).squareRoot()
            i += frameSamples
        }
        return out
    }

    static func frameEnergies(_ samples: [Float]) -> [Float] { frameEnergies(samples[...]) }

    /// Whether the audio holds anything worth transcribing: a frame at −40 dBFS or louder and at least 150 ms of speech
    /// (a key click lasts one to three frames).
    static func hasSpeech(_ energies: [Float]) -> Bool {
        speechMask(energies).lazy.filter { $0 }.count >= 5
    }

    /// The level above which a frame counts as speech: 10 dB over the noise floor (the 10th-percentile frame), but never
    /// below −48 dBFS and never more than 22 dB under the loud end of the speech. Nil when nothing reaches −40 dBFS.
    static func speechThreshold(_ energies: [Float]) -> Float? {
        guard let peak = energies.max(), peak >= minSpeechPeak else { return nil }
        let sorted = energies.sorted()
        let noise = sorted[Int(Double(sorted.count - 1) * 0.1)]
        let loud = sorted[Int(Double(sorted.count - 1) * 0.95)]
        return max(absoluteFloor, min(noise * 3.2, max(loud, minSpeechPeak) * 0.08))
    }

    /// Speech (true) or not, per frame. Single-frame blips are ignored. `hangover` widens each speech run by that many frames
    /// on both sides, so word onsets and tails stay in.
    static func speechMask(_ energies: [Float], hangover: Int = 0) -> [Bool] {
        guard let threshold = speechThreshold(energies) else { return [Bool](repeating: false, count: energies.count) }
        var mask = energies.map { $0 > threshold }
        // Drop isolated single frames (a tick or pop is not a word).
        for i in mask.indices where mask[i] {
            let before = i > 0 && mask[i - 1], after = i + 1 < mask.count && mask[i + 1]
            if !before && !after { mask[i] = false }
        }
        guard hangover > 0 else { return mask }
        var wide = mask
        for i in mask.indices where mask[i] {
            for j in max(0, i - hangover)...min(mask.count - 1, i + hangover) { wide[j] = true }
        }
        return wide
    }

    // MARK: Trim and compact

    /// The part of the audio to keep: from 210 ms before the first speech frame to 210 ms after the last. A burst of 120 ms
    /// or less in the last half second, after at least 300 ms of quiet, is the stop key's click and is not counted as speech.
    /// Nil when there is no speech. Bounds are frame aligned except that the end may be `count`.
    static func trimRange(_ energies: [Float], count: Int) -> Range<Int>? {
        let mask = speechMask(energies)
        guard let first = mask.firstIndex(of: true), var last = mask.lastIndex(of: true) else { return nil }
        var runStart = last
        while runStart > 0 && mask[runStart - 1] { runStart -= 1 }
        if last - runStart + 1 <= 4, energies.count - 1 - last <= 17,
           let previous = mask[..<runStart].lastIndex(of: true), runStart - previous - 1 >= 10 {
            last = previous
        }
        let lower = max(0, first - padFrames) * frameSamples
        let upper = min(count, (last + 1 + padFrames) * frameSamples)
        return lower < upper ? lower..<upper : nil
    }

    /// Shortens every pause longer than 800 ms between speech frames to 300 ms. `mask` covers `samples` frame by frame from
    /// its first sample; samples after the last complete frame are kept as they are.
    static func compact(_ samples: ArraySlice<Float>, mask: [Bool]) -> [Float] {
        var out: [Float] = []; out.reserveCapacity(samples.count)
        let base = samples.startIndex, frames = min(mask.count, samples.count / frameSamples)
        guard let firstSpeech = mask.firstIndex(of: true) else { return Array(samples) }
        var f = 0, copyFrom = 0   // frame index
        while f < frames {
            guard !mask[f], f > firstSpeech else { f += 1; continue }
            var end = f; while end < frames && !mask[end] { end += 1 }
            if end < frames, end - f > longPauseFrames {   // a pause with speech after it
                let half = keptPauseFrames / 2
                out.append(contentsOf: samples[(base + copyFrom * frameSamples)..<(base + (f + half) * frameSamples)])
                copyFrom = end - half
            }
            f = end
        }
        out.append(contentsOf: samples[(base + copyFrom * frameSamples)...])
        return out
    }

    // MARK: Chunking

    /// Where to end the next chunk, as a sample offset into the pending audio whose frame energies are `energies`
    /// (frame aligned), or nil to wait for more audio. Cuts in the middle of the longest pause of 300 ms or more that starts
    /// between `minSeconds` and `maxSeconds`; once `maxSeconds` of audio is pending and there was no such pause, cuts at the
    /// quietest frame in that band. Silent audio is cut as soon as `minSeconds` is pending.
    static func planCut(_ energies: [Float], minSeconds: Double, maxSeconds: Double) -> Int? {
        let minFrames = Int(minSeconds / frameSeconds), maxFrames = Int(maxSeconds / frameSeconds)
        guard energies.count >= minFrames, minFrames < maxFrames else { return nil }
        guard speechThreshold(energies) != nil else { return min(energies.count, maxFrames) * frameSamples }
        let mask = speechMask(energies)
        let end = min(energies.count, maxFrames)
        var best: (length: Int, mid: Int)?
        var f = minFrames
        while f < end {
            guard !mask[f] else { f += 1; continue }
            var start = f; while start > 0 && !mask[start - 1] { start -= 1 }   // the pause may begin before the band
            var stop = f; while stop < energies.count && !mask[stop] { stop += 1 }
            let length = stop - start
            if length >= minCutPauseFrames {
                let mid = min(max((start + stop) / 2, minFrames), end)
                if best == nil || length > best!.length { best = (length, mid) }
            }
            f = stop
        }
        if let best = best { return best.mid * frameSamples }
        guard energies.count >= maxFrames else { return nil }
        let quietest = (minFrames..<maxFrames).min { energies[$0] < energies[$1] } ?? maxFrames
        return max(quietest, 1) * frameSamples
    }

    /// Whether the last `frames` frames are all quiet: the speaker is pausing right now.
    static func endsInPause(_ energies: [Float], frames: Int = minCutPauseFrames) -> Bool {
        guard energies.count >= frames else { return false }
        return !speechMask(energies).suffix(frames).contains(true)
    }

    // MARK: Level

    /// Linear gain that brings the speech frames' RMS to −23 dBFS: never a cut, at most +18 dB, and never enough to push the
    /// loudest sample past 0.98.
    static func normalizationGain(_ samples: ArraySlice<Float>, energies: [Float]) -> Float {
        let mask = speechMask(energies)
        var sum: Float = 0, n = 0
        for (e, speech) in zip(energies, mask) where speech { sum += e * e; n += 1 }
        guard n > 0 else { return 1 }
        let rms = (sum / Float(n)).squareRoot()
        let db = min(max(targetDBFS - 20 * log10(max(rms, 1e-9)), 0), maxGainDB)
        var gain = pow(10, db / 20)
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0 { gain = min(gain, max(1, 0.98 / peak)) }
        return gain
    }

    static func normalize(_ samples: [Float]) -> [Float] {
        let gain = normalizationGain(samples[...], energies: frameEnergies(samples))
        return gain == 1 ? samples : samples.map { $0 * gain }
    }

    // MARK: All together

    /// Prepares one chunk for the model: trim and compact silence, then level. Nil when the chunk holds no speech.
    /// `energies` may be passed when the caller already has them (from `AudioCollector`); they must start at the chunk's start.
    static func prepare(_ samples: ArraySlice<Float>, energies known: [Float]? = nil, options: Options) -> [Float]? {
        let energies = known ?? frameEnergies(samples)
        guard hasSpeech(energies) else { return nil }
        var out: [Float]
        var outEnergies: [Float]?
        if options.trimSilence, let range = trimRange(energies, count: samples.count) {
            let f0 = range.lowerBound / frameSamples, f1 = min(energies.count, (range.upperBound + frameSamples - 1) / frameSamples)
            let part = samples[(samples.startIndex + range.lowerBound)..<(samples.startIndex + range.upperBound)]
            let mask = speechMask(energies, hangover: 2)
            out = compact(part, mask: Array(mask[f0..<max(f0, f1)]))
        } else {
            out = Array(samples); outEnergies = energies
        }
        if options.normalize {
            let gain = normalizationGain(out[...], energies: outEnergies ?? frameEnergies(out))
            if gain != 1 { for i in out.indices { out[i] *= gain } }
        }
        return out
    }
}
