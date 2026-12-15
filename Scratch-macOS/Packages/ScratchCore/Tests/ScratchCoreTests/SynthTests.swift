import XCTest
@testable import ScratchCore

final class SynthTests: XCTestCase {
    let sr = 48_000.0

    /// A bare sine through an open filter with a flat envelope: the simplest thing to measure.
    func sinePatch(octave: Int = 0) -> SynthPatch {
        SynthPatch(name: "T", mono: false, glide: 0,
                   osc1: OscSettings(wave: .sine, octave: octave), osc2: OscSettings(wave: .sine, level: 0),
                   filter: FilterSettings(cutoffHz: 20_000, resonance: 0, envAmount: 0),
                   filterEnv: Envelope(attack: 0.001, decay: 0.1, sustain: 1, release: 0.1),
                   ampEnv: Envelope(attack: 0.001, decay: 0.1, sustain: 1, release: 0.1),
                   lfo: LFOSettings(rateHz: 5), volume: 1)
    }

    func render(_ e: SynthEngine, seconds: Double, chunk: Int = 480) -> [Float] {
        var out = [Float](), buf = [Float](repeating: 0, count: chunk), left = Int(seconds * sr)
        while left > 0 {
            let n = min(chunk, left)
            buf.withUnsafeMutableBufferPointer { e.render(into: $0.baseAddress!, frames: n) }
            out += buf[0..<n]; left -= n
        }
        return out
    }
    func rms(_ x: ArraySlice<Float>) -> Double { (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))).squareRoot() }
    func peak(_ x: ArraySlice<Float>) -> Float { x.map(abs).max() ?? 0 }
    /// Estimated frequency from upward zero crossings.
    func freq(_ x: ArraySlice<Float>) -> Double {
        var n = 0; let a = Array(x)
        for i in 1..<a.count where a[i - 1] < 0 && a[i] >= 0 { n += 1 }
        return Double(n) * sr / Double(a.count)
    }
    /// Brightness: energy of the sample-to-sample difference relative to the signal.
    func brightness(_ x: ArraySlice<Float>) -> Double {
        let a = Array(x); var d = 0.0, s = 0.0
        for i in 1..<a.count { let df = Double(a[i] - a[i - 1]); d += df * df; s += Double(a[i]) * Double(a[i]) }
        return d / max(s, 1e-12)
    }
    func makeEngine(_ p: SynthPatch) -> SynthEngine { let e = SynthEngine(sampleRate: sr); e.setPatch(p); return e }

    func testSilentWithoutNotes() {
        let out = render(makeEngine(.initPatch), seconds: 0.2)
        XCTAssertEqual(out.map(abs).max(), 0)
    }

    func testPitchIsRight() {
        for (note, hz) in [(69, 440.0), (57, 220.0), (45, 110.0), (81, 880.0)] {
            let e = makeEngine(sinePatch()); e.noteOn(note)
            let x = render(e, seconds: 1)[4800...]
            XCTAssertEqual(freq(x), hz, accuracy: hz * 0.01 + 1, "note \(note)")
        }
    }

    func testOctaveAndDetuneShiftPitch() {
        let up = makeEngine(sinePatch(octave: 1)); up.noteOn(57)
        XCTAssertEqual(freq(render(up, seconds: 1)[4800...]), 440, accuracy: 4)
        var p = sinePatch(); p.osc1.detuneCents = 100                      // the knob's maximum: one semitone up
        let det = makeEngine(p); det.noteOn(57)
        XCTAssertEqual(freq(render(det, seconds: 1)[4800...]), 220 * pow(2, 100.0 / 1200), accuracy: 3)
        p.osc1.detuneCents = 1200                                          // anything beyond is clamped, never trusted
        let wild = makeEngine(p); wild.noteOn(57)
        XCTAssertEqual(freq(render(wild, seconds: 1)[4800...]), 220 * pow(2, 100.0 / 1200), accuracy: 3)
    }

    func testEnvelopeAttackSustainRelease() {
        var p = sinePatch(); p.ampEnv = Envelope(attack: 0.3, decay: 0.05, sustain: 0.5, release: 0.2)
        let e = makeEngine(p); e.noteOn(69, velocity: 1)
        let held = render(e, seconds: 1.0)
        XCTAssertLessThan(peak(held[0..<480]), peak(held[Int(0.5 * sr)..<Int(0.6 * sr)]) * 0.5, "starts quiet and rises")
        let sustainPeak = peak(held[Int(0.8 * sr)...]), early = peak(held[Int(0.28 * sr)..<Int(0.32 * sr)])
        XCTAssertLessThan(sustainPeak, early, "decays from the attack peak down to sustain")
        XCTAssertEqual(Double(sustainPeak) / Double(early), 0.5, accuracy: 0.1, "settles at the sustain level")
        e.noteOff(69)
        let tail = render(e, seconds: 1.0)
        XCTAssertGreaterThan(peak(tail[0..<480]), 0.05)
        XCTAssertLessThan(peak(tail[Int(0.9 * sr)...]), 0.001, "release fades to silence")
        XCTAssertEqual(e.activeVoiceCount, 0, "finished voices are freed")
    }

    func testFilterClosesTheSound() {
        var p = SynthPatch.initPatch; p.filter.resonance = 0
        p.filter.cutoffHz = 9000; let open = makeEngine(p); open.noteOn(48)
        p.filter.cutoffHz = 300;  let shut = makeEngine(p); shut.noteOn(48)
        let b1 = brightness(render(open, seconds: 0.5)[4800...]), b2 = brightness(render(shut, seconds: 0.5)[4800...])
        XCTAssertGreaterThan(b1, b2 * 5, "a 300 Hz cutoff is far duller than 9 kHz")
    }

    func testFilterEnvelopeSweepsTheCutoff() {
        var p = SynthPatch.initPatch
        p.filter = FilterSettings(cutoffHz: 200, resonance: 0.1, envAmount: 4)
        p.filterEnv = Envelope(attack: 0.001, decay: 0.15, sustain: 0, release: 0.1)
        p.ampEnv = Envelope(attack: 0.001, decay: 0.5, sustain: 1, release: 0.1)
        let e = makeEngine(p); e.noteOn(48)
        let x = render(e, seconds: 0.8)
        XCTAssertGreaterThan(brightness(x[480..<2400]), brightness(x[Int(0.6 * sr)...]) * 3, "bright at the start, dull after the envelope decays")
    }

    func testResonanceStaysStableAndFinite() {
        var p = SynthPatch.initPatch; p.filter = FilterSettings(cutoffHz: 1000, resonance: 1, envAmount: 6)
        p.lfo = LFOSettings(rateHz: 30, wave: .square, pitchCents: 200, filterOctaves: 4)
        let e = makeEngine(p); for n in [36, 48, 60, 72, 84, 96] { e.noteOn(n) }
        let x = render(e, seconds: 1)
        XCTAssertTrue(x.allSatisfy { $0.isFinite })
        XCTAssertLessThanOrEqual(peak(x[...]), 1)
    }

    func testPolyphonyAndVoiceStealing() {
        let e = makeEngine(.pad)
        for n in [60, 64, 67] { e.noteOn(n) }
        _ = render(e, seconds: 0.05)
        XCTAssertEqual(e.activeVoiceCount, 3)
        for n in 40..<60 { e.noteOn(n) }                 // far more than 8
        let x = render(e, seconds: 0.2)
        XCTAssertEqual(e.activeVoiceCount, SynthEngine.voiceCount)
        XCTAssertTrue(x.allSatisfy { $0.isFinite && abs($0) <= 1 })
    }

    func testMonoIsLegatoAndFallsBackToTheHeldNote() {
        var p = sinePatch(); p.mono = true
        let e = makeEngine(p)
        e.noteOn(57); _ = render(e, seconds: 0.2)
        e.noteOn(69)                                      // second key while the first is down
        XCTAssertEqual(freq(render(e, seconds: 0.5)[4800...]), 440, accuracy: 5)
        XCTAssertEqual(e.activeVoiceCount, 1)
        e.noteOff(69)                                     // release the top note: back to the one still held
        XCTAssertEqual(freq(render(e, seconds: 0.5)[4800...]), 220, accuracy: 3)
        e.noteOff(57); _ = render(e, seconds: 0.5)
        XCTAssertEqual(e.activeVoiceCount, 0)
    }

    func testGlideSlidesBetweenNotes() {
        var p = sinePatch(); p.mono = true; p.glide = 0.5
        let e = makeEngine(p)
        e.noteOn(57); _ = render(e, seconds: 0.1)
        e.noteOn(69)
        let early = freq(render(e, seconds: 0.1)[...]), later = freq(render(e, seconds: 1.5)[Int(1.0 * sr)...])
        XCTAssertGreaterThan(early, 225); XCTAssertLessThan(early, 420)       // still on its way up
        XCTAssertEqual(later, 440, accuracy: 5)                              // arrived
    }

    func testLFOVibratoWidensThePitch() {
        var p = sinePatch(); p.lfo = LFOSettings(rateHz: 6, pitchCents: 100)
        let e = makeEngine(p); e.noteOn(69)
        let x = render(e, seconds: 1)
        // Count cycles in short windows: with ±100 cents the frequency visibly moves between windows.
        let f = stride(from: 4800, to: 40_000, by: 4800).map { freq(x[$0..<($0 + 4800)]) }
        XCTAssertGreaterThan((f.max() ?? 0) - (f.min() ?? 0), 15)
    }

    func testChunkSizeDoesNotChangeTheSound() {
        let a = makeEngine(.lead), b = makeEngine(.lead)
        a.noteOn(60); b.noteOn(60)
        XCTAssertEqual(render(a, seconds: 0.5, chunk: 480), render(b, seconds: 0.5, chunk: 37))
    }

    func testDeterministic() {
        func run() -> [Float] { let e = makeEngine(.pad); e.noteOn(60); e.noteOn(64); return render(e, seconds: 0.3) }
        XCTAssertEqual(run(), run())
    }

    func testAllFactoryPresetsAreValidAndAudible() throws {
        for p in SynthPatch.factory {
            XCTAssertEqual(p, p.clamped(), "\(p.name) is inside the safe ranges")
            XCTAssertEqual(try JSONDecoder().decode(SynthPatch.self, from: JSONEncoder().encode(p)), p)
            let e = makeEngine(p); e.noteOn(48)
            let x = render(e, seconds: 1.5)
            XCTAssertGreaterThan(rms(x[Int(0.5 * sr)...]), 0.01, "\(p.name) makes sound")
            XCTAssertTrue(x.allSatisfy { $0.isFinite && abs($0) <= 1 })
        }
    }

    func testPresetsBehaveLikeTheirNames() {
        func spectrum(_ p: SynthPatch, note: Int) -> (freq: Double, bright: Double) {
            let e = makeEngine(p); e.noteOn(note); let x = render(e, seconds: 1.0)[Int(0.4 * sr)...]
            return (freq(x), brightness(x))
        }
        XCTAssertTrue(SynthPatch.lead.mono && SynthPatch.bass.mono && !SynthPatch.pad.mono)
        XCTAssertGreaterThan(SynthPatch.pad.ampEnv.attack, 0.5, "pads swell in")
        XCTAssertLessThan(SynthPatch.bass.ampEnv.attack, 0.01, "bass speaks immediately")
        let bass = makeEngine(.bass); bass.noteOn(36); let bx = render(bass, seconds: 0.6)
        XCTAssertLessThan(freq(bx[Int(0.3 * sr)...]), 120, "bass sits low")
        let lead = makeEngine(.lead); lead.noteOn(72); let lx = render(lead, seconds: 0.6)
        XCTAssertGreaterThan(freq(lx[Int(0.3 * sr)...]), 400, "lead sits high")
        XCTAssertLessThan(peak(render(makeEngine(.pad).self.noteOnReturning(60), seconds: 0.1)[...]), 0.05, "pad is still quiet 100 ms in")
    }

    func testPatchClampingAndRanges() {
        var p = SynthPatch.initPatch
        p.filter.cutoffHz = -5; p.filter.resonance = 9; p.ampEnv.attack = 0; p.osc1.octave = 40; p.volume = 50; p.glide = -1
        let c = p.clamped()
        XCTAssertEqual(c.filter.cutoffHz, 20); XCTAssertEqual(c.filter.resonance, 1); XCTAssertEqual(c.ampEnv.attack, 0.001)
        XCTAssertEqual(c.osc1.octave, 3); XCTAssertEqual(c.volume, 1); XCTAssertEqual(c.glide, 0)
        for r in [SynthRanges.cutoff, SynthRanges.time, SynthRanges.glide, SynthRanges.vibrato, SynthRanges.detune, SynthRanges.lfoRate] {
            for n in stride(from: 0.0, through: 1.0, by: 0.1) { XCTAssertEqual(r.normalized(r.value(n)), n, accuracy: 1e-9) }
            XCTAssertEqual(r.value(0), r.min, accuracy: 1e-9); XCTAssertEqual(r.value(1), r.max, accuracy: 1e-9)
        }
        XCTAssertEqual(SynthRanges.cutoff.value(0.5), (20.0 * 20_000.0).squareRoot(), accuracy: 1e-6)     // exponential: halfway is the geometric mean
    }

    func testEngineSurvivesRandomAbuse() {
        var rng = SystemRandomNumberGenerator()
        let e = SynthEngine(sampleRate: sr)
        for round in 0..<40 {
            var p = SynthPatch.initPatch
            p.mono = Bool.random(using: &rng); p.glide = Double.random(in: 0...2, using: &rng)
            p.filter = FilterSettings(cutoffHz: Double.random(in: 1...30_000, using: &rng), resonance: Double.random(in: 0...1.5, using: &rng),
                                      envAmount: Double.random(in: 0...8, using: &rng), keyTrack: Double.random(in: 0...1, using: &rng))
            p.lfo = LFOSettings(rateHz: Double.random(in: 0...50, using: &rng), wave: Waveform.allCases.randomElement()!, pitchCents: Double.random(in: 0...400, using: &rng), filterOctaves: Double.random(in: 0...6, using: &rng))
            p.osc1 = OscSettings(wave: Waveform.allCases.randomElement()!, octave: Int.random(in: -5...5, using: &rng), detuneCents: Double.random(in: -200...200, using: &rng), level: Double.random(in: 0...1, using: &rng))
            p.noise = Double.random(in: 0...1, using: &rng)
            e.setPatch(p)
            for _ in 0..<Int.random(in: 0...6, using: &rng) { e.noteOn(Int.random(in: 0...127, using: &rng), velocity: Double.random(in: 0...1, using: &rng)) }
            if round % 5 == 0 { e.allNotesOff() }
            if round % 3 == 0 { e.noteOff(Int.random(in: 0...127, using: &rng)) }
            let x = render(e, seconds: 0.1, chunk: Int.random(in: 1...700, using: &rng))
            XCTAssertTrue(x.allSatisfy { $0.isFinite && abs($0) <= 1 }, "round \(round)")
        }
    }
}

