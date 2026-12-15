import Foundation
import os

/// A small subtractive synthesizer: two band-limited oscillators and noise into a resonant low-pass filter,
/// two ADSR envelopes, an LFO, glide, and mono (legato) or 8-voice poly playing.
///
/// Thread model: `noteOn`/`noteOff`/`setPatch` may be called from any thread; `render` runs on the audio thread
/// and never allocates or blocks (it skips a buffer's worth of updates rather than wait on the lock).
public final class SynthEngine: @unchecked Sendable {
    public static let voiceCount = 8
    private static let block = 32                       // control-rate block: filter, LFO and pitch update this often

    private enum Stage: UInt8 { case idle, attack, decay, sustain, release }
    private struct Env { var stage = Stage.idle; var level = 0.0 }
    private struct Event { var kind: UInt8; var note: Int; var velocity: Double }   // 0 on, 1 off, 2 all off
    private struct Voice {
        var active = false, gate = false
        var note = 60, started = 0
        var velocity = 0.8
        var phase1 = 0.0, phase2 = 0.0
        var logFreq = 8.0, targetLogFreq = 8.0          // log2(Hz), so glide is a straight line in pitch
        var amp = Env(), flt = Env()
        var ic1 = 0.0, ic2 = 0.0                          // filter state
        var driftCents = 0.0                              // a little per-voice detune, the "analog" wobble
        var noise: UInt32 = 1
        var dt1 = 0.0, dt2 = 0.0                          // per-block values, computed once at each block boundary
        var a1 = 1.0, a2 = 0.0, a3 = 0.0, velGain = 0.5
    }

    public let sampleRate: Double
    private var voices = [Voice](repeating: Voice(), count: SynthEngine.voiceCount)
    private var patch = SynthPatch.initPatch.clamped()
    private var pendingPatch: SynthPatch?
    private var pendingEvents: [Event] = []
    private var scratch: [Event] = []
    private var held: [Int] = []                          // mono: notes currently held, most recent last
    private var lfoPhase = 0.0
    private var volume = 0.8
    private var blockPos = 0
    private var counter = 0
    private var rng: UInt32 = 0x1234_5678
    private let lock = OSAllocatedUnfairLock()

    // Per-block values shared by all voices.
    private var lfoValue = 0.0
    private var glideCoef = 1.0
    private var ampCoefs = EnvCoefs(), fltCoefs = EnvCoefs()

    private struct EnvCoefs { var attackInc = 1.0, decayCoef = 1.0, releaseCoef = 1.0, sustain = 1.0 }

    public init(sampleRate: Double = NT.sampleRate) {
        self.sampleRate = sampleRate
        pendingEvents.reserveCapacity(256); scratch.reserveCapacity(256); held.reserveCapacity(32)
    }

    // MARK: control (any thread)

    public func setPatch(_ p: SynthPatch) { let c = p.clamped(); lock.withLock { pendingPatch = c } }
    public func noteOn(_ note: Int, velocity: Double = 0.8) { push(Event(kind: 0, note: note, velocity: clamp(velocity, 0, 1))) }
    public func noteOff(_ note: Int) { push(Event(kind: 1, note: note, velocity: 0)) }
    public func allNotesOff() { push(Event(kind: 2, note: 0, velocity: 0)) }
    private func push(_ e: Event) { lock.withLock { pendingEvents.append(e) } }

    /// Voices that are sounding (including ones in their release tail). Safe from any thread for the UI.
    public var activeVoiceCount: Int { lock.withLock { voices.filter(\.active).count } }

    // MARK: audio thread

    /// Adds nothing to `out`: it overwrites `frames` mono samples.
    public let log = NoteLog()
    public func logHeld(_ key: Int, at time: Double) { log.record(key, 0.8, time) }
    public func render(into out: UnsafeMutablePointer<Float>, frames: Int, time: Double = 0) {
        _ = lock.withLockIfAvailable {
            if let p = pendingPatch { patch = p; pendingPatch = nil }
            if !pendingEvents.isEmpty { scratch.append(contentsOf: pendingEvents); pendingEvents.removeAll(keepingCapacity: true) }
        }
        if !scratch.isEmpty { for e in scratch { log.record(e.kind == 2 ? -1 : e.note, e.kind == 0 ? e.velocity : 0, time); handle(e) }; scratch.removeAll(keepingCapacity: true) }

        for i in 0..<frames { out[i] = 0 }
        var done = 0
        while done < frames {
            if blockPos == 0 { updateBlock() }
            let n = min(Self.block - blockPos, frames - done)
            for v in 0..<Self.voiceCount where voices[v].active { renderVoice(v, out + done, n) }
            done += n
            blockPos = (blockPos + n) % Self.block
        }
        // Master: smoothed volume and a soft clip, so stacked voices saturate like an analog mixer instead of wrapping.
        let target = patch.volume * 0.6
        for i in 0..<frames {
            volume += (target - volume) * 0.002
            let y = tanh(Double(out[i]) * volume * 1.6)
            out[i] = y.isFinite ? Float(y) : 0
        }
    }

