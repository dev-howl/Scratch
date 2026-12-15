import Foundation

public enum Waveform: String, Codable, CaseIterable, Sendable { case saw, square, triangle, sine }

public struct Envelope: Codable, Equatable, Sendable {
    public var attack: Double, decay: Double, sustain: Double, release: Double
    public init(attack: Double, decay: Double, sustain: Double, release: Double) {
        self.attack = attack; self.decay = decay; self.sustain = sustain; self.release = release
    }
}

public struct OscSettings: Codable, Equatable, Sendable {
    public var wave: Waveform, octave: Int, detuneCents: Double, level: Double
    public init(wave: Waveform, octave: Int = 0, detuneCents: Double = 0, level: Double = 1) {
        self.wave = wave; self.octave = octave; self.detuneCents = detuneCents; self.level = level
    }
}

public struct FilterSettings: Codable, Equatable, Sendable {
    public var cutoffHz: Double, resonance: Double
    public var envAmount: Double       // octaves the filter envelope opens the cutoff by
    public var keyTrack: Double        // 0...1: how much the cutoff follows the note
    public init(cutoffHz: Double, resonance: Double, envAmount: Double, keyTrack: Double = 0) {
        self.cutoffHz = cutoffHz; self.resonance = resonance; self.envAmount = envAmount; self.keyTrack = keyTrack
    }
}

public struct LFOSettings: Codable, Equatable, Sendable {
    public var rateHz: Double, wave: Waveform
    public var pitchCents: Double      // vibrato depth
    public var filterOctaves: Double   // filter wobble depth
    public init(rateHz: Double, wave: Waveform = .sine, pitchCents: Double = 0, filterOctaves: Double = 0) {
        self.rateHz = rateHz; self.wave = wave; self.pitchCents = pitchCents; self.filterOctaves = filterOctaves
    }
}

/// Everything that defines a sound. Codable so presets can be saved and shared.
public struct SynthPatch: Codable, Equatable, Sendable {
    public var name: String
    public var mono: Bool                // mono = one voice with legato and glide; poly = 8 voices
    public var glide: Double             // seconds
    public var osc1: OscSettings
    public var osc2: OscSettings
    public var noise: Double
    public var filter: FilterSettings
    public var filterEnv: Envelope
    public var ampEnv: Envelope
    public var lfo: LFOSettings
    public var volume: Double

    public init(name: String, mono: Bool, glide: Double, osc1: OscSettings, osc2: OscSettings, noise: Double = 0,
                filter: FilterSettings, filterEnv: Envelope, ampEnv: Envelope, lfo: LFOSettings, volume: Double = 0.8) {
        self.name = name; self.mono = mono; self.glide = glide; self.osc1 = osc1; self.osc2 = osc2; self.noise = noise
        self.filter = filter; self.filterEnv = filterEnv; self.ampEnv = ampEnv; self.lfo = lfo; self.volume = volume
    }

    /// Forces every value into a range the engine is stable and sensible in.
    public func clamped() -> SynthPatch {
        var p = self
        func env(_ e: Envelope) -> Envelope {
            Envelope(attack: clamp(e.attack, 0.001, 10), decay: clamp(e.decay, 0.001, 10), sustain: clamp(e.sustain, 0, 1), release: clamp(e.release, 0.001, 10))
        }
        func osc(_ o: OscSettings) -> OscSettings {
            OscSettings(wave: o.wave, octave: clamp(o.octave, -3, 3), detuneCents: clamp(o.detuneCents, -100, 100), level: clamp(o.level, 0, 1))
        }
        p.glide = clamp(glide, 0, 2)
        p.osc1 = osc(osc1); p.osc2 = osc(osc2); p.noise = clamp(noise, 0, 1)
        p.filter = FilterSettings(cutoffHz: clamp(filter.cutoffHz, 20, 20_000), resonance: clamp(filter.resonance, 0, 1),
                                  envAmount: clamp(filter.envAmount, 0, 6), keyTrack: clamp(filter.keyTrack, 0, 1))
        p.filterEnv = env(filterEnv); p.ampEnv = env(ampEnv)
        p.lfo = LFOSettings(rateHz: clamp(lfo.rateHz, 0.05, 30), wave: lfo.wave, pitchCents: clamp(lfo.pitchCents, 0, 200), filterOctaves: clamp(lfo.filterOctaves, 0, 4))
        p.volume = clamp(volume, 0, 1)
        return p
    }
}

// MARK: - Factory presets

