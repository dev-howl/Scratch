import SwiftUI
import Observation
import ScratchCore

@MainActor @Observable
final class DrumModel {
    var isOpen = false
    @ObservationIgnored var onKitChange: ((DrumKit) -> Void)?
    var kit: DrumKit {
        didSet {
            guard kit != oldValue else { return }
            instrument.engine.setKit(kit)
            onKitChange?(kit)
            if let d = try? JSONEncoder().encode(kit.withoutPattern()) { UserDefaults.standard.set(d, forKey: "drumKit") }
        }
    }
    /// Pads that were just hit, so their keys light up for a moment.
    private(set) var flashing: Set<Int> = []
    /// The step the sequencer last played (for the moving highlight), or -1 when stopped.
    var playStep = -1

    @ObservationIgnored let instrument: DrumInstrument

    init(instrument: DrumInstrument) {
        self.instrument = instrument
        let saved = UserDefaults.standard.data(forKey: "drumKit").flatMap { try? JSONDecoder().decode(DrumKit.self, from: $0) }
        kit = (saved ?? .empty).clamped().withoutPattern()
        instrument.engine.setKit(kit)
    }

    func hit(_ v: DrumVoice, velocity: Double = 0.9) {
        instrument.engine.trigger(v, velocity: velocity)
        flashing.insert(v.rawValue)
        Task { [weak self] in try? await Task.sleep(for: .milliseconds(110)); self?.flashing.remove(v.rawValue) }
    }
    func cycle(_ v: DrumVoice, _ step: Int) { var k = kit; k.pattern.cycle(v, step); kit = k }
    func clearPattern() { var k = kit; k.pattern = DrumPattern(); kit = k }
    func load(_ k: DrumKit) { kit = k.clamped() }
    func setVoice(_ v: DrumVoice, _ edit: (inout DrumVoiceSettings) -> Void) { var k = kit; edit(&k.voices[v.rawValue]); kit = k }
}
