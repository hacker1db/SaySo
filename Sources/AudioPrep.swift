import CSaysoCore
import Foundation

/// Audio clean-up before speech-to-text, for 16 kHz mono float samples.
/// Backed by the pure-Rust core (`core/src/audio_prep.rs`) via C FFI without extra audio copies.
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

    /// One-pole DC blocker backed by `SaysoHighPass` (stack-allocated value struct, zero heap allocation).
    struct HighPass {
        private var state: SaysoHighPass
        var r: Float {
            get { state.r }
            set { state.r = newValue }
        }
        init(r: Float = 0.985) { state = SaysoHighPass(r: r, x1: 0, y1: 0) }

        mutating func process(_ buffer: UnsafeMutableBufferPointer<Float>) {
            guard buffer.count > 0 else { return }
            let rc = sayso_audio_high_pass_process(&state, buffer.baseAddress, buffer.count)
            RustCore.ok(rc, "sayso_audio_high_pass_process")
        }

        mutating func process(_ samples: inout [Float]) {
            samples.withUnsafeMutableBufferPointer { process($0) }
        }
    }

    static func highPass(_ samples: [Float]) -> [Float] {
        var out = samples, filter = HighPass()
        filter.process(&out)
        return out
    }

    // MARK: Voice activity

    /// RMS of each complete 30 ms frame. Writes directly into the returned Swift buffer (zero Rust allocation).
    static func frameEnergies(_ samples: ArraySlice<Float>) -> [Float] {
        let frames = samples.count / frameSamples
        guard frames > 0 else { return [] }
        return Array<Float>(unsafeUninitializedCapacity: frames) { dst, initialized in
            var written = 0
            let rc = samples.withUnsafeBufferPointer { src in
                sayso_audio_frame_energies(src.baseAddress, src.count, dst.baseAddress, frames, &written)
            }
            initialized = RustCore.ok(rc, "sayso_audio_frame_energies") ? written : 0
        }
    }

    static func frameEnergies(_ samples: [Float]) -> [Float] { frameEnergies(samples[...]) }

    /// RMS of a contiguous float buffer (8-way vectorized in Rust).
    static func rms(_ buffer: UnsafeBufferPointer<Float>) -> Float {
        guard buffer.count > 0 else { return 0 }
        var out: Float = 0
        let rc = sayso_audio_rms(buffer.baseAddress, buffer.count, &out)
        guard RustCore.ok(rc, "sayso_audio_rms") else { return 0 }
        return out
    }

    /// Loudest 30 ms window RMS (including any trailing partial frame).
    static func peakLevel(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var out: Float = 0
        let rc = samples.withUnsafeBufferPointer { src in
            sayso_audio_peak_level(src.baseAddress, src.count, &out)
        }
        guard RustCore.ok(rc, "sayso_audio_peak_level") else { return 0 }
        return out
    }

    /// Whether the audio holds anything worth transcribing: a frame at −40 dBFS or louder and at least 150 ms of speech.
    static func hasSpeech(_ energies: [Float]) -> Bool {
        var out = false
        let rc = energies.withUnsafeBufferPointer { src in
            sayso_audio_has_speech(src.baseAddress, src.count, &out)
        }
        guard RustCore.ok(rc, "sayso_audio_has_speech") else { return true }
        return out
    }

    /// Adaptive speech energy threshold, or nil when nothing reaches −40 dBFS.
    static func speechThreshold(_ energies: [Float]) -> Float? {
        var has = false, threshold: Float = 0
        let rc = energies.withUnsafeBufferPointer { src in
            sayso_audio_speech_threshold(src.baseAddress, src.count, &has, &threshold)
        }
        guard RustCore.ok(rc, "sayso_audio_speech_threshold") else { return nil }
        return has ? threshold : nil
    }

    /// Speech (true) or not, per frame.
    static func speechMask(_ energies: [Float], hangover: Int = 0) -> [Bool] {
        guard !energies.isEmpty else { return [] }
        var failed = false
        let bytes = Array<UInt8>(unsafeUninitializedCapacity: energies.count) { dst, initialized in
            let rc = energies.withUnsafeBufferPointer { src in
                sayso_audio_speech_mask(src.baseAddress, src.count, max(0, hangover), dst.baseAddress)
            }
            if RustCore.ok(rc, "sayso_audio_speech_mask") {
                initialized = energies.count
            } else {
                failed = true
                initialized = 0
            }
        }
        return failed ? [Bool](repeating: false, count: energies.count) : bytes.map { $0 != 0 }
    }

    // MARK: Trim and compact

    static func trimRange(_ energies: [Float], count: Int) -> Range<Int>? {
        var has = false, lower = 0, upper = 0
        let rc = energies.withUnsafeBufferPointer { src in
            sayso_audio_trim_range(src.baseAddress, src.count, max(0, count), &has, &lower, &upper)
        }
        guard RustCore.ok(rc, "sayso_audio_trim_range") else { return nil }
        return has ? lower..<upper : nil
    }

    static func compact(_ samples: ArraySlice<Float>, mask: [Bool]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let maskBytes = mask.map { UInt8($0 ? 1 : 0) }
        var failed = false
        let out = Array<Float>(unsafeUninitializedCapacity: samples.count) { dst, initialized in
            var written = 0
            let rc = samples.withUnsafeBufferPointer { src in
                maskBytes.withUnsafeBufferPointer { m in
                    sayso_audio_compact(src.baseAddress, src.count, m.baseAddress, m.count, dst.baseAddress, samples.count, &written)
                }
            }
            if RustCore.ok(rc, "sayso_audio_compact") {
                initialized = written
            } else {
                failed = true
                initialized = 0
            }
        }
        return failed ? Array(samples) : out
    }

    // MARK: Chunking

    static func planCut(_ energies: [Float], minSeconds: Double, maxSeconds: Double) -> Int? {
        var has = false, cut = 0
        let rc = energies.withUnsafeBufferPointer { src in
            sayso_audio_plan_cut(src.baseAddress, src.count, minSeconds, maxSeconds, &has, &cut)
        }
        guard RustCore.ok(rc, "sayso_audio_plan_cut") else { return nil }
        return has ? cut : nil
    }

    static func endsInPause(_ energies: [Float], frames: Int = minCutPauseFrames) -> Bool {
        var out = false
        let rc = energies.withUnsafeBufferPointer { src in
            sayso_audio_ends_in_pause(src.baseAddress, src.count, max(0, frames), &out)
        }
        guard RustCore.ok(rc, "sayso_audio_ends_in_pause") else { return false }
        return out
    }

    // MARK: Level

    static func normalizationGain(_ samples: ArraySlice<Float>, energies: [Float]) -> Float {
        var gain: Float = 1
        let rc = samples.withUnsafeBufferPointer { src in
            energies.withUnsafeBufferPointer { eng in
                sayso_audio_normalization_gain(src.baseAddress, src.count, eng.baseAddress, eng.count, &gain)
            }
        }
        guard RustCore.ok(rc, "sayso_audio_normalization_gain") else { return 1 }
        return gain
    }

    static func normalize(_ samples: [Float]) -> [Float] {
        var out = samples
        let rc = out.withUnsafeMutableBufferPointer { buf in
            sayso_audio_normalize_in_place(buf.baseAddress, buf.count)
        }
        guard RustCore.ok(rc, "sayso_audio_normalize_in_place") else { return samples }
        return out
    }

    // MARK: All together

    /// Prepares one chunk for the model: trim and compact silence, then level. Nil when the chunk holds no speech.
    /// Writes directly into the returned Swift buffer (zero Rust audio allocation, zero extra copy).
    /// On an unexpected core error, passes the audio through unprepared rather than crashing.
    static func prepare(_ samples: ArraySlice<Float>, energies known: [Float]? = nil, options: Options) -> [Float]? {
        var hasSpeech = false
        var failed = false
        let cOpts = SaysoAudioOptions(enabled: options.enabled, trim_silence: options.trimSilence, normalize: options.normalize)
        let out = Array<Float>(unsafeUninitializedCapacity: samples.count) { dst, initialized in
            var written = 0
            let rc = samples.withUnsafeBufferPointer { src in
                if let known = known {
                    return known.withUnsafeBufferPointer { eng in
                        sayso_audio_prepare(src.baseAddress, src.count, true, eng.baseAddress, eng.count,
                                            cOpts, dst.baseAddress, samples.count, &hasSpeech, &written)
                    }
                } else {
                    return sayso_audio_prepare(src.baseAddress, src.count, false, nil, 0,
                                               cOpts, dst.baseAddress, samples.count, &hasSpeech, &written)
                }
            }
            if RustCore.ok(rc, "sayso_audio_prepare") {
                initialized = hasSpeech ? written : 0
            } else {
                failed = true
                initialized = 0
            }
        }
        if failed { return Array(samples) }
        return hasSpeech ? out : nil
    }
}
