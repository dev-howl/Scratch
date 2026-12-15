import AVFoundation
import ScratchCore

enum CaptureError: Error { case noInput }

/// Microphone capture on its own engine, so the mic is only open while recording.
/// Audio is converted to mono 48 kHz and trimmed to start on the exact host time the transport started.
final class MicCapture {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: NT.sampleRate, channels: 1, interleaved: false)!
    private var take: TakeAccumulator?
    private let deviceID: AudioDeviceID?
    private let choice: InputChannelChoice
    private(set) var deviceLabel: String

    /// `deviceID` nil records from the system default input.
    init(deviceID: AudioDeviceID? = nil, channel: InputChannelChoice = .default, label: String? = nil) {
        self.deviceID = deviceID; self.choice = channel
        self.deviceLabel = label ?? AVCaptureDevice.default(for: .audio)?.localizedName ?? "MIC"
    }

    /// (new 10 ms peak bins, peak of this block, total frames so far). Called on an audio thread.
    var onUpdate: (([Float], Float, Int) -> Void)?

    var inputLatency: Double { engine.inputNode.presentationLatency }
    var deviceName: String { deviceLabel }

    func start(at startSeconds: Double) throws {
        let acc = TakeAccumulator(startSeconds: startSeconds)
        acc.onUpdate = onUpdate
        take = acc
        let input = engine.inputNode
        if let deviceID { try input.auAudioUnit.setDeviceID(deviceID) }               // the interface chosen in Settings
        let hw = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0 else { throw CaptureError.noInput }
        input.installTap(onBus: 0, bufferSize: 1024, format: hw) { [weak self] buf, when in self?.handle(buf, when) }
        engine.prepare()
        try engine.start()
    }

    /// Stops capturing and returns everything recorded since the start time.
    func stop() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        return take?.result() ?? []
    }

    /// The chosen input channel at 48 kHz. Channel choice happens first, at the device's own rate; then it is resampled if needed.
    private func monoSamples(_ buf: AVAudioPCMBuffer) -> [Float] {
        let n = Int(buf.frameLength)
        guard n > 0, let data = buf.floatChannelData else { return [] }
        let channels = (0..<Int(buf.format.channelCount)).map { Array(UnsafeBufferPointer(start: data[$0], count: n)) }
        let picked = monoFromChannels(channels, choice: choice)
        let rate = buf.format.sampleRate
        if rate == NT.sampleRate { return picked }
        guard let src = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let inBuf = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(picked.count)) else { return [] }
        inBuf.frameLength = AVAudioFrameCount(picked.count)
        picked.withUnsafeBufferPointer { inBuf.floatChannelData![0].update(from: $0.baseAddress!, count: picked.count) }
        if converter == nil || converter?.inputFormat != src { converter = AVAudioConverter(from: src, to: mono) }
        guard let conv = converter,
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(Double(n) * NT.sampleRate / rate) + 32) else { return [] }
        var fed = false, err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return inBuf
        }
        guard err == nil, let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    private func handle(_ buf: AVAudioPCMBuffer, _ when: AVAudioTime) {
        take?.ingest(monoSamples(buf), hostTime: when.isHostTimeValid ? when.hostTime : nil)
    }
}
