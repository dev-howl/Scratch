import Foundation

public enum DrumVoice: Int, CaseIterable, Codable, Sendable {
    case kick, snare, clap, hatClosed, hatOpen, tomLow, tomHigh, crash

    public var title: String {
        switch self {
        case .kick: "KICK"; case .snare: "SNARE"; case .clap: "CLAP"; case .hatClosed: "HAT"
        case .hatOpen: "OPEN HAT"; case .tomLow: "TOM LOW"; case .tomHigh: "TOM HIGH"; case .crash: "CRASH"
        }
    }
}

/// How each drum is tuned. The defaults are a good kit; these only reshape it.
public struct DrumVoiceSettings: Codable, Equatable, Sendable {
    public var tune: Double      // semitones, -12...12
    public var decay: Double     // length multiplier, 0.4...2.5
    public var level: Double     // 0...1
    public init(tune: Double = 0, decay: Double = 1, level: Double = 0.8) { self.tune = tune; self.decay = decay; self.level = level }
    func clamped() -> DrumVoiceSettings { DrumVoiceSettings(tune: clamp(tune, -12, 12), decay: clamp(decay, 0.4, 2.5), level: clamp(level, 0, 1)) }
}

/// A one-bar, 16-step pattern. Each cell is 0 (rest), 1 (hit) or 2 (accent).
public struct DrumPattern: Codable, Equatable, Sendable {
    public static let steps = 16
    public var cells: [[UInt8]]

    public init() { cells = Array(repeating: Array(repeating: 0, count: Self.steps), count: DrumVoice.allCases.count) }

    /// One string per voice, in `DrumVoice` order: "x" hit, "X" accent, "." rest. Missing rows stay empty.
    public init(rows: [String]) {
        self.init()
        for (v, row) in rows.prefix(DrumVoice.allCases.count).enumerated() {
            for (s, ch) in row.prefix(Self.steps).enumerated() { cells[v][s] = ch == "X" ? 2 : ch == "x" ? 1 : 0 }
        }
    }

    public subscript(voice: DrumVoice, step: Int) -> UInt8 {
        get { cells[voice.rawValue][step] }
        set { cells[voice.rawValue][step] = min(2, newValue) }
    }
    /// A click removes any existing hit, including legacy accents.
    public mutating func cycle(_ voice: DrumVoice, _ step: Int) { self[voice, step] = self[voice, step] == 0 ? 1 : 0 }
    /// Guards against a malformed saved pattern.
    func normalized() -> DrumPattern {
        var p = DrumPattern()
        for v in 0..<min(cells.count, p.cells.count) { for s in 0..<min(cells[v].count, Self.steps) { p.cells[v][s] = min(2, cells[v][s]) } }
        return p
    }
}

public struct DrumKit: Codable, Equatable, Sendable {
    public var name: String
    public var voices: [DrumVoiceSettings]
    public var pattern: DrumPattern
    public var swing: Double          // 0...1: pushes the off-beat 16ths late (1 = triplet feel)
    public var volume: Double
    public var suggestedBPM: Int
    /// The meter this pattern was written for: 4 (4/4, a 16-step bar) or 3 (3/4, a 12-step bar).
    public var beatsPerBar: Int

    public init(name: String, pattern: DrumPattern, bpm: Int, beats: Int = 4, swing: Double = 0, volume: Double = 0.8,
                tweak: (inout [DrumVoiceSettings]) -> Void = { _ in }) {
        self.name = name; self.pattern = pattern; self.suggestedBPM = bpm; self.beatsPerBar = beats; self.swing = swing; self.volume = volume
        var v = Array(repeating: DrumVoiceSettings(), count: DrumVoice.allCases.count)
        tweak(&v); voices = v
    }

    public func clamped() -> DrumKit {
        var k = self
        var v = voices.map { $0.clamped() }
        while v.count < DrumVoice.allCases.count { v.append(DrumVoiceSettings()) }
        k.voices = Array(v.prefix(DrumVoice.allCases.count))
        k.pattern = pattern.normalized(); k.swing = clamp(swing, 0, 1); k.volume = clamp(volume, 0, 1)
        k.suggestedBPM = clamp(suggestedBPM, 40, 240)
        k.beatsPerBar = clamp(beatsPerBar, 2, 4)
        return k
    }
    public func isPatternEmpty() -> Bool { pattern.cells.allSatisfy { $0.allSatisfy { $0 == 0 } } }
}

// MARK: - Factory patterns   (rows: kick, snare, clap, hat, open hat, tom low, tom high, crash)

public extension DrumKit {
    static let rock = DrumKit(name: "ROCK", pattern: DrumPattern(rows: [
        "X.......x.x.....", "....X.......X...", "................", "x.x.x.x.x.x.x.x.",
        "................", "................", "................", "X..............."]), bpm: 100)

    static let house = DrumKit(name: "HOUSE", pattern: DrumPattern(rows: [
        "X...X...X...X...", "................", "....x.......x...", "x.x.x.x.x.x.x.x.",
        "..X...X...X...X.", "................", "................", "X..............."]), bpm: 124) { $0[DrumVoice.kick.rawValue].decay = 0.8 }

    static let hipHop = DrumKit(name: "HIP HOP", pattern: DrumPattern(rows: [
        "X.....x..x......", "....X.......X...", "................", "x.x.x.x.x.x.x.xx",
        "..............x.", "..............x.", "................", "................"]), bpm: 90, swing: 0.45) {
        $0[DrumVoice.kick.rawValue].tune = -2; $0[DrumVoice.kick.rawValue].decay = 1.5; $0[DrumVoice.snare.rawValue].decay = 1.2
    }

    static let funk = DrumKit(name: "FUNK", pattern: DrumPattern(rows: [
        "X..x..x...x..x..", "....X..x.x..X..x", "................", "XxxxXxxxXxxxXxxx",
        "..............x.", "................", "................", "................"]), bpm: 105, swing: 0.2)

    static let empty = DrumKit(name: "CLEAR", pattern: DrumPattern(), bpm: 100)

    // 3/4: a bar is 12 steps (three beats of four sixteenths), so rows only need 12 characters.
    static let waltz = DrumKit(name: "WALTZ", pattern: DrumPattern(rows: [
        "X...........", "....x...x...", "............", "x.x.x.x.x.x.",
        "............", "............", "............", "X..........."]), bpm: 96, beats: 3)

    static let folk = DrumKit(name: "FOLK", pattern: DrumPattern(rows: [
        "X.....x.....", "........x...", "............", "x...x...x...",
        "..........x.", "............", "............", "............"]), bpm: 110, beats: 3, swing: 0.15)

    static let rockWaltz = DrumKit(name: "ROCK 3/4", pattern: DrumPattern(rows: [
        "X.....x.....", "....X.......", "............", "x.x.x.x.x.x.",
        "............", "............", "..........x.", "X..........."]), bpm: 120, beats: 3)

    static let factory: [DrumKit] = [.rock, .house, .hipHop, .funk]           // 4/4
    static let factory34: [DrumKit] = [.waltz, .folk, .rockWaltz]             // 3/4
    static let allFactory: [DrumKit] = factory + factory34
    static func factory(forBeats beats: Int) -> [DrumKit] { beats == 3 ? factory34 : factory }
}
