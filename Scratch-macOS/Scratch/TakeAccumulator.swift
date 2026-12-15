import Foundation
import ScratchCore

/// Collects mono 48 kHz audio from a start time on, and builds the 10 ms peak bins that draw the growing waveform.
/// Shared by the microphone and synth captures, so both line up with the transport the same way.
final class TakeAccumulator {
    private let lock = NSLock()
    private var samples: [Float] = []
    private let startSeconds: Double
    private var binMax: Float = 0
    private var binFill = 0
    private let binSize = Int(NT.sampleRate) / NT.peakRate

    /// (new 10 ms peak bins, peak of this block, total frames so far). Called on an audio thread.
    var onUpdate: (([Float], Float, Int) -> Void)?

    init(startSeconds: Double) { self.startSeconds = startSeconds }

    /// `hostTime` is when the first frame of `input` happened; anything before the take's start is cut off.
    func ingest(_ input: [Float], hostTime: UInt64?) {
        var chunk = input
        guard !chunk.isEmpty else { return }
        if let hostTime {
            let bufStart = Clock.seconds(hostTime: hostTime)
            if bufStart + Double(chunk.count) / NT.sampleRate <= startSeconds { return }          // entirely before the take
            let skip = max(0, Int(((startSeconds - bufStart) * NT.sampleRate).rounded()))
            if skip >= chunk.count { return }
            if skip > 0 { chunk.removeFirst(skip) }
        }
        var bins: [Float] = []
        var peak: Float = 0
        lock.lock()
        samples.append(contentsOf: chunk)
        for v in chunk {
            let a = abs(v)
            if a > binMax { binMax = a }
            if a > peak { peak = a }
            binFill += 1
            if binFill == binSize { bins.append(binMax); binMax = 0; binFill = 0 }
        }
        let total = samples.count
        lock.unlock()
        onUpdate?(bins, peak, total)
    }

    func result() -> [Float] { lock.lock(); defer { lock.unlock() }; return samples }
    var frames: Int { lock.lock(); defer { lock.unlock() }; return samples.count }
}
