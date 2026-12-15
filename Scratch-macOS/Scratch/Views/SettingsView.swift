import SwiftUI
import ScratchCore

/// Audio devices and appearance. Opens from the gear in the title bar, or ⌘, from the app menu.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var meter = InputMeter()
    @Environment(\.snapshotting) private var snapshotting
    private var settings: SettingsModel { model.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("SETTINGS").font(Theme.pixel(13)).tracking(3).foregroundStyle(Theme.onInk)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.ink))

            card("AUDIO INPUT") {
                row("DEVICE") {
                    menu(current: settings.inputUID == nil ? "System default" + (settings.defaultInput.map { " · \($0.name)" } ?? "") : (settings.device(uid: settings.inputUID)?.name ?? "Not connected, using default")) {
                        choice("System default" + (settings.defaultInput.map { " · \($0.name)" } ?? ""), selected: settings.inputUID == nil) { settings.inputUID = nil }
                        Divider()
                        ForEach(settings.inputDevices) { d in
                            choice("\(d.name)  (\(d.inputChannels) in\(d.transport.isEmpty ? "" : ", \(d.transport)"))", selected: settings.inputUID == d.uid) { settings.inputUID = d.uid }
                        }
                    }
                }
                row("CHANNEL") {
                    menu(current: settings.effectiveChoice.title()) {
                        ForEach(settings.inputChoices, id: \.stored) { c in
                            choice(c.title(), selected: settings.effectiveChoice == c) { settings.inputChoice = c }
                        }
                    }
                }
                row("LEVEL") { levelBar }
                if let m = meter.message { Text(m).font(Theme.mono(11, .regular)).foregroundStyle(Theme.coralDark).fixedSize(horizontal: false, vertical: true) }
                Text(settings.inputChannelCount > 1
                     ? "This device has \(settings.inputChannelCount) inputs. Scratch records one at a time, as a mono layer."
                     : "Play or speak and watch the level to check the source is arriving.")
                    .font(Theme.mono(11, .regular)).foregroundStyle(Theme.ink.opacity(0.65)).fixedSize(horizontal: false, vertical: true)
            }

            card("AUDIO OUTPUT") {
                row("DEVICE") {
                    menu(current: settings.outputUID == nil ? "System default" + (settings.defaultOutput.map { " · \($0.name)" } ?? "") : (settings.device(uid: settings.outputUID)?.name ?? "Not connected, using default")) {
                        choice("System default" + (settings.defaultOutput.map { " · \($0.name)" } ?? ""), selected: settings.outputUID == nil) { settings.outputUID = nil }
                        Divider()
                        ForEach(settings.outputDevices) { d in
                            choice("\(d.name)  (\(d.outputChannels) out\(d.transport.isEmpty ? "" : ", \(d.transport)"))", selected: settings.outputUID == d.uid) { settings.outputUID = d.uid }
                        }
                    }
                }
                Text(model.isRecording ? "Stop recording to change the output." : "Changing the output stops playback. Wired headphones or an interface give the tightest timing; Bluetooth adds delay.")
                    .font(Theme.mono(11, .regular)).foregroundStyle(Theme.ink.opacity(0.65)).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(model.isRecording || model.isArming)

            card("APPEARANCE") {
                HStack(spacing: 10) {
                    ForEach(SettingsModel.Appearance.allCases, id: \.self) { a in
                        let on = settings.appearance == a
                        Button { settings.appearance = a } label: {
                            Text(a.title).font(Theme.pixel(12)).tracking(1).frame(maxWidth: .infinity).padding(.vertical, 10)
                        }
                        .buttonStyle(KeyCapStyle(fill: on ? Theme.mint : Theme.surface, foreground: on ? Color(hex: 0x231F20) : Theme.ink, radius: 9, pressed: on))
                        .accessibilityLabel("\(a.title.lowercased()) appearance")
                    }
                }
                Text("System follows your Mac's light or dark setting.").font(Theme.mono(11, .regular)).foregroundStyle(Theme.ink.opacity(0.65))
            }
        }
        .padding(22).frame(width: 600)
        .background(Theme.window)
        .task(id: meterKey) { await restartMeter() }
        .onDisappear { meter.stop() }
    }

    // MARK: pieces

    /// Re-run the meter whenever the chosen device or channel changes.
    private var meterKey: String { "\(settings.inputUID ?? "default")|\(settings.effectiveChoice.stored)|\(settings.devices.count)|\(model.isRecording)" }

    private func restartMeter() async {
        guard !model.isRecording, !model.isArming else { meter.stop(); return }
        await meter.start(deviceID: settings.inputDeviceID, choice: settings.effectiveChoice)
    }

    private var levelBar: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            let level = Double(meter.level)
            HStack(spacing: 10) {
                Canvas { g, size in
                    let segs = 24, w = (size.width - CGFloat(segs - 1) * 2) / CGFloat(segs)
                    let lit = Int((min(1, sqrt(level) * 1.1) * Double(segs)).rounded())
                    for i in 0..<segs {
                        let color: Color = i >= segs - 3 ? Theme.coral : i >= segs - 7 ? Theme.butter : Theme.mint
                        g.fill(Path(roundedRect: CGRect(x: CGFloat(i) * (w + 2), y: 0, width: w, height: size.height), cornerRadius: 2),
                               with: .color(i < lit && meter.running ? color : Theme.ink.opacity(0.14)))
                    }
                }
                .frame(height: 16)
                Text(meter.running ? (level > 0.00002 ? "\(Int((20 * log10(level)).rounded())) dB" : "-∞ dB") : "OFF")
                    .font(Theme.pixel(10)).foregroundStyle(Theme.ink.opacity(0.7)).frame(width: 52, alignment: .trailing)
            }
        }
    }

    private func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.pixel(10)).tracking(2).foregroundStyle(Theme.ink.opacity(0.7))
            content()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.topBar))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink, lineWidth: 2.5))
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(label).font(Theme.pixel(10)).tracking(1.5).foregroundStyle(Theme.ink.opacity(0.7)).frame(width: 74, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func menu<C: View>(current: String, @ViewBuilder _ items: () -> C) -> some View {
        if snapshotting {
            HStack { Text(current).font(Theme.mono(12)).foregroundStyle(Theme.ink).lineLimit(1); Spacer(minLength: 6); Text("▾").font(Theme.pixel(11)).foregroundStyle(Theme.ink) }
                .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.ink, lineWidth: 2.5))
        } else { menuControl(current: current, items) }
    }

    private func menuControl<C: View>(current: String, @ViewBuilder _ items: () -> C) -> some View {
        Menu { items() } label: {
            HStack {
                Text(current).font(Theme.mono(12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text("▾").font(Theme.pixel(11))
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(KeyCapStyle(radius: 9, border: 2.5, depth: 3))
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { if selected { Label(title, systemImage: "checkmark") } else { Text(title) } }
    }
}
