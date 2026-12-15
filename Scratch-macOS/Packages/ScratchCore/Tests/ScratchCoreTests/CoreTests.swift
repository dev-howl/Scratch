import XCTest
@testable import ScratchCore

struct L: MuteSolo, Identifiable { let id = UUID(); var isMuted = false; var isSolo = false }

final class CoreTests: XCTestCase {
    func testFormatTime() {
        XCTAssertEqual(formatTime(0), "00:00.0")
        XCTAssertEqual(formatTime(8.04), "00:08.0")
        XCTAssertEqual(formatTime(65.37), "01:05.3")
        XCTAssertEqual(formatTime(-3), "00:00.0")
        XCTAssertEqual(formatTime(.nan), "00:00.0")
    }

    func testTapTempo() {
        XCTAssertNil(bpmFromTaps([0]))
        XCTAssertEqual(bpmFromTaps([0, 625, 1250, 1875]), 96)          // 625 ms apart = 96 BPM
        XCTAssertEqual(bpmFromTaps([0, 100]), 240)                      // too fast: clamp
        XCTAssertEqual(bpmFromTaps([0, 5000]), 40)                      // too slow: clamp
        XCTAssertEqual(bpmFromTaps([0, 100, 700, 1300, 1900, 2500, 3100, 3700]), 100)   // only the last 6 intervals count
        XCTAssertNil(bpmFromTaps([5, 5]))                               // zero interval is not a tempo
    }

