import Foundation
import Observation
import ScratchCore

/// One layer (track). Audio is mono 48 kHz Float32; every layer starts at 00:00.0 so stems stay zero-aligned.
@Observable
final class Layer: Identifiable, MuteSolo {
    let id: UUID
    var name: String
    let colorIndex: Int
    var muted = false
    var solo = false
    var volume = 1.0
    var pan = 0.0                         // -1 hard left ... +1 hard right; monitoring and the stereo mix only, stems stay dry
    private(set) var samples: [Float] = []
    private(set) var peaks: [Float] = []
    /// Bumped whenever the audio changes, so persistence only rewrites what changed.
    private(set) var revision = 0
    var typeLabel: String { roll == nil ? "AUDIO" : roll?.kit == nil ? "SYNTH" : "DRUM" }
    var roll: Roll?
    var pendingRoll: Roll?
    @ObservationIgnored var renderTask: Task<Void, Never>?
    var monitorTuning: Tuning?
    var tuning: Tuning?
    var tuned: [Float]?
    var playback: [Float] { tuned ?? samples }
    func loadEdits(_ sequence: Roll?, _ settings: Tuning?) {
        roll = sequence
        tuning = sequence == nil ? settings : nil
        tuned = tuning?.process(samples)
    }
    var isRecording = false
    var liveDuration = 0.0
    var deletedAt = 0.0

    var duration: Double { isRecording ? liveDuration : Double(samples.count) / NT.sampleRate }
    var hasAudio: Bool { !isRecording && !samples.isEmpty }
    var isMuted: Bool { muted }
    var isSolo: Bool { solo }

    init(id: UUID = UUID(), name: String, colorIndex: Int, samples: [Float] = []) {
        self.id = id; self.name = name; self.colorIndex = colorIndex
        if !samples.isEmpty { setAudio(samples) }
    }

    func setAudio(_ s: [Float]) {
        samples = s; peaks = computePeaks(s); revision += 1
    }
    /// While recording, the waveform grows from 10 ms peak bins.
    func beginLive() { samples = []; peaks = []; liveDuration = 0; isRecording = true }
    func appendLive(bins: [Float], frames: Int) { peaks.append(contentsOf: bins); liveDuration = Double(frames) / NT.sampleRate }
    func restore(samples s: [Float], peaks p: [Float]) { samples = s; peaks = p; isRecording = false; revision += 1 }
    func snapshot() -> (samples: [Float], peaks: [Float]) { (samples, peaks) }
}