    // MARK: notes

    private func hz(_ note: Int) -> Double { 440 * pow(2, Double(note - 69) / 12) }
    private func random01() -> Double {
        rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
        return Double(rng) / 4_294_967_296.0
    }

    private func handle(_ e: Event) {
        switch e.kind {
        case 0: patch.mono ? monoOn(e.note, e.velocity) : polyOn(e.note, e.velocity)
        case 1: patch.mono ? monoOff(e.note) : polyOff(e.note)
        default:
            held.removeAll(keepingCapacity: true)
            for i in voices.indices where voices[i].active { release(&voices[i]) }
        }
    }

    private func start(_ v: inout Voice, note: Int, velocity: Double, retrigger: Bool) {
        let wasActive = v.active
        v.note = note; v.velocity = velocity; v.gate = true; v.active = true
        counter += 1; v.started = counter
        v.targetLogFreq = log2(hz(note))
        if !wasActive || patch.glide < 0.002 || !patch.mono { v.logFreq = v.targetLogFreq }
        if retrigger {
            v.amp.stage = .attack; v.flt.stage = .attack           // attack climbs from the current level, so a stolen voice doesn't click
            if !wasActive { v.amp.level = 0; v.flt.level = 0; v.ic1 = 0; v.ic2 = 0; v.phase1 = random01(); v.phase2 = random01() }
            v.driftCents = (random01() - 0.5) * 6
            v.noise = UInt32(truncatingIfNeeded: counter &* 2_654_435_761) | 1
        }
        prepare(&v)
    }

    private func release(_ v: inout Voice) {
        v.gate = false
        if v.amp.stage != .idle { v.amp.stage = .release }
        if v.flt.stage != .idle { v.flt.stage = .release }
    }

    private func polyOn(_ note: Int, _ vel: Double) {
        let idx = voices.firstIndex { $0.active && $0.gate && $0.note == note }
            ?? voices.firstIndex { !$0.active }
            ?? voices.indices.min { voices[$0].started < voices[$1].started }!           // steal the oldest
        start(&voices[idx], note: note, velocity: vel, retrigger: true)
    }
    private func polyOff(_ note: Int) {
        for i in voices.indices where voices[i].active && voices[i].gate && voices[i].note == note { release(&voices[i]) }
    }

    private func monoOn(_ note: Int, _ vel: Double) {
        held.removeAll { $0 == note }; held.append(note)
        let legato = voices[0].active && voices[0].gate               // another key is already down: glide, don't retrigger
        start(&voices[0], note: note, velocity: vel, retrigger: !legato)
    }
    private func monoOff(_ note: Int) {
        held.removeAll { $0 == note }
        if let last = held.last { voices[0].note = last; voices[0].targetLogFreq = log2(hz(last)); if patch.glide < 0.002 { voices[0].logFreq = voices[0].targetLogFreq } }
        else if voices[0].active { release(&voices[0]) }
    }

    // MARK: DSP

    private func coefs(_ e: Envelope) -> EnvCoefs {
        EnvCoefs(attackInc: 1 / (max(e.attack, 0.001) * sampleRate),
                 decayCoef: 1 - exp(-4.6 / (max(e.decay, 0.001) * sampleRate)),
                 releaseCoef: 1 - exp(-4.6 / (max(e.release, 0.001) * sampleRate)),
                 sustain: e.sustain)
    }

    private func updateBlock() {
        ampCoefs = coefs(patch.ampEnv); fltCoefs = coefs(patch.filterEnv)
        lfoPhase += patch.lfo.rateHz * Double(Self.block) / sampleRate
        lfoPhase -= lfoPhase.rounded(.down)
        lfoValue = Self.shape(patch.lfo.wave, lfoPhase)
        glideCoef = patch.glide < 0.002 ? 1 : 1 - exp(-Double(Self.block) / (sampleRate * patch.glide / 3))
        for i in voices.indices where voices[i].active {
            voices[i].logFreq += (voices[i].targetLogFreq - voices[i].logFreq) * glideCoef
            prepare(&voices[i])
        }
    }