private extension SynthEngine { func noteOnReturning(_ n: Int) -> SynthEngine { noteOn(n); return self } }

final class KeyRouterTests: XCTestCase {
    func route(_ k: UInt16, _ ch: String? = nil, menu: Bool = false, rep: Bool = false, synth: Bool, drums: Bool = false) -> KeyAction {
        KeyRouter.route(keyCode: k, character: ch, hasMenuModifier: menu, isRepeat: rep, synthOpen: synth, drumsOpen: drums)
    }

    /// The reason this exists: any plain key that comes back as `.passThrough` reaches the system and beeps.
    func testNoPlainKeyEverLeaksToTheSystem() {
        for (synth, drums) in [(true, false), (false, true), (false, false)] {
            for code in UInt16(0)...127 {
                for rep in [false, true] {
                    XCTAssertNotEqual(route(code, "x", rep: rep, synth: synth, drums: drums), .passThrough, "key \(code) synth=\(synth) drums=\(drums) repeat=\(rep)")
                    XCTAssertNotEqual(route(code, nil, rep: rep, synth: synth, drums: drums), .passThrough, "key \(code) with no character")
                }
            }
        }
    }

    func testMenuShortcutsStillReachTheMenuBar() {
        for code in UInt16(0)...127 { XCTAssertEqual(route(code, "s", menu: true, synth: true), .passThrough) }
    }

