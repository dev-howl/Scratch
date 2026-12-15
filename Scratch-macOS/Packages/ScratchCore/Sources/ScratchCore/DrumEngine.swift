import Foundation
import os

/// An analog-style drum synthesizer with a sample-accurate 16-step sequencer.
///
/// Every drum is synthesised from oscillators and noise (no samples): a pitch-dropping sine plus a click for the kick, tone
/// plus snappy noise for the snare, several noise bursts for the clap, six detuned metallic squares for the hats, pitch-bent
/// sines for the toms, and a long inharmonic wash for the crash. The closed hat chokes the open hat, like the real thing.
///
/// Thread model matches `SynthEngine`: control calls come from any thread, `render` runs on the audio thread, never allocates
/// or blocks. The sequencer runs on a clock supplied with each block (the host clock in the app), so its steps land on the same
/// timeline as the transport.
public final class DrumEngine: @unchecked Sendable {
    public static let voiceCount = DrumVoice.allCases.count

    private struct Voice {
        var active = false
        var age = 0
        var velocity = 1.0, freqScale = 1.0, decayScale = 1.0, level = 0.8
        var phase = 0.0, phase2 = 0.0
        var hp1x = 0.0, hp1y = 0.0, hp2x = 0.0, hp2y = 0.0, hp3x = 0.0, hp3y = 0.0     // one-pole high-pass states
        var ic1 = 0.0, ic2 = 0.0                                                       // band-pass state (clap)
        var noise: UInt32 = 0x9E37_79B9
        var choked = false, chokeAge = 0
    }
    private struct Hit { var voice: Int; var velocity: Double }

    public let sampleRate: Double
    private var voices = [Voice](repeating: Voice(), count: DrumEngine.voiceCount)
    private var squarePhases = [Double](repeating: 0, count: DrumEngine.voiceCount * 8)
    private var kit = DrumKit.rock.clamped()
    private var pendingKit: DrumKit?
    private var pendingHits: [Hit] = []
    private var scratchHits: [Hit] = []
    private var pendingStart: (at: Double, bpm: Double, offset: Double)?
    private var pendingStop = false
    private var pendingBPM: Double?
    private var pendingBeats: Int?
    private let lock = OSAllocatedUnfairLock()

    // sequencer
    private var running = false
    private var bpm = 100.0
    private var beatsPerBar = 4
    private var anchorTime = 0.0, anchorIndex = 0
    private var nextStep = 0
    private var nextTime = 0.0
    private var freeClock = 0.0                 // used when the host supplies no clock (tests of the sound alone)
    public private(set) var currentStep = -1    // last step that fired; read by the UI

    public init(sampleRate: Double = NT.sampleRate) {
        self.sampleRate = sampleRate
        pendingHits.reserveCapacity(64); scratchHits.reserveCapacity(64)
        for i in voices.indices { voices[i].noise = 0x9E37_79B9 &+ UInt32(i) &* 0x85EB_CA6B | 1 }
    }

    // MARK: control (any thread)

    public func setKit(_ k: DrumKit) { let c = k.clamped(); lock.withLock { pendingKit = c } }
    public func trigger(_ v: DrumVoice, velocity: Double = 0.85) { lock.withLock { pendingHits.append(Hit(voice: v.rawValue, velocity: clamp(velocity, 0, 1))) } }
    /// Starts the pattern. `atSeconds` is a time on the render clock; `timelineOffset` is how far into the song that moment is,
    /// so starting mid-song picks the pattern up on the right step.
    public func start(atSeconds: Double, bpm: Double, timelineOffset: Double = 0) { lock.withLock { pendingStart = (atSeconds, clamp(bpm, 40, 240), max(0, timelineOffset)); pendingStop = false } }
    public func stop() { lock.withLock { pendingStop = true; pendingStart = nil } }
    public func setBPM(_ b: Double) { lock.withLock { pendingBPM = clamp(b, 40, 240) } }
    /// 4 = 4/4 (a 16-step bar), 3 = 3/4 (a 12-step bar). The pattern keeps all 16 cells; a shorter bar just uses the first ones,
    /// so switching to 3/4 and back never loses your 4/4 pattern.
    public func setBeatsPerBar(_ n: Int) { lock.withLock { pendingBeats = clamp(n, 2, 4) } }
    private var stepsPerBar: Int { beatsPerBar * 4 }

    // MARK: sequencer helpers (audio thread)

    private var stepDuration: Double { 60 / bpm / 4 }
    private func unswung(_ n: Int) -> Double { anchorTime + Double(n - anchorIndex) * stepDuration }
    private func triggerTime(_ n: Int) -> Double { unswung(n) + (n % 2 == 1 ? kit.swing * stepDuration / 3 : 0) }

