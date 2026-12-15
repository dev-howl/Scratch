import AVFoundation
import ScratchCore

enum Clock {
    static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
    static func host(_ seconds: Double) -> UInt64 { AVAudioTime.hostTime(forSeconds: seconds) }
    static func seconds(hostTime: UInt64) -> Double { AVAudioTime.seconds(forHostTime: hostTime) }
}

/// Playback side: one player node per layer, all started on the same host time so they stay sample-aligned.
final class AudioEngine {
    struct PlayItem { let id: UUID; let samples: [Float]; let audible: Bool; let pan: Float; let volume: Float }

    let engine = AVAudioEngine()
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: NT.sampleRate, channels: 1, interleaved: false)!
    private var players: [UUID: AVAudioPlayerNode] = [:]
    private var mixState: [UUID: (audible: Bool, pan: Float, volume: Float)] = [:]
    private let clickPlayer = AVAudioPlayerNode()
    private let synthPlayer = AVAudioPlayerNode()
    private lazy var clickHigh = Self.makeClick(frequency: 1600, format: format)
    private lazy var clickLow = Self.makeClick(frequency: 1100, format: format)

    /// Called on an audio thread with the peak of each output block.
    var onOutputPeak: ((Float) -> Void)?
    /// The output device changed (headphones plugged in, etc.); the engine has stopped.
    var onConfigurationChange: (() -> Void)?

    init() {
        engine.attach(clickPlayer); engine.attach(synthPlayer)
        engine.connect(clickPlayer, to: engine.mainMixerNode, format: format)
        engine.connect(synthPlayer, to: engine.mainMixerNode, format: format)
        clickPlayer.volume = 0.5
        installOutputTap()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.onConfigurationChange?()
        }
    }

    private func installOutputTap() {
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData?[0] else { return }
            var peak: Float = 0
            for i in 0..<Int(buf.frameLength) { peak = max(peak, abs(ch[i])) }
            self?.onOutputPeak?(peak)
        }
    }

    /// Plays through a specific output device (nil = the current system default). The engine is stopped around the change and the
    /// level tap is rebuilt, because the new device may run at a different sample rate.
    func setOutputDevice(_ device: AudioDeviceID?) throws {
        let wasRunning = engine.isRunning
        stopPlayers(); synthPlayer.stop()
        engine.stop()
        engine.mainMixerNode.removeTap(onBus: 0)
        defer { installOutputTap() }
        if let id = device ?? AudioDevices.defaultOutputID() { try engine.outputNode.auAudioUnit.setDeviceID(id) }
        if wasRunning { try ensureRunning() }
    }

    /// Time between scheduling a sample and it being heard. Used to line recordings up with what the player heard.
    var outputLatency: Double { engine.outputNode.presentationLatency }

    func ensureRunning() throws {
        guard !engine.isRunning else { return }
        engine.prepare()
        try engine.start()
        clickPlayer.play()       // must be playing before timed click buffers are scheduled; only legal while the engine runs
    }

    // MARK: layers

    private func player(for id: UUID) -> AVAudioPlayerNode {
        if let p = players[id] { return p }
        let p = AVAudioPlayerNode()
        engine.attach(p); engine.connect(p, to: engine.mainMixerNode, format: format)
        players[id] = p
        return p
    }
    func removePlayer(_ id: UUID) {
        guard let p = players.removeValue(forKey: id) else { return }
        p.stop(); engine.detach(p); mixState[id] = nil
    }
    func setAudible(_ id: UUID, _ on: Bool) { mixState[id, default: (true, 0, 1)].audible = on; apply(id) }
    func setVolume(_ id: UUID, _ volume: Float) { mixState[id, default: (true, 0, 1)].volume = volume; apply(id) }
    func setPan(_ id: UUID, _ pan: Float) { mixState[id, default: (true, 0, 1)].pan = pan; apply(id) }

    /// AVAudioMixerNode plays a mono source at full level in BOTH channels when pan is exactly 0, but uses an
    /// equal-power law (about 3 dB lower) for any other value, so a track would get quieter the moment you moved the
    /// slider off centre. Scaling the centre by 1/sqrt(2) makes the level continuous, and matches the export's pan law.
    private func apply(_ id: UUID) {
        guard let p = players[id], let s = mixState[id] else { return }
        p.pan = s.pan
        p.volume = s.audible ? s.volume * (s.pan == 0 ? 0.70710678 : 1) : 0
    }

    private func buffer(from samples: [Float], offset: Int = 0) -> AVAudioPCMBuffer? {
        let n = samples.count - offset
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        samples.withUnsafeBufferPointer { src in buf.floatChannelData![0].update(from: src.baseAddress! + offset, count: n) }
        return buf
    }

    /// Schedule every layer from `pos` and start them all at one host time.
    func play(items: [PlayItem], from pos: Double, atHostTime host: UInt64) throws {
        try ensureRunning()
        let offset = Int((pos * NT.sampleRate).rounded())
        var started: [AVAudioPlayerNode] = []
        for it in items {
            let p = player(for: it.id)
            p.stop()
            mixState[it.id] = (it.audible, it.pan, it.volume); apply(it.id)
            guard offset < it.samples.count, let buf = buffer(from: it.samples, offset: offset) else { continue }
            p.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
            started.append(p)
        }
        let t = AVAudioTime(hostTime: host)
        for p in started { p.play(at: t) }
    }
    // Anchor the new buffer to the running transport. Other players keep their clocks.
    func replacePlaying(_ item: PlayItem, origin: Double) {
        let p = player(for: item.id)
        let time = max(origin, Clock.now() + 0.02)
        let offset = Int(((time - origin) * NT.sampleRate).rounded())
        let tail = buffer(from: item.samples, offset: offset)
        p.stop()
        mixState[item.id] = (item.audible, item.pan, item.volume)
        apply(item.id)
        guard let tail else { return }
        p.scheduleBuffer(tail, at: nil)
        p.play(at: AVAudioTime(hostTime: Clock.host(time)))
    }

    func stopPlayers() { for p in players.values { p.stop() } }

    // MARK: synth fallback monitoring

    func beginSynth(firstChunk: [Float], atHostTime host: UInt64) throws {
        try ensureRunning()
        synthPlayer.stop()
        queueSynth(firstChunk)
        synthPlayer.play(at: AVAudioTime(hostTime: host))
    }
    func queueSynth(_ chunk: [Float]) {
        if let b = buffer(from: chunk) { synthPlayer.scheduleBuffer(b, at: nil, options: [], completionHandler: nil) }
    }
    func stopSynth() { synthPlayer.stop() }

    // MARK: metronome

    func scheduleClick(accent: Bool, hostTime: UInt64) {
        guard engine.isRunning else { return }
        clickPlayer.scheduleBuffer(accent ? clickHigh : clickLow, at: AVAudioTime(hostTime: hostTime), options: [], completionHandler: nil)
    }
    /// Drop clicks that were scheduled for the future (tempo changed, transport stopped).
    func clearClicks() {
        guard engine.isRunning else { return }
        clickPlayer.stop(); clickPlayer.play()
    }
    private static func makeClick(frequency: Double, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let n = Int(NT.sampleRate * 0.04)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buf.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let t = Double(i) / NT.sampleRate
            let square: Double = sin(2 * .pi * frequency * t) >= 0 ? 1 : -1
            buf.floatChannelData![0][i] = Float(square * exp(-t / 0.008) * 0.6)
        }
        return buf
    }
}