public extension SynthPatch {
    /// A plain saw through an open filter: the blank page to start a sound from.
    static let initPatch = SynthPatch(
        name: "INIT", mono: false, glide: 0,
        osc1: OscSettings(wave: .saw), osc2: OscSettings(wave: .saw, level: 0),
        filter: FilterSettings(cutoffHz: 9000, resonance: 0.1, envAmount: 0),
        filterEnv: Envelope(attack: 0.005, decay: 0.3, sustain: 0.5, release: 0.3),
        ampEnv: Envelope(attack: 0.005, decay: 0.2, sustain: 0.9, release: 0.25),
        lfo: LFOSettings(rateHz: 5))

    /// Two slightly detuned oscillators, a bright resonant filter sweep, glide and a touch of vibrato.
    static let lead = SynthPatch(
        name: "LEAD", mono: true, glide: 0.07,
        osc1: OscSettings(wave: .saw), osc2: OscSettings(wave: .square, detuneCents: 8, level: 0.7),
        filter: FilterSettings(cutoffHz: 1800, resonance: 0.3, envAmount: 2.2, keyTrack: 0.5),
        filterEnv: Envelope(attack: 0.004, decay: 0.35, sustain: 0.4, release: 0.25),
        ampEnv: Envelope(attack: 0.008, decay: 0.2, sustain: 0.85, release: 0.22),
        lfo: LFOSettings(rateHz: 5.5, pitchCents: 9), volume: 0.75)

    /// Saw plus a square an octave lower, a closed filter with a fast pluck on it.
    static let bass = SynthPatch(
        name: "BASS", mono: true, glide: 0.03,
        osc1: OscSettings(wave: .saw, octave: -1), osc2: OscSettings(wave: .square, octave: -2, level: 0.8),
        filter: FilterSettings(cutoffHz: 380, resonance: 0.35, envAmount: 2.6, keyTrack: 0.3),
        filterEnv: Envelope(attack: 0.001, decay: 0.2, sustain: 0.12, release: 0.1),
        ampEnv: Envelope(attack: 0.002, decay: 0.3, sustain: 0.85, release: 0.09),
        lfo: LFOSettings(rateHz: 4), volume: 0.85)

    /// Wide detuned saws, a slow attack and release, and a gentle filter drift.
    static let pad = SynthPatch(
        name: "PAD", mono: false, glide: 0,
        osc1: OscSettings(wave: .saw, detuneCents: -9), osc2: OscSettings(wave: .saw, detuneCents: 11, level: 0.9),
        noise: 0.02,
        filter: FilterSettings(cutoffHz: 1300, resonance: 0.18, envAmount: 1.4, keyTrack: 0.6),
        filterEnv: Envelope(attack: 1.1, decay: 1.6, sustain: 0.55, release: 1.6),
        ampEnv: Envelope(attack: 0.9, decay: 1.0, sustain: 0.85, release: 1.8),
        lfo: LFOSettings(rateHz: 0.22, wave: .triangle, pitchCents: 3, filterOctaves: 0.55), volume: 0.7)

    static let factory: [SynthPatch] = [.lead, .bass, .pad, .initPatch]
}

// MARK: - Knob ranges (shared by the UI and the tests)

public enum ParamCurve: Sendable { case linear, exponential, squared }

/// Maps a real value to a 0...1 knob position and back.
public struct ParamRange: Sendable {
    public let min: Double, max: Double, curve: ParamCurve
    public init(_ min: Double, _ max: Double, _ curve: ParamCurve = .linear) { self.min = min; self.max = max; self.curve = curve }

    public func normalized(_ v: Double) -> Double {
        let v = clamp(v, min, max)
        switch curve {
        case .linear: return (v - min) / (max - min)
        case .exponential: return log(v / min) / log(max / min)
        case .squared: return ((v - min) / (max - min)).squareRoot()
        }
    }
    public func value(_ n: Double) -> Double {
        let n = clamp(n, 0, 1)
        switch curve {
        case .linear: return min + n * (max - min)
        case .exponential: return min * pow(max / min, n)
        case .squared: return min + n * n * (max - min)
        }
    }
}

public enum SynthRanges {
    public static let cutoff = ParamRange(20, 20_000, .exponential)
    public static let unit = ParamRange(0, 1)
    public static let time = ParamRange(0.001, 10, .exponential)
    public static let detune = ParamRange(-100, 100)
    public static let envAmount = ParamRange(0, 6)
    public static let glide = ParamRange(0, 2, .squared)
    public static let lfoRate = ParamRange(0.05, 30, .exponential)
    public static let vibrato = ParamRange(0, 200, .squared)
    public static let wobble = ParamRange(0, 4)
}
