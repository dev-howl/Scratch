import SwiftUI
import ScratchCore

struct TopBarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 18) {
            HStack(spacing: 12) {
                ProjectNameField(model: model)
                SaveStatus()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OLEDView().fixedSize().layoutPriority(2)
            HStack(spacing: 10) {
                Button { Task { await model.saveProject() } } label: {
                    Text("SAVE").font(Theme.pixel(13)).tracking(1).frame(width: 96).padding(.vertical, 12)
                }
                .buttonStyle(KeyCapStyle(fill: Theme.blue, foreground: .white, lip: Theme.blueDark))
                .help("Save this project to a file you choose (⌘S)")
                .accessibilityLabel("Save project")
                Button { model.openExport() } label: {
                    Text("EXPORT").font(Theme.pixel(13)).tracking(1).frame(width: 96).padding(.vertical, 12)
                }
                .buttonStyle(KeyCapStyle(fill: Theme.blue, foreground: .white, lip: Theme.blueDark))
                .help("Export the stems and a full mix (⌘E)")
                .accessibilityLabel("Export stems").disabled(!model.anyAudio)
            }
            .fixedSize().layoutPriority(1)
            .disabled(model.isRecording || model.isArming || model.layers.isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .background(Theme.topBar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink).frame(height: 3) }
        .zIndex(5)
    }
}

private struct ProjectNameField: View {
    @Bindable var model: AppModel
    @FocusState private var focused: Bool
    @Environment(\.snapshotting) private var snapshotting

    var body: some View {
        if snapshotting { Text(model.projectName).font(Theme.mono(19)).foregroundStyle(Theme.ink).padding(.vertical, 4).padding(.horizontal, 4).frame(maxWidth: 300, alignment: .leading) } else { field }
    }

    private var field: some View {
        TextField("PROJECT", text: $model.projectName)
            .textFieldStyle(.plain)
            .font(Theme.mono(19)).foregroundStyle(Theme.ink)
            .focused($focused)
            .onSubmit { model.commitProjectName(); focused = false }
            .onChange(of: focused) { _, f in if !f { model.commitProjectName() } }
            .onChange(of: model.projectName) { _, v in if v != v.uppercased() { model.projectName = v.uppercased() } }
            .padding(.vertical, 4).padding(.horizontal, 4)
            .frame(maxWidth: 300)
            .background(focused ? Theme.tintButter : .clear)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.ink.opacity(focused ? 1 : 0.2)).frame(height: focused ? 3 : 2)
            }
            .accessibilityLabel("Project name")
    }
}

private struct SaveStatus: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        switch model.saveState {
        case .saved: Text("SAVED").sectionLabel().fixedSize()
        case .saving: Text("SAVING…").sectionLabel().fixedSize()
        case .failed: Text("NOT SAVED").sectionLabel(Theme.coral).fixedSize()
        }
    }
}

// MARK: - OLED readout

struct OLEDView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 14) {
            MeterView()
            TimecodeView(text: formatTime(model.displayPos))
            BPMBadge()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(shape.fill(Theme.oled))
        .overlay(alignment: .top) {                       // glossy glass highlight across the top
            LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom)
                .frame(height: 20)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 9, topTrailingRadius: 9))
                .padding(3).allowsHitTesting(false)
        }
        .overlay(shape.strokeBorder(Theme.ink, lineWidth: 3))
        .overlay(shape.stroke(Theme.coral, lineWidth: 3).padding(-3).opacity(model.isRecording ? 1 : 0))
        .background(shape.fill(Theme.shadow).offset(x: 4, y: 4))
        .anchorPreference(key: BPMAnchorKey.self, value: .bounds) { $0 }
    }
}

/// Pixel level bars: 12 columns of 7 segments. They follow the signal while playing or recording and breathe when idle.
private struct MeterView: View {
    @Environment(AppModel.self) private var model
    private static let profile: [Double] = [0.55, 0.8, 1, 0.95, 0.85, 0.7, 0.6, 0.5, 0.42, 0.34, 0.26, 0.2]
    private static let off = Color(hex: 0x23352B)

    var body: some View {
        let live = model.isPlaying || model.isRecording
        let level = Double(model.level)
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            Canvas { g, _ in
                let t = ctx.date.timeIntervalSinceReferenceDate
                for b in 0..<12 {
                    let segs: Int
                    if live {
                        let v = min(1, sqrt(level) * Self.profile[b] * (0.78 + 0.22 * sin(t * 9 + Double(b) * 1.7)))
                        segs = Int((v * 7).rounded())
                    } else { segs = sin(t / 0.52 + Double(b) * 0.9) > 0.8 ? 1 : 0 }
                    for s in 0..<7 {
                        g.fill(Path(CGRect(x: Double(b) * 8, y: 28 - Double(s + 1) * 4, width: 6, height: 3)),
                               with: .color(s < segs ? Theme.mint : Self.off))
                    }
                }
            }
        }
        .frame(width: 96, height: 28)
        .accessibilityHidden(true)
    }
}

