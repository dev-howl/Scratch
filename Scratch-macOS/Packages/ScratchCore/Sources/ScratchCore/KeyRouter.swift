import Foundation

/// What a key press means. Decided in one pure place so that nothing can slip through unhandled:
/// an unhandled key makes macOS play its "that key does nothing" beep, which is miserable while playing a synth.
public enum KeyAction: Equatable {
    case note(semitone: Int)
    case octaveDown, octaveUp
    case playPause, record, rewind
    case arm(Int)                   // 1-9 = that track, 0 = a new layer
    case pad(Int)                   // drum pad 0-7 (kick ... crash)
    case toggleSynth                // Tab
    case consume                    // ours, but does nothing: swallow it so the system stays quiet
    case passThrough                // ⌘/⌃/⌥ shortcuts belong to the menu bar and the system
}

public enum KeyRouter {
    /// Physical key positions (so it works on any keyboard layout): the home row plays white keys, the row above black ones.
    public static let pianoKeys: [UInt16: Int] = [
        0: 0, 13: 1, 1: 2, 14: 3, 2: 4, 3: 5, 17: 6, 5: 7, 16: 8, 4: 9, 32: 10, 38: 11,
        40: 12, 31: 13, 37: 14, 35: 15, 41: 16,
    ]

    /// Drum pads on the home row: A S D F G H J K hit kick, snare, clap, hat, open hat, low tom, high tom, crash.
    public static let padKeys: [UInt16: Int] = [0: 0, 1: 1, 2: 2, 3: 3, 5: 4, 4: 5, 38: 6, 40: 7]

    /// `hasMenuModifier` is true when ⌘, ⌃ or ⌥ is held. Shift is deliberately ignored, so a stray Shift never breaks a take.
    public static func route(keyCode: UInt16, character: String?, hasMenuModifier: Bool, isRepeat: Bool, synthOpen: Bool, drumsOpen: Bool = false) -> KeyAction {
        if hasMenuModifier { return .passThrough }
        if synthOpen {
            if let semitone = pianoKeys[keyCode] { return isRepeat ? .consume : .note(semitone: semitone) }   // a held key must not retrigger
            if keyCode == 6 { return isRepeat ? .consume : .octaveDown }                                        // Z
            if keyCode == 7 { return isRepeat ? .consume : .octaveUp }                                          // X
        }
        if drumsOpen, let pad = padKeys[keyCode] { return isRepeat ? .consume : .pad(pad) }
        if isRepeat { return .consume }                                                                         // holding Space or R must not flip things repeatedly
        switch keyCode {
        case 48: return .toggleSynth                                                                            // Tab
        case 49: return .playPause                                                                              // Space
        case 15: return .record                                                                                 // R
        case 36, 76: return .rewind                                                                             // Return, keypad Enter
        default: break
        }
        if let c = character, c.count == 1, let n = Int(c) { return .arm(n) }
        return .consume
    }
}

/// Caps Lock never sends a key-down: macOS reports it as a modifier change. This turns "the lock state changed" into exactly one
/// toggle per physical press, however many events the hardware emits (some keyboards report both the press and the release).
public struct CapsLockTracker: Equatable, Sendable {
    private var last: Bool
    public init(initial: Bool) { last = initial }
    /// Feed the lock state from every modifier-change event; returns true when it flipped.
    public mutating func changed(to now: Bool) -> Bool {
        defer { last = now }
        return now != last
    }
}