    private func applyPending() {
        _ = lock.withLockIfAvailable {
            if let k = pendingKit { kit = k; pendingKit = nil }
            if !pendingHits.isEmpty { scratchHits.append(contentsOf: pendingHits); pendingHits.removeAll(keepingCapacity: true) }
            if pendingStop { running = false; pendingStop = false }
            if let n = pendingBeats { beatsPerBar = n; pendingBeats = nil }
            if let b = pendingBPM {                         // re-anchor so a tempo change bends the future, not the past
                if running { anchorTime = unswung(nextStep); anchorIndex = nextStep }
                bpm = b; pendingBPM = nil
                if running { nextTime = triggerTime(nextStep) }
            }
            if let s = pendingStart {
                bpm = s.bpm
                let first = max(0, Int(ceil(s.offset / stepDuration - 1e-9)))
                anchorIndex = first; anchorTime = s.at + Double(first) * stepDuration - s.offset
                nextStep = first; nextTime = triggerTime(first); running = true; pendingStart = nil
            }
        }
        if !scratchHits.isEmpty { for h in scratchHits { fire(h.voice, h.velocity) }; scratchHits.removeAll(keepingCapacity: true) }
    }

    public let log = NoteLog()
    private var hitTime = 0.0
    private func fire(_ voice: Int, _ velocity: Double) {
        guard voice >= 0, voice < Self.voiceCount else { return }
        log.record(voice, velocity, hitTime, drum: true)
        let s = kit.voices[voice]
        var v = voices[voice]
        v.active = true; v.age = 0; v.velocity = velocity
        v.freqScale = pow(2, s.tune / 12); v.decayScale = s.decay; v.level = s.level
        v.phase = 0; v.phase2 = 0
        v.hp1x = 0; v.hp1y = 0; v.hp2x = 0; v.hp2y = 0; v.hp3x = 0; v.hp3y = 0; v.ic1 = 0; v.ic2 = 0
        v.choked = false; v.chokeAge = 0
        voices[voice] = v
        for k in 0..<8 { squarePhases[voice * 8 + k] = 0 }
        if voice == DrumVoice.hatClosed.rawValue { voices[DrumVoice.hatOpen.rawValue].choked = true; voices[DrumVoice.hatOpen.rawValue].chokeAge = 0 }
    }

    // MARK: render (audio thread)

    /// Overwrites `frames` mono samples. `blockStartSeconds` is the render-clock time of the first sample.
    public func render(into out: UnsafeMutablePointer<Float>, frames: Int, blockStartSeconds: Double? = nil) {
        hitTime = blockStartSeconds ?? freeClock
        applyPending()
        let start = blockStartSeconds ?? freeClock
        let pattern = kit.pattern
        let master = kit.volume
        for i in 0..<frames {
            let t = start + Double(i) / sampleRate
            while running && t >= nextTime - 1e-9 {
                hitTime = t
                let step = nextStep % stepsPerBar
                for v in 0..<Self.voiceCount {
                    let cell = pattern.cells[v][step]
                    if cell > 0 { fire(v, cell == 2 ? 1.0 : 0.7) }
                }
                currentStep = step
                nextStep += 1; nextTime = triggerTime(nextStep)
            }
            var sum = 0.0
            for v in 0..<Self.voiceCount where voices[v].active { sum += sample(v) }
            let y = tanh(sum * master * 1.2)
            out[i] = y.isFinite ? Float(y) : 0
        }
        if blockStartSeconds == nil { freeClock += Double(frames) / sampleRate }
        if !running { currentStep = -1 }
    }

    // MARK: the drums

    @inline(__always) private func noise(_ v: inout Voice) -> Double {
        v.noise ^= v.noise << 13; v.noise ^= v.noise >> 17; v.noise ^= v.noise << 5
        return Double(Int32(bitPattern: v.noise)) / 2_147_483_648.0
    }
    /// One-pole high-pass: removes everything below `fc`.
    @inline(__always) private func highpass(_ x: Double, _ px: inout Double, _ py: inout Double, _ fc: Double) -> Double {
        let a = exp(-2 * Double.pi * fc / sampleRate)
        let y = a * (py + x - px)
        px = x; py = y
        return y
    }
    private static let metal: [Double] = [205.3, 304.4, 369.6, 522.7, 540.0, 800.0]            // the classic inharmonic ratios
    private static let wash: [Double] = [1.0, 1.4471, 1.6170, 1.9265, 2.5028, 2.6637, 3.7, 4.3]