    /// Pitch increments and filter coefficients for one control block. Done once per block (not once per `render` call),
    /// so the sound never depends on how the host chops the audio into buffers.
    private func prepare(_ v: inout Voice) {
        let p = patch
        let mod = lfoValue * p.lfo.pitchCents + v.driftCents
        let f1 = min(sampleRate * 0.45, pow(2, v.logFreq + (Double(p.osc1.octave) * 1200 + p.osc1.detuneCents + mod) / 1200))
        let f2 = min(sampleRate * 0.45, pow(2, v.logFreq + (Double(p.osc2.octave) * 1200 + p.osc2.detuneCents + mod) / 1200))
        v.dt1 = f1 / sampleRate; v.dt2 = f2 / sampleRate

        // State-variable filter, trapezoidal integration.
        let envOct = p.filter.envAmount * v.flt.level
        let keyOct = p.filter.keyTrack * (v.logFreq - log2(261.6256))
        let cutoff = clamp(p.filter.cutoffHz * pow(2, envOct + lfoValue * p.lfo.filterOctaves + keyOct), 20, sampleRate * 0.45)
        let g = tan(Double.pi * cutoff / sampleRate)
        let k = 2 - 1.96 * p.filter.resonance                              // 2 = no resonance ... 0.04 = near self-oscillation
        v.a1 = 1 / (1 + g * (g + k)); v.a2 = g * v.a1; v.a3 = g * v.a2
        v.velGain = 0.25 + 0.75 * v.velocity
    }

    private static func shape(_ w: Waveform, _ t: Double) -> Double {
        switch w {
        case .sine: return sin(2 * .pi * t)
        case .triangle: return 4 * abs(t - 0.5) - 1
        case .saw: return 2 * t - 1
        case .square: return t < 0.5 ? 1 : -1
        }
    }

    /// Removes the discontinuity of a naive saw/square at its edges (polyBLEP), so high notes don't alias into noise.
    @inline(__always) private static func blep(_ t: Double, _ dt: Double) -> Double {
        if t < dt { let x = t / dt; return x + x - x * x - 1 }
        if t > 1 - dt { let x = (t - 1) / dt; return x * x + x + x + 1 }
        return 0
    }
    @inline(__always) private static func osc(_ w: Waveform, _ t: Double, _ dt: Double) -> Double {
        switch w {
        case .saw: return 2 * t - 1 - blep(t, dt)
        case .square: return (t < 0.5 ? 1 : -1) + blep(t, dt) - blep(t < 0.5 ? t + 0.5 : t - 0.5, dt)
        case .triangle: return 4 * abs(t - 0.5) - 1
        case .sine: return sin(2 * .pi * t)
        }
    }

    @inline(__always) private func step(_ e: inout Env, _ c: EnvCoefs) {
        switch e.stage {
        case .idle: break
        case .attack:
            e.level += c.attackInc
            if e.level >= 1 { e.level = 1; e.stage = .decay }
        case .decay:
            e.level += (c.sustain - e.level) * c.decayCoef
            if abs(e.level - c.sustain) < 1e-4 { e.level = c.sustain; e.stage = .sustain }
        case .sustain:
            e.level += (c.sustain - e.level) * c.decayCoef                    // follows the knob if you move sustain while holding a note
        case .release:
            e.level -= e.level * c.releaseCoef
            if e.level < 1e-4 { e.level = 0; e.stage = .idle }
        }
    }

    private func renderVoice(_ vi: Int, _ out: UnsafeMutablePointer<Float>, _ n: Int) {
        var v = voices[vi]
        let p = patch
        let dt1 = v.dt1, dt2 = v.dt2, a1 = v.a1, a2 = v.a2, a3 = v.a3, velGain = v.velGain

        for i in 0..<n {
            step(&v.amp, ampCoefs); step(&v.flt, fltCoefs)
            v.noise ^= v.noise << 13; v.noise ^= v.noise >> 17; v.noise ^= v.noise << 5
            let white = Double(Int32(bitPattern: v.noise)) / 2_147_483_648.0

            let x = (Self.osc(p.osc1.wave, v.phase1, dt1) * p.osc1.level
                   + Self.osc(p.osc2.wave, v.phase2, dt2) * p.osc2.level + white * p.noise) * 0.5
            let v3 = x - v.ic2
            let v1 = a1 * v.ic1 + a2 * v3
            let v2 = v.ic2 + a2 * v.ic1 + a3 * v3
            v.ic1 = 2 * v1 - v.ic1; v.ic2 = 2 * v2 - v.ic2
            out[i] += Float(v2 * v.amp.level * velGain)

            v.phase1 += dt1; v.phase1 -= v.phase1.rounded(.down)
            v.phase2 += dt2; v.phase2 -= v.phase2.rounded(.down)
        }
        if !v.ic1.isFinite || !v.ic2.isFinite { v.ic1 = 0; v.ic2 = 0 }
        if v.amp.stage == .idle { v.active = false; v.gate = false }
        voices[vi] = v
    }
}