    func testPianoKeysPlayNotesOnlyWhenTheSynthIsOpen() {
        XCTAssertEqual(route(0, "a", synth: true), .note(semitone: 0))       // A = C
        XCTAssertEqual(route(13, "w", synth: true), .note(semitone: 1))      // W = C#
        XCTAssertEqual(route(38, "j", synth: true), .note(semitone: 11))     // J = B
        XCTAssertEqual(route(40, "k", synth: true), .note(semitone: 12))     // K = the next C
        XCTAssertEqual(route(0, "a", synth: false), .consume)                // closed: swallowed, silent, no beep
        XCTAssertEqual(Set(KeyRouter.pianoKeys.values).count, KeyRouter.pianoKeys.count, "no two keys play the same note")
        XCTAssertEqual(KeyRouter.pianoKeys.values.sorted(), Array(0...16), "a contiguous run from C up past the next octave")
    }

    func testHeldKeysDoNotRetrigger() {
        XCTAssertEqual(route(0, "a", rep: true, synth: true), .consume)
        XCTAssertEqual(route(49, " ", rep: true, synth: false), .consume)    // holding Space must not flip play/pause
        XCTAssertEqual(route(15, "r", rep: true, synth: false), .consume)    // or toggle record
    }

    func testTransportAndOtherShortcuts() {
        XCTAssertEqual(route(49, " ", synth: true), .playPause)
        XCTAssertEqual(route(15, "r", synth: true), .record)                 // R is not a piano key, so recording works while playing
        XCTAssertEqual(route(36, "\r", synth: true), .rewind)
        XCTAssertEqual(route(48, "\t", synth: true), .toggleSynth)
        XCTAssertEqual(route(48, "\t", synth: false, drums: true), .toggleSynth, "Tab always means the synth, whatever is open")
        XCTAssertEqual(route(6, "z", synth: true), .octaveDown)
        XCTAssertEqual(route(7, "x", synth: true), .octaveUp)
        XCTAssertEqual(route(6, "z", synth: false), .consume)
        XCTAssertEqual(route(18, "1", synth: true), .arm(1))
        XCTAssertEqual(route(29, "0", synth: false), .arm(0))
        XCTAssertEqual(route(11, "b", synth: true), .consume)                // an unmapped letter: swallowed
    }

