import XCTest
@testable import ScratchCore

final class DrumTests: XCTestCase {
    let sr = 48_000.0

    /// Renders with an explicit clock so the sequencer has a timeline to follow.
    func render(_ e: DrumEngine, from t0: Double = 0, seconds: Double, chunk: Int = 480) -> [Float] {
        var out = [Float](), buf = [Float](repeating: 0, count: chunk), done = 0
        let total = Int(seconds * sr)
        while done < total {
            let n = min(chunk, total - done)
            buf.withUnsafeMutableBufferPointer { e.render(into: $0.baseAddress!, frames: n, blockStartSeconds: t0 + Double(done) / sr) }
            out += buf[0..<n]; done += n
        }
        return out
    }
    func engine(_ kit: DrumKit = .empty) -> DrumEngine { let e = DrumEngine(sampleRate: sr); e.setKit(kit); return e }
    func hit(_ v: DrumVoice, kit: DrumKit = .empty, seconds: Double = 1.5, vel: Double = 1) -> [Float] {
        let e = engine(kit); e.trigger(v, velocity: vel); return render(e, seconds: seconds)
    }
    func rms(_ x: ArraySlice<Float>) -> Double { (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))).squareRoot() }
    func peak(_ x: ArraySlice<Float>) -> Float { x.map(abs).max() ?? 0 }
    func at(_ s: Double) -> Int { Int(s * sr) }
    func brightness(_ x: ArraySlice<Float>) -> Double {
        let a = Array(x); var d = 0.0, e = 0.0
        for i in 1..<a.count { let df = Double(a[i] - a[i - 1]); d += df * df; e += Double(a[i]) * Double(a[i]) }
        return d / max(e, 1e-12)
    }
    func freq(_ x: ArraySlice<Float>) -> Double {
        let a = Array(x); var n = 0
        for i in 1..<a.count where a[i - 1] < 0 && a[i] >= 0 { n += 1 }
        return Double(n) * sr / Double(a.count)
    }
    /// Times (seconds) where the signal's envelope rises through a threshold after at least `gap` of quiet.
    func onsets(_ x: [Float], threshold: Float = 0.02, gap: Double = 0.04) -> [Double] {
        var out: [Double] = [], quietFor = Int(gap * sr), win = 24
        for i in 0..<x.count {
            let env = x[max(0, i - win + 1)...i].map(abs).max() ?? 0
            if env > threshold { if quietFor >= Int(gap * sr) { out.append(Double(i) / sr) }; quietFor = 0 } else { quietFor += 1 }
        }
        return out
    }
    /// A kit with just one voice on the given steps.
    func solo(_ v: DrumVoice, steps: [Int], accent: Set<Int> = [], swing: Double = 0) -> DrumKit {
        var k = DrumKit.empty
        for s in steps { k.pattern[v, s] = accent.contains(s) ? 2 : 1 }
        k.swing = swing
        return k
    }

    // MARK: the sounds

    func testEveryDrumSoundsAndDiesAway() {
        let expectedSilentBy: [DrumVoice: Double] = [.kick: 3.0, .snare: 1.5, .clap: 1.3, .hatClosed: 0.5, .hatOpen: 2.5, .tomLow: 3.2, .tomHigh: 2.5, .crash: 6.5]
        for v in DrumVoice.allCases {
            let x = hit(v, seconds: expectedSilentBy[v]! + 0.3)
            XCTAssertGreaterThan(peak(x[...]), 0.15, "\(v) is audible")
            XCTAssertLessThanOrEqual(peak(x[...]), 1, "\(v) never clips")
            XCTAssertTrue(x.allSatisfy { $0.isFinite }, "\(v) is finite")
            XCTAssertLessThan(peak(x[at(expectedSilentBy[v]!)...]), 0.003, "\(v) fades to silence")
        }
    }

    func testDrumsHaveTheRightCharacter() {
        let kick = hit(.kick), snare = hit(.snare), hat = hit(.hatClosed), tom = hit(.tomLow), crash = hit(.crash)
        XCTAssertEqual(freq(kick[at(0.12)..<at(0.30)]), 48, accuracy: 10, "kick settles near its fundamental")
        XCTAssertGreaterThan(freq(kick[at(0.002)..<at(0.03)]), freq(kick[at(0.2)..<at(0.3)]) * 1.5, "kick dives in pitch")
        let bK = brightness(kick[at(0.005)..<at(0.08)]), bS = brightness(snare[at(0.005)..<at(0.08)]), bH = brightness(hat[at(0.002)..<at(0.04)])
        XCTAssertLessThan(bK, bS, "a snare is brighter than a kick"); XCTAssertLessThan(bS, bH, "a hat is brighter than a snare")
        XCTAssertEqual(freq(tom[at(0.15)..<at(0.35)]), 98, accuracy: 14, "low tom sits near 98 Hz")
        XCTAssertGreaterThan(freq(hit(.tomHigh)[at(0.15)..<at(0.3)]), freq(tom[at(0.15)..<at(0.3)]) * 1.4, "high tom is higher")
        XCTAssertGreaterThan(rms(crash[at(1.0)..<at(1.5)]), rms(hat[at(0.2)..<at(0.7)]) + 0.01, "a crash rings on long after a closed hat is gone")
    }

    func testHatsLengthAndChoke() {
        let closed = hit(.hatClosed), open = hit(.hatOpen)
        XCTAssertGreaterThan(rms(open[at(0.2)..<at(0.4)]), rms(closed[at(0.2)..<at(0.4)]) * 20, "open hat rings, closed hat does not")
        // Playing the closed hat while the open one rings cuts it off, as on a real kit.
        let ringing = engine(); ringing.trigger(.hatOpen); let free = render(ringing, seconds: 0.4)
        let choked = engine(); choked.trigger(.hatOpen); var x = render(choked, seconds: 0.03)
        choked.trigger(.hatClosed); x += render(choked, from: 0.03, seconds: 0.37)
        XCTAssertLessThan(rms(x[at(0.15)..<at(0.4)]), rms(free[at(0.15)..<at(0.4)]) * 0.15, "closed hat chokes the open hat")
    }

    func testTuneDecayAndLevelControls() {
        var k = DrumKit.empty
        k.voices[DrumVoice.kick.rawValue].tune = 12
        XCTAssertEqual(freq(hit(.kick, kit: k)[at(0.1)..<at(0.25)]), 96, accuracy: 18, "+12 semitones doubles the pitch")
        var long = DrumKit.empty, short = DrumKit.empty
        long.voices[DrumVoice.kick.rawValue].decay = 2; short.voices[DrumVoice.kick.rawValue].decay = 0.5
        XCTAssertGreaterThan(rms(hit(.kick, kit: long)[at(0.6)..<at(0.9)]), rms(hit(.kick, kit: short)[at(0.6)..<at(0.9)]) * 20, "decay stretches the kick")
        var quiet = DrumKit.empty; quiet.voices[DrumVoice.snare.rawValue].level = 0
        XCTAssertEqual(peak(hit(.snare, kit: quiet)[...]), 0, "level 0 is silent")
        var loud = DrumKit.empty, soft = DrumKit.empty
        loud.voices[DrumVoice.snare.rawValue].level = 1; soft.voices[DrumVoice.snare.rawValue].level = 0.3
        XCTAssertGreaterThan(peak(hit(.snare, kit: loud)[...]), peak(hit(.snare, kit: soft)[...]) * 2)
        XCTAssertGreaterThan(peak(hit(.snare, vel: 1)[...]), peak(hit(.snare, vel: 0.3)[...]) * 1.5, "harder hits are louder")
    }

    // MARK: the sequencer

    func testHitsLandExactlyOnTheBeat() {
        let e = engine(solo(.hatClosed, steps: [0, 4, 8, 12])); e.start(atSeconds: 0, bpm: 120)
        let o = onsets(render(e, seconds: 2.2))
        XCTAssertEqual(o.count, 5, "four hits in the bar, then the next bar starts")           // 0, .5, 1, 1.5, 2.0
        for (i, t) in o.enumerated() { XCTAssertEqual(t, Double(i) * 0.5, accuracy: 0.002, "hit \\(i)") }
    }

    func testStartTimeAndMidSongStart() {
        let a = engine(solo(.hatClosed, steps: [0, 4, 8, 12])); a.start(atSeconds: 0.7, bpm: 120)
        XCTAssertEqual(onsets(render(a, seconds: 1.5)).first ?? -1, 0.7, accuracy: 0.002, "waits for its start time")
        // Starting 0.25 s into the song at 120 BPM lands between step 0 and step 4: the next hit is step 4, 0.25 s later.
        let b = engine(solo(.hatClosed, steps: [0, 4, 8, 12])); b.start(atSeconds: 1.0, bpm: 120, timelineOffset: 0.25)
        XCTAssertEqual(onsets(render(b, from: 0.9, seconds: 1.0)).first.map { $0 + 0.9 } ?? -1, 1.25, accuracy: 0.002)
    }

    func testSwingPushesOffBeatsLate() {
        for swing in [0.0, 0.5, 1.0] {
            let e = engine(solo(.hatClosed, steps: [0, 1], swing: swing)); e.start(atSeconds: 0, bpm: 120)
            let o = onsets(render(e, seconds: 0.4), gap: 0.05)
            XCTAssertEqual(o.count, 2)
            XCTAssertEqual(o[1], 0.125 + swing * 0.125 / 3, accuracy: 0.002, "swing \\(swing)")
        }
    }

    func testAccentsAreLouderAndTempoChangeBendsTheFuture() {
        let p = engine(solo(.snare, steps: [0, 8], accent: [8])); p.start(atSeconds: 0, bpm: 120)
        let x = render(p, seconds: 1.2)
        XCTAssertGreaterThan(peak(x[at(1.0)..<at(1.2)]), peak(x[at(0)..<at(0.2)]) * 1.15, "accent hits harder")
        let t = engine(solo(.hatClosed, steps: [0, 4, 8, 12])); t.start(atSeconds: 0, bpm: 120)
        var y = render(t, seconds: 0.6)                      // hits at 0 and 0.5
        t.setBPM(60); y += render(t, from: 0.6, seconds: 3.0)  // from here a step lasts 0.25 s, so a beat 1.0 s
        let o = onsets(y)
        XCTAssertEqual(o[0], 0, accuracy: 0.002); XCTAssertEqual(o[1], 0.5, accuracy: 0.002, "the past is untouched")
        // Step 5 was already due at 0.625 s on the old clock; from there each step is 0.25 s, so step 8 lands at 1.375 s.
        XCTAssertEqual(o[2] - o[1], 0.875, accuracy: 0.003, "the next hit is where the new tempo puts it")
        XCTAssertEqual(o[3] - o[2], 1.0, accuracy: 0.003, "after the tempo change a beat lasts a second")
    }

    func testStopLeavesTailsRingingButNoNewHits() {
        let e = engine(solo(.hatOpen, steps: [0, 4, 8, 12])); e.start(atSeconds: 0, bpm: 120)
        _ = render(e, seconds: 0.6)
        e.stop()
        let after = render(e, from: 0.6, seconds: 2.0)
        XCTAssertLessThan(onsets(after, gap: 0.2).count, 2, "no new hits after stop")
        XCTAssertEqual(e.currentStep, -1)
    }

    func testBufferSizeDoesNotChangeTheSound() {
        func run(_ chunk: Int) -> [Float] { let e = engine(.hipHop); e.start(atSeconds: 0, bpm: 90); return render(e, seconds: 1.5, chunk: chunk) }
        XCTAssertEqual(run(480), run(37))
        XCTAssertEqual(run(480), run(1024))
    }

    func testFactoryPatternsArePlayable() {
        for k in DrumKit.allFactory {
            XCTAssertEqual(k, k.clamped(), "\\(k.name) is within range")
            XCTAssertEqual(try JSONDecoder().decode(DrumKit.self, from: JSONEncoder().encode(k)), k)
            XCTAssertEqual(k.pattern.cells.count, 8); XCTAssertTrue(k.pattern.cells.allSatisfy { $0.count == 16 })
            XCTAssertGreaterThan(k.pattern[.kick, 0], 0, "\\(k.name) opens on the kick")
            let e = engine(k); e.setBeatsPerBar(k.beatsPerBar); e.start(atSeconds: 0, bpm: Double(k.suggestedBPM))
            let x = render(e, seconds: 4)
            XCTAssertGreaterThan(rms(x[at(0.5)...]), 0.03, "\\(k.name) is audible")
            XCTAssertLessThanOrEqual(peak(x[...]), 1)
        }
        XCTAssertGreaterThan(DrumKit.rock.pattern[.snare, 4], 0); XCTAssertGreaterThan(DrumKit.rock.pattern[.snare, 12], 0)    // backbeat
        XCTAssertTrue(DrumKit.empty.isPatternEmpty()); XCTAssertFalse(DrumKit.rock.isPatternEmpty())
    }

    func testPatternEditingAndParsing() {
        var p = DrumPattern(rows: ["x.X.", "....", "extra"])
        XCTAssertEqual([p[.kick, 0], p[.kick, 1], p[.kick, 2], p[.kick, 3]], [1, 0, 2, 0])
        XCTAssertEqual(p[.clap, 0], 0, "unparsable characters are rests")
        p.cycle(.snare, 5); XCTAssertEqual(p[.snare, 5], 1)
        p.cycle(.snare, 5); XCTAssertEqual(p[.snare, 5], 0, "rest, hit, rest")
        p.cycle(.kick, 2); XCTAssertEqual(p[.kick, 2], 0)
        var damaged = DrumKit.rock; damaged.voices = [DrumVoiceSettings(tune: 99, decay: -4, level: 9)]; damaged.swing = 7; damaged.volume = -1
        let c = damaged.clamped()
        XCTAssertEqual(c.voices.count, 8); XCTAssertEqual(c.voices[0].tune, 12); XCTAssertEqual(c.voices[0].decay, 0.4); XCTAssertEqual(c.voices[0].level, 1)
        XCTAssertEqual(c.swing, 1); XCTAssertEqual(c.volume, 0)
    }

    func testSurvivesAbuse() {
        var rng = SystemRandomNumberGenerator()
        let e = DrumEngine(sampleRate: sr); var clock = 0.0
        for round in 0..<40 {
            var k = DrumKit.rock
            k.voices = (0..<8).map { _ in DrumVoiceSettings(tune: .random(in: -20...20, using: &rng), decay: .random(in: -1...4, using: &rng), level: .random(in: -0.5...1.5, using: &rng)) }
            k.swing = .random(in: -1...2, using: &rng); k.volume = .random(in: 0...1.5, using: &rng)
            for s in 0..<16 { for v in 0..<8 { k.pattern.cells[v][s] = UInt8.random(in: 0...2, using: &rng) } }
            e.setKit(k)
            if Bool.random(using: &rng) { e.start(atSeconds: clock + .random(in: 0...0.3, using: &rng), bpm: .random(in: 10...400, using: &rng), timelineOffset: .random(in: 0...5, using: &rng)) }
            if round % 7 == 0 { e.stop() }
            e.setBPM(.random(in: 20...300, using: &rng))
            for _ in 0..<Int.random(in: 0...10, using: &rng) { e.trigger(DrumVoice.allCases.randomElement()!, velocity: .random(in: -1...2, using: &rng)) }
            let x = render(e, from: clock, seconds: 0.15, chunk: .random(in: 1...900, using: &rng)); clock += 0.15
            XCTAssertTrue(x.allSatisfy { $0.isFinite && abs($0) <= 1 }, "round \(round)")
        }
    }

    // MARK: 3/4

    func testThreeFourBarIsTwelveStepsLong() {
        func barLength(beats: Int) -> [Double] {
            let e = engine(solo(.hatClosed, steps: [0])); e.setBeatsPerBar(beats); e.start(atSeconds: 0, bpm: 120)   // a step lasts 0.125 s
            return onsets(render(e, seconds: 4.4))
        }
        let four = barLength(beats: 4), three = barLength(beats: 3)
        XCTAssertEqual(four.count, 3); XCTAssertEqual(three.count, 3)
        for (i, t) in four.enumerated() { XCTAssertEqual(t, Double(i) * 2.0, accuracy: 0.002, "4/4 bar is 2.0 s") }
        for (i, t) in three.enumerated() { XCTAssertEqual(t, Double(i) * 1.5, accuracy: 0.002, "3/4 bar is 1.5 s") }
    }

    func testThreeFourIgnoresStepsBeyondTheBarButKeepsThem() {
        var k = solo(.hatClosed, steps: [0]); k.pattern[.hatClosed, 13] = 1                 // a 4/4-only hit
        let a = engine(k); a.setBeatsPerBar(3); a.start(atSeconds: 0, bpm: 120)
        XCTAssertEqual(onsets(render(a, seconds: 3.1)).count, 3, "3/4 plays only the first 12 steps")
        let b = engine(k); b.setBeatsPerBar(4); b.start(atSeconds: 0, bpm: 120)
        let o = onsets(render(b, seconds: 2.0))
        XCTAssertEqual(o.count, 2); XCTAssertEqual(o[1], 13 * 0.125, accuracy: 0.002, "the 4/4 hit was never lost")
    }

    func testThreeFourDownbeatAndMidSongStart() {
        var k = DrumKit.empty; k.pattern[.kick, 0] = 2; k.pattern[.hatClosed, 4] = 1; k.pattern[.hatClosed, 8] = 1
        // Starting exactly one 3/4 bar (1.5 s) into the song must land on beat 1 immediately.
        let e = engine(k); e.setBeatsPerBar(3); e.start(atSeconds: 2.0, bpm: 120, timelineOffset: 1.5)
        let x = render(e, from: 1.9, seconds: 1.0)
        XCTAssertEqual(onsets(x).first.map { $0 + 1.9 } ?? -1, 2.0, accuracy: 0.002, "bar 2 starts on the kick")
        XCTAssertGreaterThan(peak(x[at(0.1)..<at(0.4)]), 0.2)
    }

    func testMeterChangeWhileRunningKeepsTimeAndStaysFinite() {
        let e = engine(.rock); e.start(atSeconds: 0, bpm: 120)
        var x = render(e, seconds: 1.0)
        e.setBeatsPerBar(3); x += render(e, from: 1.0, seconds: 2.0)
        e.setBeatsPerBar(4); x += render(e, from: 3.0, seconds: 2.0)
        XCTAssertTrue(x.allSatisfy { $0.isFinite && abs($0) <= 1 })
        XCTAssertGreaterThan(rms(x[at(3.0)...]), 0.03, "keeps playing after switching back")
    }

    func testThreeFourPresetsAreWrittenForThreeBeats() {
        XCTAssertEqual(DrumKit.factory34.map(\.beatsPerBar), [3, 3, 3])
        XCTAssertEqual(DrumKit.factory.map(\.beatsPerBar), [4, 4, 4, 4])
        XCTAssertEqual(DrumKit.factory(forBeats: 3).count, 3); XCTAssertEqual(DrumKit.factory(forBeats: 4).count, 4)
        for k in DrumKit.factory34 {
            for v in 0..<8 { for s in 12..<16 { XCTAssertEqual(k.pattern.cells[v][s], 0, "\(k.name) uses only the 12 steps of its bar") } }
            XCTAssertGreaterThan(k.pattern[.kick, 0], 0, "\(k.name) lands on the downbeat")
        }
    }
}


extension DrumTests {
    func testFreshDrumsAndStroke() {
        let blank = DrumKit.rock.withoutPattern()
        XCTAssertTrue(blank.isPatternEmpty())
        XCTAssertEqual(blank.voices,DrumKit.rock.voices)
        var brush = DrumStroke()
        XCTAssertEqual(brush.visit(.init(0,0),occupied:false).count,1)
        XCTAssertEqual(brush.visit(.init(0,15),occupied:true).map(\.column),Array(1...15))
        XCTAssertTrue(brush.adding)
        XCTAssertTrue(brush.visit(.init(0,0),occupied:true).isEmpty)
        brush = DrumStroke()
        _ = brush.visit(.init(7,11),occupied:true)
        XCTAssertEqual(brush.visit(.init(0,11),occupied:false).map(\.row),Array((0...6).reversed()))
        XCTAssertFalse(brush.adding)
    }
}
