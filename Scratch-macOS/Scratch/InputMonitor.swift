import AVFoundation
import ScratchCore
import os

// Independent input and output clocks. Bound the queue so a late callback
// cannot turn into a steadily increasing delay. No allocations in callbacks.
private final class MonitorBuffer: @unchecked Sendable {
    private struct Queue {
        var samples = [Float](repeating: 0, count: 16384)
        var read = 0, write = 0
    }
    private let queue = OSAllocatedUnfairLock(initialState: Queue())
    func push(_ buffers: UnsafeMutableAudioBufferListPointer, _ frames: Int, _ choice: Int) {
        guard !buffers.isEmpty else { return }
        let channel = min(max(0,choice),buffers.count-1)
        guard let a = buffers[channel].mData?.assumingMemoryBound(to: Float.self) else { return }
        let b = choice < 0 && buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        _ = queue.withLockIfAvailable { q in
            for i in 0..<frames {
                q.samples[q.write & 16383] = (a[i]+(b?[i] ?? a[i]))*0.5
                q.write += 1
            }
            q.read = max(q.read,q.write-min(16384,max(2048,frames*2)))
        }
    }
    func pull(_ out: UnsafeMutablePointer<Float>, _ frames: Int) {
        out.update(repeating: 0, count: frames)
        _ = queue.withLockIfAvailable { q in
            for i in 0..<min(frames,q.write-q.read) {
                out[i] = q.samples[q.read & 16383]; q.read += 1
            }
        }
    }
}

final class InputMonitor {
    private let input = AVAudioEngine()
    private let output: AVAudioEngine
    let source: AVAudioSourceNode
    let mix: MonitorMix
    init(audio: AudioEngine, device: AudioDeviceID?, channel: InputChannelChoice) throws {
        output = audio.engine
        let mic = input.inputNode
        if let device { try mic.auAudioUnit.setDeviceID(device) }
        let format = mic.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0, !format.isInterleaved,
              format.commonFormat == .pcmFormatFloat32,
              let stereo = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 2) else { throw CaptureError.noInput }
        let live = MonitorMix(rate: format.sampleRate)
        mix = live
        let buffer = MonitorBuffer(), choice = channel.stored
        let sink = AVAudioSinkNode { _, count, list in
            buffer.push(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)), Int(count), choice)
            return noErr
        }
        source = AVAudioSourceNode(format: stereo) { _, _, count, list in
            let channels = UnsafeMutableAudioBufferListPointer(list)
            guard channels.count == 2,
                  let left = channels[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = channels[1].mData?.assumingMemoryBound(to: Float.self) else { return kAudio_ParamError }
            buffer.pull(left,Int(count))
            live.render(left: left,right: right,frames: Int(count))
            return noErr
        }
        input.attach(sink); input.connect(mic, to: sink, format: format)
        try input.start()
        do { try audio.ensureRunning() } catch { input.stop(); throw error }
        source.volume = 1
        output.attach(source); output.connect(source, to: output.mainMixerNode, format: stereo)
    }
    func stop() { source.volume = 0; input.stop(); output.detach(source) }
}