    private func sample(_ index: Int) -> Double {
        var v = voices[index]
        let t = Double(v.age) / sampleRate
        let ds = v.decayScale, fs = v.freqScale
        var s = 0.0
        var length = 1.0                                       // seconds until this drum is inaudible
        switch DrumVoice(rawValue: index)! {
        case .kick:
            let fEnd = 48 * fs, f = fEnd + (fEnd * 2.6) * exp(-t / 0.032)                 // a fast dive from about 170 Hz to 48 Hz
            v.phase += 2 * Double.pi * f / sampleRate
            let tau = 0.26 * ds
            s = sin(v.phase) * exp(-t / tau) + noise(&v) * exp(-t / 0.0015) * 0.35        // body + beater click
            s = tanh(s * 1.7) * 0.9
            length = tau * 9
        case .snare:
            let bend = 1 + 0.25 * exp(-t / 0.02)
            v.phase += 2 * Double.pi * 185 * fs * bend / sampleRate; v.phase2 += 2 * Double.pi * 330 * fs * bend / sampleRate
            let tone = (sin(v.phase) * 0.6 + sin(v.phase2) * 0.4) * exp(-t / (0.07 * ds))
            let n = highpass(noise(&v), &v.hp1x, &v.hp1y, 1800)
            s = tanh((tone * 0.55 + n * exp(-t / (0.13 * ds)) * 0.9) * 1.4)
            length = 0.14 * ds * 9
        case .clap:
            // band-passed noise in a few rapid bursts, then a tail: several hands, not one
            let g = tan(Double.pi * min(sampleRate * 0.45, 1100 * sqrt(fs)) / sampleRate), k = 0.8
            let a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2
            let x = noise(&v), v3 = x - v.ic2, v1 = a1 * v.ic1 + a2 * v3, v2 = v.ic2 + a2 * v.ic1 + a3 * v3
            v.ic1 = 2 * v1 - v.ic1; v.ic2 = 2 * v2 - v.ic2
            let burst = 0.0105, env = t < burst * 3 ? exp(-t.truncatingRemainder(dividingBy: burst) / 0.0028) : 0.9 * exp(-(t - burst * 3) / (0.11 * ds))
            s = tanh(v1 * env * 2.4)
            length = burst * 3 + 0.11 * ds * 9
        case .hatClosed, .hatOpen:
            let open = index == DrumVoice.hatOpen.rawValue
            var sq = 0.0
            for (k, f) in Self.metal.enumerated() {
                let p = squarePhases[index * 8 + k] + f * fs / sampleRate
                squarePhases[index * 8 + k] = p - p.rounded(.down)
                sq += squarePhases[index * 8 + k] < 0.5 ? 1 : -1
            }
            var y = highpass(sq / 6, &v.hp1x, &v.hp1y, 7000)
            y = highpass(y, &v.hp2x, &v.hp2y, 7000)
            y += highpass(noise(&v), &v.hp3x, &v.hp3y, 6000) * 0.25
            var env = exp(-t / ((open ? 0.26 : 0.028) * ds))
            if v.choked { env *= exp(-Double(v.chokeAge) / (0.004 * sampleRate)); v.chokeAge += 1 }
            s = y * env * 1.15
            length = (open ? 0.26 : 0.028) * ds * 9
            if v.choked && v.chokeAge > Int(0.03 * sampleRate) { v.active = false }
        case .tomLow, .tomHigh:
            let low = index == DrumVoice.tomLow.rawValue
            let fEnd = (low ? 98 : 160) * fs, f = fEnd + fEnd * 0.8 * exp(-t / 0.045)
            v.phase += 2 * Double.pi * f / sampleRate
            let tau = (low ? 0.34 : 0.26) * ds, e = exp(-t / tau)
            s = tanh((sin(v.phase) * e + 0.12 * sin(2 * v.phase) * e + noise(&v) * exp(-t / 0.002) * 0.2) * 1.4) * 0.9
            length = tau * 9
        case .crash:
            var sq = 0.0
            for (k, r) in Self.wash.enumerated() {
                let p = squarePhases[index * 8 + k] + 300 * r * fs / sampleRate
                squarePhases[index * 8 + k] = p - p.rounded(.down)
                sq += squarePhases[index * 8 + k] < 0.5 ? 1 : -1
            }
            var y = highpass(sq / 8 * 0.7 + noise(&v) * 0.6, &v.hp1x, &v.hp1y, 4500)
            y = highpass(y, &v.hp2x, &v.hp2y, 3000)
            let attack = min(1, t / 0.003)
            s = y * attack * exp(-t / (0.85 * ds)) * (1 + 0.2 * sin(2 * Double.pi * 37 * t)) * 0.55
            length = 0.85 * ds * 7
        }
        v.age += 1
        if t > length || !s.isFinite { v.active = false; s = 0 }
        let gain = (0.35 + 0.65 * v.velocity) * v.level
        voices[index] = v
        return s * gain
    }
}
