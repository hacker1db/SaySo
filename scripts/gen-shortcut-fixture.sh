#!/usr/bin/env bash
# Reproducible generator for Tests/Fixtures/shortcut_parity.json (dense gesture trace + modifier mask matrix).
# Usage: ./scripts/gen-shortcut-fixture.sh [output-path]
set -euo pipefail
cd "$(dirname "$0")/.."

out_path="${1:-Tests/Fixtures/shortcut_parity.json}"
CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"
"$CARGO" build --release --manifest-path core/Cargo.toml --locked --offline

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/main.swift" <<'EOF'
import Foundation

// Deterministic xorshift64 PRNG matching realistic gesture cadence (short taps, holds, cancels, resets).
struct PRNG {
    var state: UInt64 = 0x5A75_0123_4567_89AB
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    mutating func pick<T>(_ arr: [T]) -> T { arr[Int(next() % UInt64(arr.count))] }
}

var rng = PRNG()
var g = TapGesture()
var t: Double = 0
var active = false

var steps: [[String: Any]] = []
var doubleTapStarts = 0
var holdStarts = 0
var stops = 0
var cancels = 0

// Hand-crafted dense scenarios first (explicitly exercising double-tap start, cancel on double-tap,
// hold start, hold cancel, lost key-up recovery, overlapping keys, and busy suppression), followed by
// 360 pseudo-random transitions with realistic timing steps.
func record(_ op: String, dt: Double, kc: Int = -1, explicitActive: Bool? = nil) {
    t += dt
    let act = explicitActive ?? active
    let out: TapGesture.Output
    switch op {
    case "down": out = g.triggerDown(at: t, keyCode: kc >= 0 ? UInt16(kc) : nil, active: act)
    case "up": out = g.triggerUp(at: t, active: act)
    case "other": out = g.otherInput()
    case "hold": out = g.holdCheck(at: t, active: act)
    default: g.reset(); out = .none
    }
    let code: Int
    switch out {
    case .none: code = 0
    case .start:
        code = 1
        if g.holdActive { holdStarts += 1 } else { doubleTapStarts += 1 }
        active = true
    case .stop:
        code = 2
        stops += 1
        active = false
    case .cancel:
        code = 3
        cancels += 1
        active = false
    }
    steps.append([
        "op": op, "t": t, "kc": kc, "active": act,
        "out": code, "pressed": g.isPressed, "hold": g.holdActive,
    ])
}

// 1. Clean double-tap start -> release -> single-tap stop
record("down", dt: 0.10, kc: 54); record("up", dt: 0.08)
record("down", dt: 0.15, kc: 54); record("up", dt: 0.07)
record("down", dt: 1.00, kc: 54); record("up", dt: 0.09)
// 2. Speculative double-tap start -> otherInput cancel -> release
record("down", dt: 0.50, kc: 54); record("up", dt: 0.08)
record("down", dt: 0.12, kc: 54); record("other", dt: 0.03); record("up", dt: 0.05)
// 3. Hold-to-talk start -> release stop
record("down", dt: 0.60, kc: 55); record("hold", dt: 0.40); record("up", dt: 0.80)
// 4. Hold-to-talk start -> otherInput cancel -> release
record("down", dt: 0.60, kc: 55); record("hold", dt: 0.41); record("other", dt: 0.05); record("up", dt: 0.10)
// 5. Lost key-up recovery -> double-tap start -> stop
record("down", dt: 0.50, kc: 54); record("down", dt: 2.00, kc: 54); record("up", dt: 0.08)
record("down", dt: 0.15, kc: 54); record("up", dt: 0.06); record("down", dt: 0.80, kc: 54); record("up", dt: 0.08)
// 6. Overlapping modifier keys (both command keys)
record("down", dt: 0.50, kc: 55); record("down", dt: 0.04, kc: 54); record("up", dt: 0.06)
// 7. Reset clears stale press
record("down", dt: 0.50, kc: 54); record("reset", dt: 0.10); record("hold", dt: 0.50)

// 8. 370 realistic randomized transitions
let dts: [Double] = [0.02, 0.05, 0.08, 0.12, 0.20, 0.34, 0.39, 0.40, 0.44, 0.46, 0.80]
let keyCodes: [Int] = [54, 55, -1]
while steps.count < 400 {
    let roll = rng.next() % 20
    let dt = rng.pick(dts)
    switch roll {
    case 0..<8: record("down", dt: dt, kc: rng.pick(keyCodes))
    case 8..<15: record("up", dt: dt)
    case 15..<17: record("other", dt: dt)
    case 17..<19: record("hold", dt: dt)
    default: record("reset", dt: dt)
    }
}

// Modifier mask summary table for all hardware modifier keycodes + non-modifiers.
let testFlags: [UInt] = [0, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x2000, 0x100108, 0x100110, 0x100000, 0x20102]
var maskChecks: [[String: Any]] = []
for code: UInt16 in [0, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 128] {
    for raw in testFlags {
        for generic in [false, true] {
            maskChecks.append([
                "code": Int(code),
                "raw": Int(raw),
                "generic": generic,
                "down": ShortcutTrigger.isKeyDown(keyCode: code, rawFlags: raw, genericFlagPresent: generic),
            ])
        }
    }
}

let root: [String: Any] = [
    "counts": [
        "steps": steps.count,
        "doubleTapStarts": doubleTapStarts,
        "holdStarts": holdStarts,
        "stops": stops,
        "cancels": cancels,
        "maskChecks": maskChecks.count,
    ],
    "steps": steps,
    "maskChecks": maskChecks,
]

let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("Generated \(steps.count) steps (doubleTapStarts=\(doubleTapStarts), holdStarts=\(holdStarts), stops=\(stops), cancels=\(cancels)) and \(maskChecks.count) maskChecks -> \(CommandLine.arguments[1])")
EOF

swiftc -swift-version 5 -I core/bridge/include Sources/RustCore.swift Sources/Shortcut.swift "$tmp/main.swift" core/target/release/libsayso_core.a -o "$tmp/gen"
"$tmp/gen" "$out_path"
