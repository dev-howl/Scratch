import SwiftUI
import AppKit
import CoreAudio
import Observation
import ScratchCore

/// User preferences: which audio devices to use, and light or dark.
@MainActor @Observable
final class SettingsModel {
    enum Appearance: String, CaseIterable { case system, light, dark
        var title: String { rawValue.uppercased() }
        var nsAppearance: NSAppearance? { switch self { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) } }
    }

    var appearance: Appearance { didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appearance"); NSApp.appearance = appearance.nsAppearance } }
    /// nil means "follow the system default device".
    @ObservationIgnored var onInputChange: (() -> Void)?
    var inputUID: String? { didSet { UserDefaults.standard.set(inputUID, forKey: "inputDeviceUID"); onInputChange?() } }
    var outputUID: String? { didSet { UserDefaults.standard.set(outputUID, forKey: "outputDeviceUID"); onOutputChange?() } }
    var inputChoice: InputChannelChoice { didSet { UserDefaults.standard.set(inputChoice.stored, forKey: "inputChannel"); onInputChange?() } }
    private(set) var devices: [AudioDeviceInfo] = []

    @ObservationIgnored var onOutputChange: (() -> Void)?
    @ObservationIgnored var onDevicesChanged: (() -> Void)?

    init() {
        let d = UserDefaults.standard
        appearance = Appearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .light          // light is the original look
        inputUID = d.string(forKey: "inputDeviceUID"); outputUID = d.string(forKey: "outputDeviceUID")
        inputChoice = d.object(forKey: "inputChannel") == nil ? .default : InputChannelChoice(stored: d.integer(forKey: "inputChannel"))
        NSApp.appearance = appearance.nsAppearance
        devices = AudioDevices.all()
        AudioDevices.observeChanges { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    }

    func refresh() { devices = AudioDevices.all(); onDevicesChanged?() }

    // MARK: lookups

    var inputDevices: [AudioDeviceInfo] { devices.filter(\.hasInput) }
    var outputDevices: [AudioDeviceInfo] { devices.filter(\.hasOutput) }
    func device(uid: String?) -> AudioDeviceInfo? { uid.flatMap { u in devices.first { $0.uid == u } } }
    var defaultInput: AudioDeviceInfo? { AudioDevices.defaultInputID().flatMap { id in devices.first { $0.id == id } } }
    var defaultOutput: AudioDeviceInfo? { AudioDevices.defaultOutputID().flatMap { id in devices.first { $0.id == id } } }

    /// The input that will actually be used: the chosen one if it is still plugged in, otherwise the system default.
    var activeInput: AudioDeviceInfo? { device(uid: inputUID) ?? defaultInput }
    var activeOutput: AudioDeviceInfo? { device(uid: outputUID) ?? defaultOutput }
    /// nil = let the system decide.
    var inputDeviceID: AudioDeviceID? { device(uid: inputUID)?.id }
    var outputDeviceID: AudioDeviceID? { device(uid: outputUID)?.id }
    var inputChannelCount: Int { activeInput?.inputChannels ?? 1 }
    var inputChoices: [InputChannelChoice] { inputChannelChoices(forChannelCount: inputChannelCount) }
    /// The saved channel might not exist on a different device; this is what is really recorded.
    var effectiveChoice: InputChannelChoice {
        if case .channel(let c) = inputChoice, c >= inputChannelCount { return .channel(max(0, inputChannelCount - 1)) }
        if case .mixFirstTwo = inputChoice, inputChannelCount < 2 { return .channel(0) }
        return inputChoice
    }
    var inputSummary: String {
        let name = activeInput?.name ?? "MIC"
        return inputChannelCount > 1 ? "\(name) · \(effectiveChoice.title())" : name
    }
}
