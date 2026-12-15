import Foundation
import os

public struct Note: Codable, Equatable, Sendable {
    public var key: Int
    public var start, length, velocity: Double
    // Nil for untouched notes and recordings saved before reversible quantization.
    public private(set) var unquantizedStart: Double?

    fileprivate mutating func applyTiming(_ grid: NoteGrid?, tempo: Int) {
        let source = unquantizedStart ?? start
        start = grid?.nearest(source, bpm: tempo) ?? source
        unquantizedStart = start == source ? nil : source
    }

    public mutating func move(to time: Double) {
        guard start != time else { return }
        start = time
        unquantizedStart = nil
    }

    public init(_ key: Int, _ start: Double, _ length: Double, _ velocity: Double = 0.8) {
        self.key = key; self.start = start; self.length = length; self.velocity = velocity
    }
}

public enum NoteGrid: String, CaseIterable, Sendable {
    case quarter = "1/4", eighth = "1/8", sixteenth = "1/16", thirtySecond = "1/32"
    case quarterTriplet = "1/4T", eighthTriplet = "1/8T", sixteenthTriplet = "1/16T"
    public func nearest(_ time: Double, bpm: Int) -> Double {
        let unit = interval(bpm: bpm)
        return max(0,(time/unit).rounded()*unit)
    }
    public func interval(bpm: Int) -> Double {
        let beat = 60.0 / Double(clamp(bpm,40,240))
        switch self {
        case .quarter: return beat
        case .eighth: return beat/2
        case .sixteenth: return beat/4
        case .thirtySecond: return beat/8
        case .quarterTriplet: return beat*2/3
        case .eighthTriplet: return beat/3
        case .sixteenthTriplet: return beat/6
        }
    }
}

public struct Roll: Codable, Equatable, Sendable {
    public var notes: [Note]
    public var bpm: Int
    public var kit: DrumKit?
    public var patch: SynthPatch?
    public var demo: String?
    public init(notes: [Note], bpm: Int, kit: DrumKit? = nil, patch: SynthPatch? = nil) {
        self.notes = notes; self.bpm = bpm; self.kit = kit; self.patch = patch
    }
    public mutating func quantize(to grid: NoteGrid?, tempo: Int, index: Int? = nil) {
        for i in notes.indices where index == nil || index == i {
            notes[i].applyTiming(grid,tempo: tempo)
        }
    }

    public static func pattern(_ mode: SynthMode, bpm: Int, duration: Double) -> Roll {
        var roll = Roll(notes: [], bpm: bpm)
        roll.demo = mode.rawValue
        let step = 30 / Double(bpm)
        for i in 0..<Int(ceil(duration/step)) {
            if let n = Synth.step(mode, i) {
                for key in n.midi { roll.notes.append(Note(key, Double(i)*step, n.steps*step, n.velocity)) }
            }
        }
        return roll
    }

    public func render(frames: Int) -> [Float] {
        let sr = NT.sampleRate
        var output = [Float](repeating: 0, count: frames)
        let synth = SynthEngine(), drums = DrumEngine()
        if let patch { synth.setPatch(patch) }
        if let kit { drums.setKit(kit) }
        var events: [(frame: Int, key: Int, velocity: Double)] = []
        let duration = Double(frames)/sr
        for n in notes where (0...127).contains(n.key) && n.start >= 0 && n.start < duration && n.length > 0 {
            if Task.isCancelled { return [] }
            let start = Int((n.start*sr).rounded()), end = Int((min(duration,n.start+n.length)*sr).rounded())
            guard start < end else { continue }
            if let demo, let mode = SynthMode(rawValue: demo) {
                let f = Synth.hz(n.key)
                for i in start..<end {
                    output[i] += Float(Synth.voice(mode, f: f, rel: Double(i-start)/sr, dur: n.length, vel: n.velocity))
                }
            } else {
                events.append((start,n.key,n.velocity))
                if kit == nil { events.append((end,n.key,0)) }
            }
        }
        if demo != nil { return output.map { clamp($0,-1,1) } }
        events.sort { $0.frame == $1.frame ? $0.velocity < $1.velocity : $0.frame < $1.frame }
        events.append((frames,0,0))
        var cursor = 0
        output.withUnsafeMutableBufferPointer { buf in
            for event in events {
                while event.frame > cursor, let base = buf.baseAddress {
                    if Task.isCancelled { return }
                    let count = min(event.frame-cursor,8192)
                    if kit != nil { drums.render(into: base+cursor, frames: count) }
                    else { synth.render(into: base+cursor, frames: count) }
                    cursor += count
                }
                if kit != nil {
                    if let voice = DrumVoice(rawValue: event.key) { drums.trigger(voice, velocity: event.velocity) }
                } else if event.velocity == 0 { synth.noteOff(event.key) }
                else { synth.noteOn(event.key, velocity: event.velocity) }
            }
        }
        return Task.isCancelled ? [] : output
    }
}

// Capture at the render clock, including swung pattern hits and manual pads.
public final class NoteLog: @unchecked Sendable {
    private struct State {
        var origin: Double?
        var notes: [Note] = []
        var held: [Int:Int] = [:]
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    public func begin(_ time: Double) {
        state.withLock { s in
            s = State(origin: time)
            s.notes.reserveCapacity(4096); s.held.reserveCapacity(128)
        }
    }
    func record(_ key: Int, _ velocity: Double, _ time: Double, drum: Bool = false) {
        state.withLock { s in
            guard let origin = s.origin else { return }
            let t = max(0,time-origin)
            if !drum {
                if key == -1 {
                    for i in s.held.values { s.notes[i].length = t-s.notes[i].start }
                    s.held.removeAll(keepingCapacity: true); return
                }
                if let i = s.held.removeValue(forKey: key) { s.notes[i].length = t-s.notes[i].start }
                guard velocity > 0 else { return }
                s.held[key] = s.notes.count
            } else if time < origin { return }
            s.notes.append(Note(key,t,drum ? 0.06 : 0,velocity))
        }
    }
    public func finish(_ duration: Double) -> [Note] {
        var saved = state.withLock { s in let result = s; s = State(); return result }
        for i in saved.held.values { saved.notes[i].length = duration-saved.notes[i].start }
        return saved.notes.filter { $0.start < duration && $0.length > 0 }
    }
}
