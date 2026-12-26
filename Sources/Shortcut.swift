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
        switch code {
        case 55: return 0x08    // left ⌘
        case 54: return 0x10    // right ⌘
        case 58: return 0x20    // left ⌥
        case 61: return 0x40    // right ⌥
        case 56: return 0x02    // left ⇧
        case 60: return 0x04    // right ⇧
        case 59: return 0x01    // left ⌃
        case 62: return 0x2000  // right ⌃
        default: return nil
        }
    }

    /// Combined left+right device bits for the modifier family of `code`. Used to tell real hardware
    /// events (which set a left/right device bit) from synthetic events that only set the generic flag.
    static func devicePairMask(forKeyCode code: UInt16) -> UInt? {
        switch code {
        case 54, 55: return 0x08 | 0x10
        case 58, 61: return 0x20 | 0x40
        case 56, 60: return 0x02 | 0x04
        case 59, 62: return 0x01 | 0x2000
        default: return nil
        }
    }

    /// Whether the physical modifier key `code` is currently down given `rawFlags` and whether its
    /// generic modifier flag (e.g. `.command` for ⌘) is set. Prefers the left/right device bit when
    /// any device bit for that pair is present; falls back to `genericFlagPresent` for synthetic events.
    static func isKeyDown(keyCode code: UInt16, rawFlags: UInt, genericFlagPresent: Bool) -> Bool {
        guard genericFlagPresent else { return false }
        if let mask = deviceMask(forKeyCode: code), let pair = devicePairMask(forKeyCode: code), (rawFlags & pair) != 0 {
            return (rawFlags & mask) != 0
        }
        return true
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

/// Pure double-tap / single-tap / hold-to-talk recognizer for a modifier key.
/// Double-tap starts immediately on the second key-down (cutting key-up latency); pressing another key before
/// releasing cancels that speculative start. Holding the trigger alone for `holdDelay` starts hold-to-talk;
/// releasing it finishes. Pressing another key while holding means the user wanted a shortcut, so that recording is cancelled.
/// A "tap" is a press and release of the trigger alone, short enough not to be a held shortcut.
/// Any other key or modifier press during the tap spoils it, so ⌘C, ⌘⇧4 and friends never trigger dictation.
struct TapGesture {
    enum Output: Equatable { case none, start, stop, cancel }

    var maxTap: TimeInterval = 0.35    // longest press that still counts as a tap
    var maxGap: TimeInterval = 0.45    // longest pause between the two taps of a double-tap
    /// How long the trigger must be held alone to start hold-to-talk. Longer than `maxTap` by more than `holdTolerance`, so one
    /// press is never both: at equal limits, releasing a slow tap started a recording and ended it in the same moment.
    var holdDelay: TimeInterval = 0.40
    static let holdTolerance: TimeInterval = 0.01   // the timer may fire slightly early
    private(set) var holdActive = false
    /// A trigger key is currently down (as far as the recognizer knows).
    var isPressed: Bool { downAt != nil }

    private var downAt: TimeInterval?
    private var downKeyCode: UInt16?
    private var spoiled = false
    private var lastTapUp: TimeInterval?
    private var startedOnDown = false

    /// Records a trigger press. Returns `.start` immediately on the second press of a double-tap.
    /// If the same physical key goes down again while already marked down, macOS dropped the previous
    /// key-up (e.g. lock screen or Secure Input), so we recover cleanly instead of eating the press.
    @discardableResult
    mutating func triggerDown(at t: TimeInterval, keyCode: UInt16? = nil, active: Bool = false) -> Output {
        if downAt != nil {
            if let prev = downKeyCode, let code = keyCode, prev == code {
                downAt = nil; downKeyCode = nil; spoiled = false; holdActive = false; startedOnDown = false
            } else {
                // A second press while another trigger key is held (e.g. both ⌘ keys) is never a clean tap, and must not clear a spoil.
                spoiled = true; lastTapUp = nil
                return .none
            }
        }
        downAt = t
        downKeyCode = keyCode
        spoiled = false
        startedOnDown = false
        if !active, let last = lastTapUp, t - last <= maxGap {
            lastTapUp = nil
            startedOnDown = true
            return .start
        }
        return .none
    }

    /// `active` is true while dictation is listening: then a single tap stops it.
    mutating func triggerUp(at t: TimeInterval, active: Bool) -> Output {
        guard let down = downAt else { return .none }
        downAt = nil
        downKeyCode = nil
        if startedOnDown { startedOnDown = false; lastTapUp = nil; return .none }
        if holdActive { holdActive = false; lastTapUp = nil; return .stop }
        guard !spoiled, t - down <= maxTap else { lastTapUp = nil; return .none }
        if active { lastTapUp = nil; return .stop }
        lastTapUp = t
        return .none
    }

    /// Any other key or modifier press: the current press is no longer a clean tap, and a pending first tap is void.
    @discardableResult
    mutating func otherInput() -> Output {
        if downAt != nil { spoiled = true }
        lastTapUp = nil
        if holdActive || startedOnDown {
            holdActive = false
            startedOnDown = false
            return .cancel
        }
        return .none
    }

    /// Called `holdDelay` after a press. Starts hold-to-talk if the trigger is still held alone and nothing is listening.
    mutating func holdCheck(at t: TimeInterval, active: Bool) -> Output {
        guard let down = downAt, !spoiled, !active, !holdActive, !startedOnDown, t - down >= holdDelay - Self.holdTolerance else { return .none }
        holdActive = true; lastTapUp = nil
        return .start
    }

    /// Clears any stale press state (e.g. after sleep/wake or screen unlock).
    mutating func reset() {
        downAt = nil; downKeyCode = nil; spoiled = false; lastTapUp = nil; holdActive = false; startedOnDown = false
    }
}