/// A real bitmap font, so the timecode looks like pixel hardware without bundling a font file.
private struct TimecodeView: View {
    let text: String
    private static let glyphs: [Character: [String]] = [
        "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
        ":": ["0", "0", "1", "0", "1", "0", "0"],
        ".": ["0", "0", "0", "0", "0", "0", "1"],
    ]
    private let px: CGFloat = 4

    private var cells: Int { text.reduce(0) { $0 + (Self.glyphs[$1]?[0].count ?? 0) } + max(0, text.count - 1) }

    var body: some View {
        Canvas { g, _ in
            var glow = g
            glow.addFilter(.shadow(color: Theme.mint.opacity(0.7), radius: 6))
            var x: CGFloat = 0
            for ch in text {
                guard let rows = Self.glyphs[ch] else { continue }
                for (r, row) in rows.enumerated() {
                    for (c, bit) in row.enumerated() where bit == "1" {
                        let rect = CGRect(x: x + CGFloat(c) * px, y: CGFloat(r) * px, width: px, height: px)
                        glow.fill(Path(rect), with: .color(Theme.mint))
                    }
                }
                x += CGFloat(rows[0].count + 1) * px
            }
        }
        .frame(width: CGFloat(cells) * px, height: 7 * px)
        .accessibilityLabel("Timecode \(text)")
    }
}

private struct BPMBadge: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let set = model.bpm != nil
        Button { model.showBPM.toggle() } label: {
            Text(model.bpm.map { "\($0) BPM" } ?? "NO BPM")
                .font(Theme.pixel(12)).tracking(1).lineLimit(1).fixedSize()
                .foregroundStyle(set ? Theme.oled : Theme.mint)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(set ? Theme.mint : .clear))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.mint, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tempo")
    }
}

// MARK: - Tempo popover

struct BPMPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("TEMPO").sectionLabel(Theme.ink)
                Spacer()
                HStack(spacing: 8) {
                    stepButton("−", -1)
                    Text(model.bpm.map(String.init) ?? "--").font(Theme.pixel(28)).foregroundStyle(Theme.ink).frame(minWidth: 62)
                    stepButton("+", 1)
                }
            }
            Button { model.tapTempo() } label: {
                Text(model.tapCount > 0 && model.bpm == nil ? "TAP ×\(model.tapCount)" : "TAP TEMPO").font(Theme.pixel(13)).tracking(1)
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
            }
            .buttonStyle(KeyCapStyle(fill: Theme.tintMint))
            HStack {
                Text("TIME").sectionLabel(Theme.ink)
                Spacer()
                HStack(spacing: 8) {
                    ForEach([4, 3], id: \.self) { beats in
                        let on = model.beatsPerBar == beats
                        Button { model.setMeter(beats) } label: { Text("\(beats)/4").font(Theme.pixel(12)).tracking(1).padding(.horizontal, 10).padding(.vertical, 6) }
                            .buttonStyle(KeyCapStyle(fill: on ? Theme.mint : Theme.surface, foreground: on ? Color(hex: 0x231F20) : Theme.ink, radius: 8, pressed: on, border: 2.5, depth: 3))
                            .accessibilityLabel("\(beats) four time")
                    }
                }
            }
            HStack {
                Text("CLICK").sectionLabel(Theme.ink)
                Spacer()
                PixelToggle(isOn: Binding(get: { model.clickOn }, set: { model.setClick($0) }))
            }
            Text("Use wired headphones for best timing.").font(Theme.mono(11, .regular)).foregroundStyle(Theme.ink.opacity(0.72))
            HStack {
                Text(model.clickOn && model.bpm == nil ? "SET A TEMPO FIRST" : "").sectionLabel(Theme.coralDark)
                Spacer()
                Button("CLEAR BPM") { model.setBPM(nil); model.tapCount = 0 }
                    .buttonStyle(.plain).font(Theme.pixel(10)).underline().foregroundStyle(Theme.ink.opacity(0.65))
                    .disabled(model.bpm == nil)
            }
        }
        .padding(14).frame(width: 272)
        .background(shape.fill(Theme.surface))
        .overlay(shape.strokeBorder(Theme.ink, lineWidth: 3))
        .background(shape.fill(Theme.shadow).offset(x: 6, y: 6))
    }

    private func stepButton(_ label: String, _ delta: Int) -> some View {
        Button { model.nudgeBPM(NSEvent.modifierFlags.contains(.shift) ? delta * 5 : delta) } label: {
            Text(label).font(Theme.pixel(14)).frame(width: 28, height: 28)
        }
        .buttonStyle(KeyCapStyle(radius: 8))
    }
}

private struct PixelToggle: View {
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: 8).fill(isOn ? Theme.mint : Theme.dots)
                RoundedRectangle(cornerRadius: 4).fill(Theme.surface).frame(width: 18, height: 18)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.ink, lineWidth: 2)).padding(3)
            }
            .frame(width: 54, height: 28)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.ink, lineWidth: 3))
            .animation(.easeOut(duration: 0.12), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Metronome click").accessibilityValue(isOn ? "On" : "Off")
    }
}
