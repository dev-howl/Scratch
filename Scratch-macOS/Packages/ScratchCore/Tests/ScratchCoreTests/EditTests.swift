import XCTest
@testable import ScratchCore

final class EditTests: XCTestCase {
    func testPitch() {
        var t = Tuning()
        t.scale = "Major"; t.root = 0
        XCTAssertEqual(t.target(66.2),67)
        t.root = 7
        XCTAssertEqual(t.target(66.2),66)
        let signal = (0..<48000).map { Float(sin(2 * Double.pi * 428 * Double($0)/48000)) }
        t.sensitivity = 0
        XCTAssertEqual(t.process(signal),signal)
        t.sensitivity = 100
        let wet = t.process(signal)
        XCTAssertEqual(wet.count, signal.count)
        let crossings = (4800..<43200).filter { wet[$0-1] < 0 && wet[$0] >= 0 }
        XCTAssertEqual(Double(crossings.count)/0.8,440,accuracy: 2)
        let silence = [Float](repeating: 0, count: 8000)
        XCTAssertEqual(t.process(silence),silence)
    }
    func testRoll() {
        let s = SynthEngine()
        s.log.begin(1)
        var buffer = [Float](repeating: 0, count: 512)
        s.noteOn(60); s.render(into: &buffer, frames: 512, time: 1.25)
        s.noteOff(60); s.render(into: &buffer, frames: 512, time: 1.5)
        let notes = s.log.finish(1)
        XCTAssertEqual(notes,[Note(60,0.25,0.25)])
        var r = Roll(notes: notes,bpm: 100,patch: SynthPatch.factory[0])
        let take = r.render(frames: 48000)
        XCTAssertTrue(take.prefix(12000).allSatisfy { $0 == 0 })
        XCTAssertTrue(take.contains { abs($0)>0.001 })
        r.notes.removeAll()
        XCTAssertTrue(r.render(frames: 48000).allSatisfy { $0 == 0 })
    }
    func testDrumsAndSave() throws {
        let d = DrumEngine()
        let kit = DrumKit.factory[0]
        d.setKit(kit); d.log.begin(2); d.start(atSeconds: 2,bpm: 120)
        var buffer = [Float](repeating: 0, count: 48000)
        d.render(into: &buffer, frames: buffer.count, blockStartSeconds: 2)
        let roll = Roll(notes: d.log.finish(1), bpm: 120, kit: kit)
        XCTAssertFalse(roll.notes.isEmpty)
        XCTAssertTrue(roll.render(frames: buffer.count) == buffer)
        let h = ProjectArchive.Header(name: "Test",bpm: 120,click: false,layers: [
            .init(id: UUID(),name: "Beat",color: 0,muted: false,pan: 0,frames: buffer.count,roll: roll),
            .init(id: UUID(),name: "Voice",color: 1,muted: false,pan: 0,frames: 2,tuning: Tuning())])
        let result = try ProjectArchive.decode(ProjectArchive.encode(h,audio: [buffer,[0,1]]))
        XCTAssertEqual(result.header,h)
    }
}

extension EditTests {
    func testLiveMonitoring() {
        for rate in [44100,48000,96000] {
            let tuner = LiveTuner(sampleRate: Double(rate))
            var tuning = Tuning()
            tuning.sensitivity = 100
            tuner.set(tuning)
            let dry = (0..<rate).map { Float(cos(2*Double.pi*428*Double($0)/Double(rate))) }
            var output = dry
            output.withUnsafeMutableBufferPointer { buf in
                for i in stride(from: 0,to: rate,by: 64) {
                    tuner.process(buf.baseAddress!+i,frames: min(64,rate-i))
                }
            }
            XCTAssertEqual(output.prefix(256),dry.prefix(256))
            XCTAssertTrue(output.allSatisfy { $0.isFinite })
            let crossings = (rate/5..<rate).filter { output[$0-1]<0 && output[$0]>=0 }
            XCTAssertEqual(Double(crossings.count)/0.8,440,accuracy: 2)
            tuner.set(nil)
            output = dry
            tuner.process(&output,frames: rate)
            XCTAssertTrue(output == dry)
        }
    }
}

import AVFoundation
extension EditTests {
    func testImportBackingTrack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100,channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: url,settings: format.settings)
            let pcm = AVAudioPCMBuffer(pcmFormat: format,frameCapacity: 44100)!
            pcm.frameLength = 44100
            for i in 0..<44100 {
                pcm.floatChannelData![0][i] = Float(sin(2*Double.pi*440*Double(i)/44100))
                pcm.floatChannelData![1][i] = 0
            }
            try file.write(from: pcm)
        }
        let audio = try AudioImport.read(url)
        XCTAssertEqual(audio.count,48000,accuracy: 2)
        XCTAssertEqual(audio.max() ?? 0,0.5,accuracy: 0.01)
        try Data("invalid".utf8).write(to: url)
        XCTAssertThrowsError(try AudioImport.read(url))
    }
}

extension EditTests {
    func testEmptyTracksKeepTheirType() throws {
        let synth = Roll(notes: [], bpm: 105, patch: SynthPatch.factory[0])
        let drum = Roll(notes: [], bpm: 105, kit: DrumKit.factory[0])
        let layers = [synth,drum,nil].enumerated().map { index, roll in
            ProjectArchive.LayerHeader(id: UUID(),name: "",color: index,muted: false,pan: 0,frames: 0,roll: roll)
        }
        let project = ProjectArchive.Header(name: "Blank",bpm: 105,click: false,layers: layers)
        let loaded = try ProjectArchive.decode(ProjectArchive.encode(project,audio: [[],[],[]]))
        XCTAssertEqual(loaded.header,project)
        XCTAssertEqual(loaded.audio,[[],[],[]])
        XCTAssertNotNil(loaded.header.layers[0].roll?.patch)
        XCTAssertNotNil(loaded.header.layers[1].roll?.kit)
        XCTAssertNil(loaded.header.layers[2].roll)
    }
}

