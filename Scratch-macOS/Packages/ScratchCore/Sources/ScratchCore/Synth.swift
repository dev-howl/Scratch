import Foundation

/// Deterministic, stateless synth used for the demo layers and as the no-microphone fallback.
/// Every sample is a pure function of (mode, bpm, frame), so a take can be rendered in any chunks and always matches.
public enum SynthMode: String, CaseIterable, Sendable {
    case lead, pluck, bass, pad
    var seed: Int { switch self { case .lead: 11; case .pluck: 23; case .bass: 37; case .pad: 53 } }
    /// Tracks cycle through voices so each synth layer sounds different.
    public static func forTrack(_ index: Int) -> SynthMode { allCases[index % allCases.count] }
}

public struct SynthNote: Equatable, Sendable {
    public let midi: [Int]
    public let steps: Double          // length in 8th-note steps
    public let velocity: Double
}

public enum Synth {
    static let scale = [0, 3, 5, 7, 10, 12, 15, 17]     // C minor pentatonic, two octaves

    /// mulberry32, one draw per seed (so a step's value never depends on call order).
    public static func hash01(_ seed: Int) -> Double {
        var a = UInt32(truncatingIfNeeded: seed)
        a = a &+ 0x6D2B_79F5
        var t = (a ^ (a >> 15)) &* (1 | a)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296.0
    }
    public static func hz(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }

    /// Note for 8th-note step i, or nil for a rest.
    public static func step(_ mode: SynthMode, _ i: Int) -> SynthNote? {
        let r = hash01(i * 7919 + mode.seed), r2 = hash01(i * 104_729 + mode.seed + 1)
        switch mode {
        case .pluck: return r < 0.72 ? SynthNote(midi: [55 + scale[(i * 3 + Int(r2 * 3)) % scale.count]], steps: 1.5, velocity: 0.22) : nil
        case .lead:  return [0, 2, 3, 5, 7].contains(i % 8) ? SynthNote(midi: [67 + scale[(i + Int(r2 * 4)) % scale.count]], steps: 2, velocity: 0.2) : nil
        case .bass:  return (i % 4 == 0 || (i % 4 == 3 && r < 0.5)) ? SynthNote(midi: [36 + [0, 0, 3, 5][(i >> 2) % 4]], steps: 2, velocity: 0.28) : nil
        case .pad:   return i % 8 == 0 ? SynthNote(midi: [48, 51, 55], steps: 8, velocity: 0.09) : nil
        }
    }

    private static func saw(_ ph: Double) -> Double { 2 * (ph - floor(ph + 0.5)) }
    private static func tri(_ ph: Double) -> Double { 4 * abs(ph - floor(ph + 0.75) + 0.25) - 1 }

    static func voice(_ mode: SynthMode, f: Double, rel: Double, dur: Double, vel: Double) -> Double {
        // envelope: short attack, exponential decay to -80 dB at the end of the note (pads sustain, then decay)
        let atk = mode == .pad ? 0.35 : 0.01
        let env: Double
        if rel < atk { env = vel * rel / atk }
        else if mode == .pad && rel < dur * 0.7 { env = vel }
        else {
            let from = mode == .pad ? dur * 0.7 : atk
            env = vel * pow(0.0001 / vel, (rel - from) / max(1e-6, dur - from))
        }
        let ph = f * rel
        let s: Double
        switch mode {
        case .lead:                                  // triangle with vibrato
            let theta = 2 * Double.pi * ph - (f * 0.012 / 5.5) * cos(2 * Double.pi * 5.5 * rel)
            s = tri(theta / (2 * Double.pi))
        case .pluck:                                 // bright saw that mellows like a closing filter
            let w = exp(-rel / 0.15)
            s = w * saw(ph) + (1 - w) * sin(2 * Double.pi * ph)
        case .bass:                                  // low-passed square: first odd harmonics
            let th = 2 * Double.pi * ph
            s = 0.75 * sin(th) + 0.18 * sin(3 * th) + 0.07 * sin(5 * th)
        case .pad:
            s = 0.7 * sin(2 * Double.pi * ph) + 0.3 * tri(ph)
        }
        return s * env
    }

    /// Frames [startFrame, startFrame + count) of the pattern, mono.
    public static func render(mode: SynthMode, bpm: Double, startFrame: Int, count: Int, sampleRate: Double = NT.sampleRate) -> [Float] {
        guard count > 0, bpm > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        let stepDur = 60 / bpm / 2
        let t0 = Double(startFrame) / sampleRate, t1 = Double(startFrame + count) / sampleRate
        let first = max(0, Int(floor((t0 - 8 * stepDur) / stepDur))), last = Int(floor(t1 / stepDur))
        guard first <= last else { return out }
        for i in first...last {
            guard let n = step(mode, i) else { continue }
            let ns = Double(i) * stepDur, dur = n.steps * stepDur
            let fs = max(startFrame, Int(ceil(ns * sampleRate))), fe = min(startFrame + count, Int(floor((ns + dur) * sampleRate)))
            guard fs < fe else { continue }
            for m in n.midi {
                let f = hz(m)
                for fr in fs..<fe { out[fr - startFrame] += Float(voice(mode, f: f, rel: Double(fr) / sampleRate - ns, dur: dur, vel: n.velocity)) }
            }
        }
        for i in out.indices { out[i] = max(-1, min(1, out[i])) }
        return out
    }
}
