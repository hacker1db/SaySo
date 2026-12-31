import CSaysoCore
import Foundation

/// Which key starts and stops dictation. Modifier triggers use a double-tap to start and a single tap
/// to finish (hands-free, no holding). Control–Option–Space stays available as a classic shortcut.
enum ShortcutTrigger: String, CaseIterable, Identifiable {
    case eitherCommand, rightCommand, leftCommand, rightOption, fn, controlOptionSpace

    var id: String { rawValue }

    /// The classic backup shortcut. A nightly build adds Shift (⌃⌥⇧Space) so it never answers the stable app's ⌃⌥Space.
    static var backupLabel = "⌃⌥Space", backupTitle = "Control–Option–Space"

    var title: String {
        switch self {
        case .eitherCommand: return "Command"
        case .rightCommand: return "Right Command"
        case .leftCommand: return "Left Command"
        case .rightOption: return "Right Option"
        case .fn: return "fn / Globe"
        case .controlOptionSpace: return Self.backupTitle
        }
    }

    /// Short key-cap label, e.g. for "Double-tap ⌘".
    var keyCap: String {
        switch self {
        case .eitherCommand: return "⌘"
        case .rightCommand: return "right ⌘"
        case .leftCommand: return "left ⌘"
        case .rightOption: return "right ⌥"
        case .fn: return "fn"
        case .controlOptionSpace: return Self.backupLabel
        }
    }

    var isModifierGesture: Bool { self != .controlOptionSpace }

    var startHint: String { isModifierGesture ? "Double-tap \(keyCap)" : "Press \(keyCap)" }
    var stopHint: String { isModifierGesture ? "tap \(keyCap) once" : "press \(keyCap) again" }

    /// Device-dependent modifier bit for one physical key (left/right are reported separately).
    static func deviceMask(forKeyCode code: UInt16) -> UInt? {
        var has = false, mask = 0
        let rc = sayso_shortcut_device_mask(code, &has, &mask)
        precondition(rc == SAYSO_OK.rawValue, "sayso_shortcut_device_mask failed with \(rc)")
        return has ? UInt(mask) : nil
    }

    /// Combined left+right device bits for the modifier family of `code`.
    static func devicePairMask(forKeyCode code: UInt16) -> UInt? {
        var has = false, mask = 0
        let rc = sayso_shortcut_device_pair_mask(code, &has, &mask)
        precondition(rc == SAYSO_OK.rawValue, "sayso_shortcut_device_pair_mask failed with \(rc)")
        return has ? UInt(mask) : nil
    }

    /// Whether the physical modifier key `code` is currently down given `rawFlags` and whether its
    /// generic modifier flag (e.g. `.command` for ⌘) is set.
    static func isKeyDown(keyCode code: UInt16, rawFlags: UInt, genericFlagPresent: Bool) -> Bool {
        sayso_shortcut_is_key_down(code, Int(rawFlags), genericFlagPresent)
    }

    /// Hardware key codes (kVK_*) that count as this trigger in flags-changed events.
    var keyCodes: Set<UInt16> {
        switch self {
        case .eitherCommand: return [55, 54]
        case .rightCommand: return [54]
        case .leftCommand: return [55]
        case .rightOption: return [61]
        case .fn: return [63]
        case .controlOptionSpace: return []
        }
    }
}

/// Pure double-tap / single-tap / hold-to-talk recognizer backed by `SaysoTapGesture` in Rust
/// (`core/src/shortcut.rs`, stack-allocated, zero heap allocation).
struct TapGesture {
    enum Output: Equatable { case none, start, stop, cancel }

    static let holdTolerance: TimeInterval = 0.01
    private var state: SaysoTapGesture = sayso_gesture_new()

    var maxTap: TimeInterval {
        get { state.max_tap }
        set { state.max_tap = newValue }
    }
    var maxGap: TimeInterval {
        get { state.max_gap }
        set { state.max_gap = newValue }
    }
    var holdDelay: TimeInterval {
        get { state.hold_delay }
        set { state.hold_delay = newValue }
    }
    var holdActive: Bool { state.hold_active }
    var isPressed: Bool {
        var copy = state
        return sayso_gesture_is_pressed(&copy)
    }

    private static func map(_ raw: UInt8) -> Output {
        switch raw {
        case UInt8(SAYSO_GESTURE_START.rawValue): return .start
        case UInt8(SAYSO_GESTURE_STOP.rawValue): return .stop
        case UInt8(SAYSO_GESTURE_CANCEL.rawValue): return .cancel
        default: return .none
        }
    }

    @discardableResult
    mutating func triggerDown(at t: TimeInterval, keyCode: UInt16? = nil, active: Bool = false) -> Output {
        Self.map(sayso_gesture_trigger_down(&state, t, keyCode != nil, keyCode ?? 0, active))
    }

    mutating func triggerUp(at t: TimeInterval, active: Bool) -> Output {
        Self.map(sayso_gesture_trigger_up(&state, t, active))
    }

    @discardableResult
    mutating func otherInput() -> Output {
        Self.map(sayso_gesture_other_input(&state))
    }

    mutating func holdCheck(at t: TimeInterval, active: Bool) -> Output {
        Self.map(sayso_gesture_hold_check(&state, t, active))
    }

    mutating func reset() {
        sayso_gesture_reset(&state)
    }
}
