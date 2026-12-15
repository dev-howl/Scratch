import SwiftUI

struct TransportDeckView: View {
    @Environment(AppModel.self) private var model

    @State private var tune = false
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                (Text("ARMED ") + Text(model.armedName).bold() + Text("  ·  INPUT ")
                 + Text(inputText).bold())
                    .font(Theme.pixel(10)).tracking(1.5).foregroundStyle(Theme.ink.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 12)
                Text(model.synth.isOpen ? "A-K PLAY · Z/X OCTAVE · TAB CLOSE" : model.drums.isOpen ? "A-K HIT PADS · CAPS LOCK CLOSE" : "SPACE STOPS · 1-9 ARM · ⌘Z UNDO").font(Theme.pixel(10)).tracking(1.5).foregroundStyle(Theme.ink.opacity(0.5)).lineLimit(1)
            }
            .padding(.horizontal, 40)

            HStack(alignment: .bottom, spacing: 15) {
                cap("TAB") {
                    Button { model.toggleSynth() } label: { Text("SYNTH").font(Theme.pixel(15)).frame(width: 108, height: 60) }
                        .buttonStyle(KeyCapStyle(fill: model.synth.isOpen ? Theme.mint : Theme.surface, foreground: model.synth.isOpen ? Color(hex: 0x231F20) : Theme.ink, pressed: model.synth.isOpen))
                        .disabled(model.isRecording || model.isArming)
                        .help("Open the synthesizer (Tab). Arm a synth track to record.")
                        .accessibilityLabel("Synthesizer")
                }
                cap("CAPS LOCK") {
                    Button { model.toggleDrums() } label: { Text("DRUMS").font(Theme.pixel(15)).frame(width: 108, height: 60) }
                        .buttonStyle(KeyCapStyle(fill: model.drums.isOpen ? Theme.mint : Theme.surface, foreground: model.drums.isOpen ? Color(hex: 0x231F20) : Theme.ink, pressed: model.drums.isOpen))
                        .disabled(model.isRecording || model.isArming)
                        .help("Open the drum machine (Caps Lock). Arm a drum track to record.")
                        .accessibilityLabel("Drum machine")
                }
                cap("AUDIO") {
                    let recorded = !model.isRecording && !model.audioTracks.isEmpty && !model.synth.isOpen && !model.drums.isOpen && (model.armedID == nil || model.audioTracks.contains { $0.id == model.armedID })
                    let available = recorded || !model.monitorIDs.isEmpty
                    let active = model.monitored.contains { $0.monitorTuning != nil } || model.audioTracks.contains { $0.tuning != nil }
                    Button { tune = true } label: { Text("AUTO TUNE").font(Theme.pixel(15)).frame(width: 108, height: 60) }
                        .buttonStyle(KeyCapStyle(fill: active ? Theme.mint : Theme.surface, foreground: active ? Color(hex: 0x231F20) : Theme.ink, pressed: active))
                        .disabled(!available || model.isArming)
                        .help("Pitch correction for monitored input or recorded audio")
                        .sheet(isPresented: $tune) { TunePanel().environment(model) }
                }
                cap("ENTER") {
                    Button { model.rewind() } label: { Text("|<<").font(Theme.pixel(18)).frame(width: 96, height: 60) }
                        .buttonStyle(KeyCapStyle(pressed: model.flashKey == "rew"))
                        .disabled(model.isRecording || model.isArming).accessibilityLabel("Rewind to 00:00.0")
                }
                cap("SPACE") {
                    Button { model.togglePlay() } label: {
                        Text(model.isPlaying && !model.isRecording ? "❚❚ PAUSE" : "▶ PLAY").font(Theme.pixel(18)).frame(width: 180, height: 60)
                    }
                    .buttonStyle(KeyCapStyle(pressed: model.flashKey == "play"))
                    .disabled(model.isRecording || model.isArming)
                }
                cap("R") { RecButton() }
            }
        }
        .padding(.top, 14).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(Theme.deck)
        .overlay(alignment: .top) { Rectangle().fill(Theme.ink).frame(height: 3) }
        .overlay(alignment: .topLeading) { screw.padding(.leading, 14).padding(.top, 16) }
        .overlay(alignment: .topTrailing) { screw.padding(.trailing, 14).padding(.top, 16) }
    }

    private var screw: some View {
        Circle().fill(Theme.screw).frame(width: 9, height: 9).overlay(Circle().strokeBorder(Theme.ink, lineWidth: 2))
    }

    private var inputText: String {
        if model.isRecording { return model.inputLabel }
        if model.synth.isOpen { return "SYNTH · \(model.synth.patch.name)" }
        if model.drums.isOpen { return "DRUMS · \(model.drums.kit.name)" }
        return model.inputLabel
    }

    private func cap<C: View>(_ hint: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 9) { content(); Text(hint).font(Theme.pixel(9)).tracking(1.5).foregroundStyle(Theme.ink.opacity(0.55)) }
    }
}

/// The big coral key. It pulses gently when idle and hard while recording.
private struct RecButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let pulse = 0.5 + 0.5 * sin(t * (model.isRecording ? 9 : 3))
            Button { model.toggleRecord() } label: {
                Text(model.isRecording ? "■ STOP" : model.isArming ? "… ARMING" : "● REC")
                    .font(Theme.pixel(22)).tracking(1).frame(width: 210, height: 76)
            }
            .buttonStyle(KeyCapStyle(fill: model.isRecording && pulse > 0.5 ? Color(hex: 0xFF2F2F) : Theme.coral, foreground: .white,
                                     lip: Theme.coralDark, pressed: model.flashKey == "rec"))
            .shadow(color: Theme.coral.opacity(model.isRecording ? 0.35 + 0.6 * pulse : 0.12 + 0.3 * pulse), radius: model.isRecording ? 16 : 9)
            .disabled(model.isArming)
            .accessibilityLabel(model.isRecording ? "Stop recording" : "Record")
        }
    }
}
