import AVFoundation
import CoreAudio
import Observation
import ScratchCore

/// A live level for the chosen input and channel, so you can check a source is arriving before you record.
@MainActor @Observable
final class InputMeter {
    private(set) var level: Float = 0
    private(set) var running = false
    private(set) var message: String?
    private(set) var latencyMs: Double?
    @ObservationIgnored private var engine: AVAudioEngine?

    func start(deviceID: AudioDeviceID?, choice: InputChannelChoice) async {
        stop()
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            if await !AVCaptureDevice.requestAccess(for: .audio) { message = "Microphone access was declined."; return }
        default:
            message = "Microphone access is off. Allow Scratch in System Settings ▸ Privacy & Security ▸ Microphone."; return
        }
        let e = AVAudioEngine()
        do {
            let input = e.inputNode
            if let deviceID { try input.auAudioUnit.setDeviceID(deviceID) }
            let hw = input.outputFormat(forBus: 0)
            guard hw.sampleRate > 0, hw.channelCount > 0 else { message = "That device has no inputs."; return }
            input.installTap(onBus: 0, bufferSize: 1024, format: hw) { [weak self] buf, _ in
                guard let data = buf.floatChannelData else { return }
                let n = Int(buf.frameLength), count = Int(buf.format.channelCount)
                var peak: Float = 0
                switch choice {
                case .channel(let c):
                    let ch = data[min(max(0, c), count - 1)]
                    for i in 0..<n { peak = max(peak, abs(ch[i])) }
                case .mixFirstTwo:
                    let a = data[0], b = data[count > 1 ? 1 : 0]
                    for i in 0..<n { peak = max(peak, abs((a[i] + b[i]) * 0.5)) }
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { guard let self else { return }; self.level = max(peak, self.level * 0.82) } }
            }
            e.prepare(); try e.start()
            engine = e; running = true; message = nil
            latencyMs = (input.presentationLatency) * 1000
        } catch {
            message = "Could not open that input: \(error.localizedDescription)"
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil
        running = false; level = 0
    }
}
