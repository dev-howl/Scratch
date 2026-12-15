import AVFoundation
import ScratchCore

/// The synth as an audio node in the playback engine. Playing it is monitored through the normal output, and
/// recording taps the node's output so the take is captured as audio, aligned like any other layer.
final class SynthInstrument {
    let engine = SynthEngine(sampleRate: NT.sampleRate)
    private let source: AVAudioSourceNode
    private let bus = AVAudioMixerNode()
    private var take: TakeAccumulator?
    private let audio: AudioEngine

    init(audio: AudioEngine) {
        self.audio = audio
        let synth = engine
        source = AVAudioSourceNode(format: audio.format) { _, timestamp, frameCount, bufferList in
            let list = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let out = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            synth.render(into: out, frames: Int(frameCount), time: Clock.seconds(hostTime: timestamp.pointee.mHostTime))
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