    func testDrumPadsReplaceTheKeyboardWhileTheDrumsAreOpen() {
        let expected: [(UInt16, Int)] = [(0, 0), (1, 1), (2, 2), (3, 3), (5, 4), (4, 5), (38, 6), (40, 7)]      // A S D F G H J K
        for (code, pad) in expected { XCTAssertEqual(route(code, "x", synth: false, drums: true), .pad(pad)) }
        XCTAssertEqual(route(0, "a", synth: false, drums: false), .consume, "closed: swallowed, no beep")
        XCTAssertEqual(route(13, "w", synth: false, drums: true), .consume, "the piano's black keys do nothing on a drum machine")
        XCTAssertEqual(route(0, "a", rep: true, synth: false, drums: true), .consume, "a held pad does not machine-gun")
        XCTAssertEqual(Set(KeyRouter.padKeys.values), Set(0..<DrumVoice.allCases.count), "every drum has exactly one key")
        XCTAssertEqual(route(15, "r", synth: false, drums: true), .record, "R still records while you play pads")
        XCTAssertEqual(route(49, " ", synth: false, drums: true), .playPause)
    }

    func testCapsLockTogglesOncePerChange() {
        var t = CapsLockTracker(initial: false)
        XCTAssertTrue(t.changed(to: true), "lock turned on")
        XCTAssertFalse(t.changed(to: true), "a repeated report of the same state is not a new press")
        XCTAssertTrue(t.changed(to: false), "lock turned off")
        XCTAssertFalse(t.changed(to: false))
        var already = CapsLockTracker(initial: true)                          // the app starts with Caps Lock already on
        XCTAssertFalse(already.changed(to: true), "starting with the lock on must not open the drums by itself")
        XCTAssertTrue(already.changed(to: false))
    }
}

