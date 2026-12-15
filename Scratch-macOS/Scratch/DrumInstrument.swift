import AVFoundation
import ScratchCore

/// The drum machine as an audio node in the playback engine. Its sequencer runs on the render clock the engine hands the
/// node, which is the same clock the layers' players and the capture tap use, so drums land exactly on the transport.
final class DrumInstrument {
    let engine = DrumEngine(sampleRate: NT.sampleRate)
    private let source: AVAudioSourceNode
    private let bus = AVAudioMixerNode()
    private var take: TakeAccumulator?

    init(audio: AudioEngine) {
        let drums = engine
        source = AVAudioSourceNode(format: audio.format) { _, timestamp, frameCount, bufferList in
            let list = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let out = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let ts = timestamp.pointee
            let clock: Double? = ts.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: ts.mHostTime) : nil
            drums.render(into: out, frames: Int(frameCount), blockStartSeconds: clock)
            return noErr
        }
        audio.engine.attach(source); audio.engine.attach(bus)
        audio.engine.connect(source, to: bus, format: audio.format)
        audio.engine.connect(bus, to: audio.engine.mainMixerNode, format: audio.format)
    }

    func beginCapture(at startSeconds: Double, onUpdate: @escaping ([Float], Float, Int) -> Void) {
        let acc = TakeAccumulator(startSeconds: startSeconds)
        acc.onUpdate = onUpdate
        take = acc
        bus.removeTap(onBus: 0)
        bus.installTap(onBus: 0, bufferSize: 512, format: nil) { buf, when in
            guard let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
            acc.ingest(Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength))), hostTime: when.isHostTimeValid ? when.hostTime : nil)
        }
    }

    func endCapture() -> [Float] {
        bus.removeTap(onBus: 0)
        defer { take = nil }
        return take?.result() ?? []
    }
}