extension EditTests {
    func testIndependentMonitoring() {
        let mix = MonitorMix(rate: 48000)
        let a = UUID(), b = UUID()
        func render() -> [Float] {
            var left = [Float](repeating: 0.4,count: 64)
            var right = [Float](repeating: 0,count: 64)
            mix.render(left: &left,right: &right,frames: 64)
            return [left[0],right[0]]
        }
        mix.enable(a,tuning: nil)
        mix.set(a,volume: 0.5,pan: -1)
        XCTAssertEqual(render(),[0.2,0])
        mix.enable(b,tuning: nil)
        mix.set(b,volume: 1,pan: 1)
        XCTAssertEqual(render(),[0.2,0.4])
        mix.disable(b)
        XCTAssertEqual(render(),[0.2,0])
        mix.enable(b,tuning: nil)
        mix.set(b,volume: 1,pan: 1)
        mix.disable(a)
        let solo = render()
        XCTAssertEqual(solo[0],0,accuracy: 0.00001)
        XCTAssertEqual(solo[1],0.4)
        mix.disable(b)
        XCTAssertEqual(render(),[0,0])
    }
    func testIsolatedLiveTuning() {
        let mixer = MonitorMix(rate:48000), a = UUID(), b = UUID()
        mixer.enable(a,tuning:nil); mixer.enable(b,tuning:nil)
        mixer.set(a,volume:1,pan:-1); mixer.set(b,volume:1,pan:1)
        var tuning = Tuning(); tuning.sensitivity = 100
        mixer.tune(a,tuning)
        let dry = (0..<48000).map { Float(sin(2 * Double.pi * 428 * Double($0)/48000))*0.5 }
        var left = dry, right = [Float](repeating:0,count:48000)
        mixer.render(left:&left,right:&right,frames:48000)
        XCTAssertTrue(zip(dry,right).allSatisfy { abs($0-$1)<0.00001 })
        XCTAssertNotEqual(left.suffix(128),right.suffix(128))
    }
}

extension EditTests {
    func testQuantizeStartsOnly() {
        let notes = [Note(1,0.14,0.06,0.5),Note(0,0.24,0.17,0.85)]
        var r = Roll(notes: notes,bpm: 100,kit: .empty)
        r.quantize(to: .sixteenth,tempo: 120,index: 0)
        XCTAssertEqual(r.notes[0].start,0.125)
        XCTAssertEqual(r.notes[1],notes[1])
        r.quantize(to: .eighth,tempo: 120)
        XCTAssertEqual(r.notes.map { $0.start },[0.25,0.25])
        XCTAssertEqual(r.notes.map { $0.velocity },[0.5,0.85])
        XCTAssertEqual(r.notes.map { $0.length },[0.06,0.17])
    }
    func testTripletsAndStraightGrids() {
        for (grid,seconds) in zip(NoteGrid.allCases,[0.5,0.25,0.125,0.0625,1.0/3,1.0/6,1.0/12]) {
            XCTAssertEqual(grid.interval(bpm: 120),seconds,accuracy: 1e-10)
            var r = Roll(notes:[Note(64,seconds*2.7,0.5)],bpm: 120)
            r.quantize(to:grid,tempo:120)
            XCTAssertEqual(r.notes[0].start,seconds*3,accuracy: 1e-10)
        }
    }
}

extension EditTests {
    func testRollDragSnap() {
        XCTAssertEqual(NoteGrid.eighth.nearest(0.15,bpm:120),0.25)
        XCTAssertEqual(NoteGrid.sixteenth.nearest(0.15,bpm:120),0.125)
        XCTAssertEqual(NoteGrid.eighthTriplet.nearest(0.15,bpm:120),1.0/6,accuracy:1e-9)
        for grid in NoteGrid.allCases {
            XCTAssertEqual(grid.nearest(-1,bpm: 124),0)
            let unit = grid.interval(bpm: 124)
            XCTAssertEqual(grid.nearest(unit*4.83,bpm:124),unit*5,accuracy:1e-9)
        }
    }
}

extension EditTests {
    func testRequantizeAfterSaveAndRevert() throws {
        let original = [Note(1,0.22,0.06),Note(2,0.37,0.1)]
        var r = Roll(notes:original,bpm:120,kit:.empty)
        r.quantize(to:.quarter,tempo:120)
        XCTAssertEqual(r.notes.map { $0.start },[0,0.5])
        r = try JSONDecoder().decode(Roll.self,from:JSONEncoder().encode(r))
        r.quantize(to:.eighth,tempo:120)
        XCTAssertEqual(r.notes.map { $0.start },[0.25,0.25])
        r.quantize(to:nil,tempo:120)
        XCTAssertEqual(r.notes,original)
    }
    func testManualTimingAndPitchSurviveRevert() throws {
        let data = Data(#"{"key":60,"start":0.21,"length":0.2,"velocity":0.8}"#.utf8)
        let old = try JSONDecoder().decode(Note.self,from:data)
        var r = Roll(notes:[old,old],bpm:120)
        r.quantize(to:.quarter,tempo:120)
        r.notes[0].move(to:0.63)
        r.notes[1].key = 64
        r.notes[1].velocity = 0.4
        r.quantize(to:.eighth,tempo:120,index:0)
        XCTAssertEqual(r.notes.map { $0.start },[0.75,0])
        r.quantize(to:nil,tempo:120)
        XCTAssertEqual(r.notes,[Note(60,0.63,0.2),Note(64,0.21,0.2,0.4)])
    }
}
