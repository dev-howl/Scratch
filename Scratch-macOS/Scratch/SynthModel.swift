import SwiftUI
import AppKit
import Observation
import ScratchCore

@MainActor @Observable
final class SynthModel {
    var isOpen = false
    var patch: SynthPatch {
        didSet {
            guard patch != oldValue else { return }
            instrument.engine.setPatch(patch)
            if let d = try? JSONEncoder().encode(patch) { UserDefaults.standard.set(d, forKey: "synthPatch") }
        }
    }
    /// The octave the computer keyboard's home row (A) plays: A = C of this octave.
    var octave = 3
    private(set) var pressed: Set<Int> = []
    private(set) var userPresets: [SynthPatch] = []

    @ObservationIgnored let instrument: SynthInstrument
    @ObservationIgnored private var heldKeys: [UInt16: Int] = [:]      // physical key -> the note it started, so an octave change mid-note can't strand it

    init(instrument: SynthInstrument) {
        self.instrument = instrument
        let saved = UserDefaults.standard.data(forKey: "synthPatch").flatMap { try? JSONDecoder().decode(SynthPatch.self, from: $0) }
        patch = (saved ?? .lead).clamped()
        instrument.engine.setPatch(patch)
        userPresets = Self.loadUserPresets()
    }

    var baseNote: Int { 12 * (octave + 1) }
    var allPresets: [SynthPatch] { SynthPatch.factory + userPresets }
    /// True when the knobs have been moved away from the preset this sound started as.
    var isEdited: Bool { allPresets.first { $0.name == patch.name }.map { $0 != patch } ?? true }

    // MARK: playing

    func noteOn(_ note: Int, velocity: Double = 0.8) {
        guard pressed.insert(note).inserted else { return }
        instrument.engine.noteOn(note, velocity: velocity)
    }
    func noteOff(_ note: Int) { if pressed.remove(note) != nil { instrument.engine.noteOff(note) } }
    func allOff() { heldKeys = [:]; pressed = []; instrument.engine.allNotesOff() }

    func press(keyCode: UInt16, semitone: Int) {
        guard heldKeys[keyCode] == nil else { return }
        let note = clamp(baseNote + semitone, 0, 127)
        heldKeys[keyCode] = note
        noteOn(note)
    }
    /// Returns true if that key was holding a note (so its key-up is ours).
    @discardableResult func release(keyCode: UInt16) -> Bool {
        guard let n = heldKeys.removeValue(forKey: keyCode) else { return false }
        noteOff(n); return true
    }
    func octaveUp() { octave = min(7, octave + 1) }
    func octaveDown() { octave = max(-1, octave - 1) }

    // MARK: presets

    func load(_ p: SynthPatch) { allOff(); patch = p }

    private static var presetsURL: URL { Persistence.directory.appendingPathComponent("synth-presets.json") }
    private static func loadUserPresets() -> [SynthPatch] {
        guard let d = try? Data(contentsOf: presetsURL), let list = try? JSONDecoder().decode([SynthPatch].self, from: d) else { return [] }
        return list.map { $0.clamped() }
    }
    private func persistPresets() { if let d = try? JSONEncoder().encode(userPresets) { try? d.write(to: Self.presetsURL, options: .atomic) } }

    enum SaveResult { case saved, reservedName, empty }
    @discardableResult func savePreset(named raw: String) -> SaveResult {
        let name = String(raw.trimmingCharacters(in: .whitespaces).uppercased().prefix(14))
        guard !name.isEmpty else { return .empty }
        guard !SynthPatch.factory.contains(where: { $0.name == name }) else { return .reservedName }
        var p = patch; p.name = name
        if let i = userPresets.firstIndex(where: { $0.name == name }) { userPresets[i] = p } else { userPresets.append(p) }
        patch = p
        persistPresets()
        return .saved
    }
    func deletePreset(named name: String) {
        userPresets.removeAll { $0.name == name }
        persistPresets()
    }
}
