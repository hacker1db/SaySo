import Foundation

/// What the pool needs from AVAudioEngine (a protocol so the tests can use a fake engine without audio hardware).
protocol RetirableEngine: AnyObject {
    func stop()
    func reset()
}

/// Lets go of an audio engine safely. AVFAudio queues work about an engine (IO-unit property listeners, configuration-change
/// notifications) that can still run after its last release and then touch freed memory. So a dropped engine is stopped first
/// and kept alive for a grace period, until that work has drained.
final class EngineRetirer {
    /// Runs `release` once after `delay` seconds.
    typealias Schedule = (_ delay: TimeInterval, _ release: @escaping () -> Void) -> Void

    static let defaultGrace: TimeInterval = 2
    /// Not an audio queue: freeing an engine can wait on CoreAudio and must not hold up the next dictation.
    private static let releaseQueue = DispatchQueue(label: "sayso.audio.retire", qos: .utility)

    private let grace: TimeInterval
    private let schedule: Schedule

    init(grace: TimeInterval = EngineRetirer.defaultGrace,
         schedule: @escaping Schedule = { delay, release in releaseQueue.asyncAfter(deadline: .now() + delay, execute: release) }) {
        self.grace = grace
        self.schedule = schedule
    }

    /// Stops `engine` now and releases it after the grace period. Call on the queue that owns the engine.
    func retire(_ engine: some RetirableEngine) {
        engine.stop()
        engine.reset()
        var retained: AnyObject? = engine
        schedule(grace) { withExtendedLifetime(retained) {}; retained = nil }
    }
}

/// Holds one stopped, pre-prepared audio engine on its owning `audioQueue` so dictation starts in ~65 ms
/// instead of ~230 ms (measured with `--self-test`). `prepare()` does not start audio IO (CoreAudio DeviceIsRunningSomewhere stays 0,
/// so macOS never shows the orange mic indicator while idle). Accessed only on its owning `audioQueue`.
/// Every engine the pool drops, rather than hands out, goes through `retirer`.
final class WarmAudioPool<Engine: RetirableEngine> {
    private var entry: (engine: Engine, voiceIsolation: Bool)?
    private let retirer: EngineRetirer

    init(retirer: EngineRetirer) { self.retirer = retirer }
    deinit { clear() }

    /// Hands the warm engine to the caller, who must store it again or retire it. A mismatched engine is retired.
    func take(voiceIsolation: Bool) -> Engine? {
        guard hasMatching(voiceIsolation: voiceIsolation) else { clear(); return nil }
        defer { entry = nil }
        return entry?.engine
    }

    func hasMatching(voiceIsolation: Bool) -> Bool {
        entry?.voiceIsolation == voiceIsolation
    }

    func store(_ engine: Engine, voiceIsolation: Bool) {
        if !owns(ObjectIdentifier(engine)) { clear() }
        entry = (engine, voiceIsolation)
    }

    func clear() {
        guard let dropped = entry?.engine else { return }
        entry = nil
        retirer.retire(dropped)
    }

    /// Compares identity only, so callers never have to keep a possibly dying engine alive to ask.
    func owns(_ id: ObjectIdentifier) -> Bool { entry.map { ObjectIdentifier($0.engine) } == id }
}