    func testWavHeaderAndSamples() {
        let d = encodeWav24([0, 1, -1, 0.5], sampleRate: 48_000)
        XCTAssertEqual(d.count, 44 + 12)
        XCTAssertEqual(String(decoding: d[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: d[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(String(decoding: d[36..<40], as: UTF8.self), "data")
        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        XCTAssertEqual(u16(22), 1); XCTAssertEqual(u32(24), 48_000); XCTAssertEqual(u16(34), 24); XCTAssertEqual(u32(40), 12)
        func i24(_ o: Int) -> Int { let x = Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16; return x & 0x800000 != 0 ? x - 0x1000000 : x }
        XCTAssertEqual([i24(44), i24(47), i24(50), i24(53)], [0, 8_388_607, -8_388_608, 4_194_304])
    }

    func testPeaks() {
        var data = [Float](repeating: 0, count: 48_000)
        data[4800] = 0.8; data[4801] = -0.9
        let p = computePeaks(data)
        XCTAssertEqual(p.count, 100)
        XCTAssertEqual(p[10], 0.9, accuracy: 1e-6)
        XCTAssertGreaterThan(peakRange(p, 0.09, 0.12), 0.89)
        XCTAssertEqual(peakRange(p, 0.5, 0.6), 0)
        XCTAssertEqual(peakRange(p, 5, 6), 0)          // beyond the end is silent, not a crash
    }

    func testMixAndPad() {
        let m = mixDown([[0.2, 0.2], [0.3, 0.1]], frames: 2)
        XCTAssertEqual(m[0], 0.5, accuracy: 1e-6); XCTAssertEqual(m[1], 0.3, accuracy: 1e-6)
        XCTAssertEqual(mixDown([[0.9], [0.9]], frames: 1)[0], 0.98, accuracy: 1e-6)   // only limits when it would clip
        XCTAssertEqual(padTo([1, 1], frames: 5), [1, 1, 0, 0, 0])
        XCTAssertEqual(padTo([1, 2, 3], frames: 2).count, 2)
    }

    func testFilenames() {
        XCTAssertEqual(stemFilename(project: "Demo", bpm: 96, n: 1), "Demo_96bpm_Layer1.wav")
        XCTAssertEqual(stemFilename(project: "SUNSHINE_DEMO_01", bpm: nil, n: 2), "SUNSHINE_DEMO_01_Layer2.wav")
        XCTAssertEqual(stemFilename(project: "my song!? v2", bpm: 120, n: 3), "my_song_v2_120bpm_Layer3.wav")
        XCTAssertEqual(stemFilename(project: "", bpm: nil, n: 1), "SCRATCH_Layer1.wav")
    }

    func testExportPlan() {
        let a = UUID(), b = UUID(), c = UUID()
        let layers = [ExportLayerInfo(id: a, name: "GUITAR", muted: false, duration: 8),
                      ExportLayerInfo(id: b, name: "VOCAL", muted: true, duration: 20),     // muted: must not stretch the stems
                      ExportLayerInfo(id: c, name: "KEYS", muted: false, duration: 5)]
        let p = exportPlan(layers: layers, project: "Demo", bpm: 96)
        XCTAssertEqual(p.items.map(\.file), ["Demo_96bpm_Layer1.wav", "Demo_96bpm_Layer2.wav", "Demo_96bpm_Layer3.wav"])
        XCTAssertEqual(p.items.map(\.included), [true, false, true])
        XCTAssertEqual(p.frames, 8 * 48_000)
        XCTAssertEqual(p.fileCount, 3)                                                       // 2 stems + Full_Mix
        let none = exportPlan(layers: [ExportLayerInfo(id: a, name: "A", muted: true, duration: 3)], project: "D", bpm: nil)
        XCTAssertFalse(none.mixIncluded); XCTAssertEqual(none.fileCount, 0)
        XCTAssertEqual(exportPlan(layers: [], project: "D", bpm: nil).frames, 0)
    }

    func testTimelineAndBeats() {
        XCTAssertEqual(viewDuration(forMax: 0), 16); XCTAssertEqual(viewDuration(forMax: 13.9), 16)
        XCTAssertEqual(viewDuration(forMax: 14.1), 24); XCTAssertEqual(viewDuration(forMax: 30), 32)
        let beat = 0.5
        XCTAssertEqual(firstBeatIndex(startPos: 0, beat: beat), 0)
        XCTAssertEqual(firstBeatIndex(startPos: 0.5, beat: beat), 1)
        XCTAssertEqual(firstBeatIndex(startPos: 0.51, beat: beat), 2)
        XCTAssertEqual(beatOffset(index: 2, beat: beat, startPos: 0.51), 0.49, accuracy: 1e-9)
    }

    func testDeleteStack() {
        var s = DeleteStack<L>()
        let x = L(), y = L()
        s.push(x, index: 1, at: 1); s.push(y, index: 2, at: 2)
        XCTAssertEqual(s.count, 2)
        let u = s.undo()
        XCTAssertEqual(u?.item.id, y.id); XCTAssertEqual(u?.index, 2)
        s.drop(x.id)                                              // 5 s window expired
        XCTAssertNil(s.undo())
    }

    func testSoloBeatsMute() {
        var a = L(), b = L(isMuted: true), c = L()
        func heard(_ ls: [L]) -> [Bool] { ls.map { isAudible($0, in: ls) } }
        XCTAssertEqual(heard([a, b, c]), [true, false, true])
        b.isSolo = true; XCTAssertEqual(heard([a, b, c]), [false, true, false])     // soloing a muted layer lets you hear it
        a.isSolo = true; XCTAssertEqual(heard([a, b, c]), [true, true, false])
        a.isSolo = false; b.isSolo = false; XCTAssertEqual(heard([a, b, c]), [true, false, true])
    }

    func testSynthIsDeterministicAndAudible() {
        for m in SynthMode.allCases {
            XCTAssertTrue((0..<32).contains { Synth.step(m, $0) != nil }, "\(m) plays at least one note")
            let a = Synth.render(mode: m, bpm: 96, startFrame: 0, count: 48_000)
            XCTAssertEqual(a, Synth.render(mode: m, bpm: 96, startFrame: 0, count: 48_000))
            XCTAssertGreaterThan(a.map(abs).max() ?? 0, 0.02, "\(m) is audible")
            XCTAssertLessThanOrEqual(a.map(abs).max() ?? 0, 1)
        }
        XCTAssertEqual(Synth.hz(69), 440, accuracy: 1e-9)
    }

    /// Rendering in chunks must equal rendering in one go, or live monitoring and the stored take would differ.
    func testSynthChunksMatchWhole() {
        let whole = Synth.render(mode: .pluck, bpm: 100, startFrame: 0, count: 30_000)
        let parts = Synth.render(mode: .pluck, bpm: 100, startFrame: 0, count: 11_111)
            + Synth.render(mode: .pluck, bpm: 100, startFrame: 11_111, count: 18_889)
        XCTAssertEqual(whole, parts)
    }

    // MARK: pan

    func testPanLawIsEqualPower() {
        let c = panGains(0), l = panGains(-1), r = panGains(1)
        XCTAssertEqual(c.left, c.right, accuracy: 1e-6); XCTAssertEqual(c.left, 0.70710678, accuracy: 1e-5)   // -3 dB per side
        XCTAssertEqual(l.left, 1, accuracy: 1e-6); XCTAssertEqual(l.right, 0, accuracy: 1e-6)
        XCTAssertEqual(r.left, 0, accuracy: 1e-6); XCTAssertEqual(r.right, 1, accuracy: 1e-6)
        for p in stride(from: -1.0, through: 1.0, by: 0.25) {
            let g = panGains(p)
            XCTAssertEqual(g.left * g.left + g.right * g.right, 1, accuracy: 1e-5, "constant power at \(p)")
        }
        XCTAssertEqual(panGains(5).right, 1, accuracy: 1e-6)          // out-of-range is clamped
    }

    func testStereoWavHeader() {
        let d = encodeWav24Stereo(left: [1, 0], right: [0, -1])
        XCTAssertEqual(d.count, 44 + 2 * 6)
        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        XCTAssertEqual(u16(22), 2); XCTAssertEqual(u32(28), 48_000 * 6); XCTAssertEqual(u16(32), 6); XCTAssertEqual(u32(40), 12)
        func i24(_ o: Int) -> Int { let x = Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16; return x & 0x800000 != 0 ? x - 0x1000000 : x }
        XCTAssertEqual([i24(44), i24(47), i24(50), i24(53)], [8_388_607, 0, 0, -8_388_608])      // interleaved L R L R
    }

    func testStereoMixPansIntoTheRightSide() {
        let m = mixDownStereo([(samples: [0.5, 0.5], pan: -1), (samples: [0.25, 0.25], pan: 1)], frames: 2)
        XCTAssertEqual(m.left[0], 0.5, accuracy: 1e-6); XCTAssertEqual(m.right[0], 0.25, accuracy: 1e-6)
        let hot = mixDownStereo([(samples: [0.9], pan: -1), (samples: [0.9], pan: -1)], frames: 1)
        XCTAssertEqual(hot.left[0], 0.98, accuracy: 1e-6)                                      // clip guard
        XCTAssertEqual(hot.right[0], 0, accuracy: 1e-6)
    }

    func testExportPlanFlagsStereoMixOnlyWhenAnIncludedLayerIsPanned() {
        let a = UUID(), b = UUID()
        func plan(_ pa: Double, _ pb: Double, mutedB: Bool = false) -> ExportPlan {
            exportPlan(layers: [ExportLayerInfo(id: a, name: "", muted: false, duration: 2, pan: pa),
                                ExportLayerInfo(id: b, name: "", muted: mutedB, duration: 2, pan: pb)], project: "D", bpm: nil)
        }
        XCTAssertFalse(plan(0, 0).mixIsStereo)
        XCTAssertTrue(plan(-0.5, 0).mixIsStereo)
        XCTAssertFalse(plan(0, 0.8, mutedB: true).mixIsStereo)                              // a muted, panned layer is not in the mix
        XCTAssertEqual(plan(0, 0).mixBytes, 44 + 96_000 * 3)
        XCTAssertEqual(plan(1, 0).mixBytes, 44 + 96_000 * 6)
    }

    // MARK: project file

    func testProjectArchiveRoundTrip() throws {
        let a = UUID(), b = UUID()
        let header = ProjectArchive.Header(name: "DEMO", bpm: 96, click: true, layers: [
            .init(id: a, name: "", color: 0, muted: false, pan: -0.5, frames: 0),
            .init(id: b, name: "VOX", color: 3, muted: true, pan: 1, frames: 0)])
        let audio: [[Float]] = [[0.25, -0.5, 1], [Float.leastNormalMagnitude, 0.125]]
        let (h, back) = try ProjectArchive.decode(ProjectArchive.encode(header, audio: audio))
        XCTAssertEqual(h.name, "DEMO"); XCTAssertEqual(h.bpm, 96); XCTAssertTrue(h.click)
        XCTAssertEqual(h.layers.map(\.id), [a, b]); XCTAssertEqual(h.layers.map(\.frames), [3, 2])   // frames come from the audio
        XCTAssertEqual(h.layers[0].pan, -0.5); XCTAssertEqual(h.layers[0].name, ""); XCTAssertTrue(h.layers[1].muted)
        XCTAssertEqual(back, audio)                                                                     // bit-exact
    }

    func testProjectArchiveRejectsBadFiles() throws {
        let good = ProjectArchive.encode(.init(name: "D", bpm: nil, click: false, layers: [.init(id: UUID(), name: "", color: 0, muted: false, pan: 0, frames: 0)]),
                                         audio: [[1, 2, 3, 4]])
        XCTAssertNoThrow(try ProjectArchive.decode(good))
        XCTAssertThrowsError(try ProjectArchive.decode(Data("not a project at all".utf8))) { XCTAssertEqual($0 as? ProjectArchive.ArchiveError, .notAProject) }
        XCTAssertThrowsError(try ProjectArchive.decode(Data())) { XCTAssertEqual($0 as? ProjectArchive.ArchiveError, .notAProject) }
        var future = good; future[4] = 9
        XCTAssertThrowsError(try ProjectArchive.decode(future)) { XCTAssertEqual($0 as? ProjectArchive.ArchiveError, .unsupportedVersion(9)) }
        XCTAssertThrowsError(try ProjectArchive.decode(good.dropLast(3))) { XCTAssertEqual($0 as? ProjectArchive.ArchiveError, .corrupt) }   // truncated download
        XCTAssertThrowsError(try ProjectArchive.decode(good + Data([0]))) { XCTAssertEqual($0 as? ProjectArchive.ArchiveError, .corrupt) }    // trailing bytes
        var lying = good; lying[5] = 0xFF; lying[6] = 0xFF; lying[7] = 0xFF; lying[8] = 0x7F                                                   // header length far past EOF
        XCTAssertThrowsError(try ProjectArchive.decode(lying)) { XCTAssertEqual($0 as? ProjectArchive.ArchiveError, .corrupt) }
    }

    func testEmptyProjectRoundTrips() throws {
        let (h, a) = try ProjectArchive.decode(ProjectArchive.encode(.init(name: "E", bpm: nil, click: false, layers: []), audio: []))
        XCTAssertEqual(h.name, "E"); XCTAssertTrue(a.isEmpty)
    }

    func testProjectArchiveKeepsTheTimeSignature() throws {
        let h = ProjectArchive.Header(name: "W", bpm: 96, click: false, layers: [], beatsPerBar: 3)
        XCTAssertEqual(try ProjectArchive.decode(ProjectArchive.encode(h, audio: [])).header.beatsPerBar, 3)
        // A file written before time signatures existed has no such field and means 4/4.
        let old = Data(#"{"name":"O","bpm":null,"click":false,"layers":[]}"#.utf8)
        var file = Data("NTRK".utf8); file.append(1)
        var len = UInt32(old.count).littleEndian; withUnsafeBytes(of: &len) { file.append(contentsOf: $0) }; file.append(old)
        XCTAssertNil(try ProjectArchive.decode(file).header.beatsPerBar)
    }

    // MARK: input channel choice

    func testInputChannelPicksTheRightInput() {
        let ch: [[Float]] = [[1, 1, 1], [2, 2, 2], [3, 3, 3]]                      // an interface with three inputs
        XCTAssertEqual(monoFromChannels(ch, choice: .channel(0)), [1, 1, 1])
        XCTAssertEqual(monoFromChannels(ch, choice: .channel(1)), [2, 2, 2], "a guitar in input 2 is what gets recorded")
        XCTAssertEqual(monoFromChannels(ch, choice: .channel(2)), [3, 3, 3])
        XCTAssertEqual(monoFromChannels(ch, choice: .mixFirstTwo), [1.5, 1.5, 1.5])
    }

    func testInputChannelFallsBackInsteadOfRecordingNothing() {
        XCTAssertEqual(monoFromChannels([[7, 7]], choice: .channel(1)), [7, 7], "a mono mic after choosing input 2 still records")
        XCTAssertEqual(monoFromChannels([[7, 7]], choice: .mixFirstTwo), [7, 7])
        XCTAssertEqual(monoFromChannels([[1, 2], [3, 4]], choice: .channel(9)), [3, 4], "out of range clamps to the last input")
        XCTAssertEqual(monoFromChannels([[1, 2], [3, 4]], choice: .channel(-5)), [1, 2])
        XCTAssertEqual(monoFromChannels([], choice: .channel(0)), [])
        XCTAssertEqual(monoFromChannels([[1, 2, 3], [4, 5]], choice: .mixFirstTwo).count, 2, "uneven buffers never read past the end")
    }

    func testInputChannelStorageAndMenu() {
        for c in [InputChannelChoice.channel(0), .channel(5), .mixFirstTwo] { XCTAssertEqual(InputChannelChoice(stored: c.stored), c) }
        XCTAssertEqual(inputChannelChoices(forChannelCount: 1), [.channel(0)])
        XCTAssertEqual(inputChannelChoices(forChannelCount: 2), [.channel(0), .channel(1), .mixFirstTwo])
        XCTAssertEqual(inputChannelChoices(forChannelCount: 4).count, 5)
        XCTAssertEqual(inputChannelChoices(forChannelCount: 0), [.channel(0)])
        XCTAssertEqual(inputChannelChoices(forChannelCount: 500).count, 33, "a huge interface still gets a sane menu")
        XCTAssertEqual(InputChannelChoice.channel(1).title(), "Input 2")
    }
}

