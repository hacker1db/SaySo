#!/bin/bash
# Opt-in AVFAudio stress test for issue #52 (not run by scripts/test.sh or CI); uses a process-private aggregate device so the Mac's default audio device never changes. Usage: ./scripts/stress-audio-lifetime.sh [new|old] [seconds]
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-new}"
seconds="${2:-10}"
if [[ "$mode" != "new" && "$mode" != "old" ]]; then
    echo "Usage: $0 [new|old] [seconds]" >&2
    exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/main.swift" <<'SWIFT'
import AVFoundation
import CoreAudio

setvbuf(stdout, nil, _IOLBF, 0)
extension AVAudioEngine: RetirableEngine {}

let fixed = CommandLine.arguments[1] == "new"
let seconds = Double(CommandLine.arguments[2])!

func defaultDev(_ sel: AudioObjectPropertySelector) -> AudioObjectID {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    var d = AudioObjectID(0), n = UInt32(4)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &d)
    return d
}

func uid(_ d: AudioObjectID) -> String {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    var s: Unmanaged<CFString>?
    var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    AudioObjectGetPropertyData(d, &a, 0, nil, &n, &s)
    return s!.takeRetainedValue() as String
}

let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
let sel = mic ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
let before = defaultDev(sel), sub = uid(before)
print("mode \(fixed ? "new" : "old") mic authorized: \(mic) (\(mic ? "input" : "output") node)")

let q = DispatchQueue(label: "sayso.audio", qos: .userInteractive)
let retirer = EngineRetirer()
let pool = WarmAudioPool<AVAudioEngine>(retirer: retirer)
final class OldPool { var e: AVAudioEngine? }
let old = OldPool()

let lock = NSLock()
var posts = 0, offMain = 0, onQueue = 0, clearing = false, duringClear = 0
let key = DispatchSpecificKey<Bool>()
q.setSpecific(key: key, value: true)

let counter = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { _ in
    lock.lock()
    posts += 1
    if !Thread.isMainThread { offMain += 1 }
    if DispatchQueue.getSpecific(key: key) == true { onQueue += 1 }
    if clearing { duringClear += 1 }
    lock.unlock()
}
let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: fixed ? nil : .main) { note in
    if fixed {
        guard let id = (note.object as? AVAudioEngine).map({ ObjectIdentifier($0) }) else { return }
        DispatchQueue.main.async { q.async { if pool.owns(id) { pool.clear() } } }
    } else {
        guard let changed = note.object as? AVAudioEngine else { return }
        q.async { if old.e === changed { old.e = nil } }
    }
}
_ = (counter, observer)

var cycles = 0, failed = 0
let end = Date().addingTimeInterval(seconds)
DispatchQueue.global().async {
    while Date() < end {
        var agg = AudioObjectID(0)
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "sayso-stress-52",
            kAudioAggregateDeviceUIDKey: "sayso-stress-52-\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: sub]]
        ]
        guard AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg) == noErr else {
            failed += 1
            usleep(100_000)
            continue
        }
        q.sync {
            let e = AVAudioEngine()
            let unit = mic ? e.inputNode.audioUnit! : e.outputNode.audioUnit!
            var d = agg
            if AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d, 4) != noErr { failed += 1 }
            if !mic { _ = e.mainMixerNode }
            e.prepare()
            if fixed { pool.store(e, voiceIsolation: false) } else { old.e = e }
        }
        // Destroy the private device while the pool drops the engine at varying offsets.
        let jitter = UInt32(cycles % 20) * 500
        let g = DispatchGroup()
        DispatchQueue.global().async(group: g) { AudioHardwareDestroyAggregateDevice(agg) }
        usleep(jitter)
        q.async(group: g) {
            lock.lock(); clearing = true; lock.unlock()
            if fixed { pool.clear() } else { old.e = nil }
            lock.lock(); clearing = false; lock.unlock()
        }
        g.wait()
        cycles += 1
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        let unchanged = defaultDev(sel) == before
        print("survived: cycles \(cycles) failed \(failed) posts \(posts) offMain \(offMain) onAudioQueue \(onQueue) duringClear \(duringClear) default unchanged: \(unchanged)")
        exit(unchanged && cycles > 0 ? 0 : 1)
    }
}
RunLoop.main.run()
SWIFT

flags=(-swift-version 5)
if [[ "${ASAN:-0}" == "1" ]]; then flags+=(-sanitize=address); fi
swiftc "${flags[@]}" Sources/WarmAudioPool.swift "$tmp/main.swift" -o "$tmp/stress52"
"$tmp/stress52" "$mode" "$seconds"
