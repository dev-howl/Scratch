import SwiftUI
import AppKit
import ScratchCore

/// The synthesizer front panel: presets, oscillators, filter, envelopes, LFO, and a playable keyboard.
struct SynthPanelView: View {
    static let height: CGFloat = InstrumentPanel.height
    @Environment(AppModel.self) private var model
    @Environment(\.snapshotting) private var snapshotting
    private var synth: SynthModel { model.synth }

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 8) { osc1; osc2; mix; lfo; Spacer(minLength: 0) }
                HStack(alignment: .top, spacing: 8) { filter; filterEnv; ampEnv; Spacer(minLength: 0) }
            }
            .padding(.horizontal, 16).padding(.top, 2)
            PianoView().frame(height: 64).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
        }
        .frame(height: Self.height)
        .background(Theme.topBar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.ink).frame(height: 3) }
    }

    // MARK: header: presets, mono/poly, octave

    private var header: some View {
        HStack(spacing: 8) {
            Text("SYNTH").font(Theme.pixel(11)).tracking(2).foregroundStyle(Theme.onInk)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.ink))
            ForEach(SynthPatch.factory, id: \.name) { p in
                let active = synth.patch.name == p.name
                Button { synth.load(p) } label: { Text(p.name).font(Theme.pixel(11)).tracking(1).padding(.horizontal, 10).padding(.vertical, 6) }
                    .buttonStyle(KeyCapStyle(fill: active ? Theme.mint : Theme.surface, foreground: active ? Color(hex: 0x231F20) : Theme.ink, radius: 8, pressed: active, border: 2.5, depth: 3))
            }
            userMenu
            if synth.isEdited {
                Text("• EDITED").font(Theme.pixel(9)).tracking(1).foregroundStyle(Theme.coralDark)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                modeKey("MONO", on: synth.patch.mono) { synth.patch.mono = true }
                modeKey("POLY", on: !synth.patch.mono) { synth.patch.mono = false }
            }
            HStack(spacing: 6) {
                Text("OCT").font(Theme.pixel(9)).tracking(1).foregroundStyle(Theme.ink.opacity(0.6)).lineLimit(1).fixedSize()
                smallKey("−") { synth.octaveDown() }
                Text("C\(synth.octave)").font(Theme.pixel(12)).foregroundStyle(Theme.ink).frame(width: 30)
                smallKey("+") { synth.octaveUp() }
            }
            Button { model.toggleSynth() } label: { Text("X").font(Theme.pixel(11)).frame(width: 22, height: 22) }
                .buttonStyle(KeyCapStyle(radius: 6, border: 2.5, depth: 3)).help("Close the synth (Tab)").accessibilityLabel("Close synth")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func modeKey(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Theme.pixel(10)).tracking(1).padding(.horizontal, 8).padding(.vertical, 6) }
            .buttonStyle(KeyCapStyle(fill: on ? Theme.butter : Theme.surface, foreground: on ? Color(hex: 0x231F20) : Theme.ink, radius: 8, pressed: on, border: 2.5, depth: 3))
    }
    private func smallKey(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Theme.pixel(12)).frame(width: 22, height: 22) }
            .buttonStyle(KeyCapStyle(radius: 6, border: 2.5, depth: 3))
    }

    @ViewBuilder private var userMenu: some View {
        if snapshotting { Text("MY SOUNDS ▾").font(Theme.pixel(11)).tracking(1).foregroundStyle(Theme.ink).padding(.horizontal, 10).padding(.vertical, 6).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.ink, lineWidth: 2.5)) } else { userMenuControl }
    }

    private var userMenuControl: some View {
        Menu {
            ForEach(synth.userPresets, id: \.name) { p in Button(p.name) { synth.load(p) } }
            if !synth.userPresets.isEmpty { Divider() }
            Button("Save current sound…") { saveCurrentSound() }
            if synth.userPresets.contains(where: { $0.name == synth.patch.name }) {
                Button("Delete “\(synth.patch.name)”", role: .destructive) { synth.deletePreset(named: synth.patch.name); synth.load(.lead) }
            }
        } label: {
            Text("MY SOUNDS ▾").font(Theme.pixel(11)).tracking(1).padding(.horizontal, 10).padding(.vertical, 6)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(KeyCapStyle(radius: 8, border: 2.5, depth: 3))
        .fixedSize()
    }

    private func saveCurrentSound() {
        let alert = NSAlert()
        alert.messageText = "Save this sound"
        alert.informativeText = "Give it a name. Saving over one of your own sounds with the same name replaces it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "MY LEAD"
        if synth.isEdited { field.stringValue = "" } else { field.stringValue = synth.patch.name }
        alert.accessoryView = field
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        switch synth.savePreset(named: field.stringValue) {
        case .saved: model.toast("SAVED SOUND “\(synth.patch.name)”")
        case .reservedName: model.toast("THAT NAME BELONGS TO A BUILT-IN SOUND. PICK ANOTHER.")
        case .empty: model.toast("GIVE THE SOUND A NAME FIRST.")
        }
    }

    // MARK: modules

    private func module<C: View>(_ title: String, tint: Color, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Theme.pixel(9)).tracking(1.5).foregroundStyle(Theme.ink.opacity(0.7))
            HStack(alignment: .top, spacing: 4) { content() }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink, lineWidth: 2.5))
    }

    private var osc1: some View {
        module("OSC 1", tint: Theme.tintTangerine) {
            waves(\.osc1.wave)
            octaveKnob(\.osc1.octave)
            knob("LEVEL", \.osc1.level, SynthRanges.unit, pct)
        }
    }
    private var osc2: some View {
        module("OSC 2", tint: Theme.tintTangerine) {
            waves(\.osc2.wave)
            octaveKnob(\.osc2.octave)
            knob("DETUNE", \.osc2.detuneCents, SynthRanges.detune) { String(format: "%+.0f ct", $0) }
            knob("LEVEL", \.osc2.level, SynthRanges.unit, pct)
        }
    }
    private var mix: some View {
        module("MIX", tint: Theme.surface) {
            knob("NOISE", \.noise, SynthRanges.unit, pct)
            knob("GLIDE", \.glide, SynthRanges.glide, seconds)
            knob("VOLUME", \.volume, SynthRanges.unit, pct)
        }
    }
    private var lfo: some View {
        module("LFO", tint: Theme.tintButter) {
            waves(\.lfo.wave)
            knob("RATE", \.lfo.rateHz, SynthRanges.lfoRate) { $0 < 10 ? String(format: "%.1f Hz", $0) : String(format: "%.0f Hz", $0) }
            knob("PITCH", \.lfo.pitchCents, SynthRanges.vibrato) { String(format: "%.0f ct", $0) }
            knob("FILTER", \.lfo.filterOctaves, SynthRanges.wobble) { String(format: "%.1f oct", $0) }
        }
    }
    private var filter: some View {
        module("FILTER", tint: Theme.tintMint) {
            knob("CUTOFF", \.filter.cutoffHz, SynthRanges.cutoff) { $0 >= 1000 ? String(format: "%.1f kHz", $0 / 1000) : String(format: "%.0f Hz", $0) }
            knob("RES", \.filter.resonance, SynthRanges.unit, pct)
            knob("ENV", \.filter.envAmount, SynthRanges.envAmount) { String(format: "%.1f oct", $0) }
            knob("KEY", \.filter.keyTrack, SynthRanges.unit, pct)
        }
    }
    private var filterEnv: some View {
        module("FILTER ENV", tint: Theme.tintPeriwinkle) {
            knob("A", \.filterEnv.attack, SynthRanges.time, seconds)
            knob("D", \.filterEnv.decay, SynthRanges.time, seconds)
            knob("S", \.filterEnv.sustain, SynthRanges.unit, pct)
            knob("R", \.filterEnv.release, SynthRanges.time, seconds)
        }
    }
    private var ampEnv: some View {
        module("AMP ENV", tint: Theme.tintPeriwinkle) {
            knob("A", \.ampEnv.attack, SynthRanges.time, seconds)
            knob("D", \.ampEnv.decay, SynthRanges.time, seconds)
            knob("S", \.ampEnv.sustain, SynthRanges.unit, pct)
            knob("R", \.ampEnv.release, SynthRanges.time, seconds)
        }
    }

    // MARK: control builders

    private let pct: (Double) -> String = { String(format: "%.0f%%", $0 * 100) }
    private let seconds: (Double) -> String = { $0 < 1 ? String(format: "%.0f ms", $0 * 1000) : String(format: "%.2f s", $0) }

    private func knob(_ label: String, _ kp: WritableKeyPath<SynthPatch, Double>, _ range: ParamRange, _ format: @escaping (Double) -> String) -> some View {
        Knob(label: label, value: synth.patch[keyPath: kp], range: range, steps: nil, format: format,
             reset: SynthPatch.initPatch[keyPath: kp]) { synth.patch[keyPath: kp] = $0 }
    }
    private func octaveKnob(_ kp: WritableKeyPath<SynthPatch, Int>) -> some View {
        Knob(label: "OCT", value: Double(synth.patch[keyPath: kp]), range: ParamRange(-2, 2), steps: 4, format: { String(format: "%+.0f", $0) },
             reset: Double(SynthPatch.initPatch[keyPath: kp])) { synth.patch[keyPath: kp] = Int($0.rounded()) }
    }
    private func waves(_ kp: WritableKeyPath<SynthPatch, Waveform>) -> some View {
        WavePicker(selection: synth.patch[keyPath: kp]) { synth.patch[keyPath: kp] = $0 }
    }
}

// MARK: - Knob

/// A rotary control: drag up or down, hold Shift for fine control, double-click to reset.
struct Knob: View {
    let label: String
    let value: Double
    let range: ParamRange
    let steps: Int?
    let format: (Double) -> String
    let reset: Double
    var diameter: CGFloat = 38
    var compact = false                         // no caption underneath (the column header names it)
    let onChange: (Double) -> Void
    @State private var startNorm: Double?

    var body: some View {
        let n = range.normalized(value)
        VStack(spacing: 3) {
            ZStack {
                Circle().trim(from: 0, to: 0.75).rotation(.degrees(135))
                    .stroke(Theme.ink.opacity(0.16), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                Circle().trim(from: 0, to: 0.75 * n).rotation(.degrees(135))
                    .stroke(Theme.coral, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                Circle().fill(Theme.surface).padding(7)
                Circle().strokeBorder(Theme.ink, lineWidth: 2).padding(7)
                Capsule().fill(Theme.ink).frame(width: 2.5, height: 8).offset(y: -6)
                    .rotationEffect(.degrees(-135 + 270 * n))
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if startNorm == nil { startNorm = n }
                    let fine = NSEvent.modifierFlags.contains(.shift) ? 0.2 : 1.0
                    var nn = clamp((startNorm ?? n) - Double(g.translation.height) / 150 * fine, 0, 1)
                    if let steps { nn = (nn * Double(steps)).rounded() / Double(steps) }
                    onChange(range.value(nn))
                }
                .onEnded { _ in startNorm = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(reset) })
            // While you drag, the label becomes the value, like a hardware display.
            if !compact {
                Text(startNorm != nil ? format(value) : label).font(Theme.pixel(8)).tracking(0.5)
                    .foregroundStyle(startNorm != nil ? Theme.coralDark : Theme.ink.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 46)
            }
        }
        .frame(width: compact ? diameter : 46)
        .help("\(label): \(format(value)). Drag to change, Shift for fine, double-click to reset.")
        .accessibilityElement().accessibilityLabel(label).accessibilityValue(format(value))
        .accessibilityAdjustableAction { dir in
            let step = steps.map { 1 / Double($0) } ?? 0.05
            onChange(range.value(clamp(n + (dir == .increment ? step : -step), 0, 1)))
        }
    }
}

// MARK: - Waveform picker

private struct WaveIcon: Shape {
    let wave: Waveform
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + w * x, y: r.minY + h * y) }
        switch wave {
        case .sine:
            p.move(to: pt(0, 0.5))
            for i in 0...24 { let x = Double(i) / 24; p.addLine(to: pt(x, 0.5 - 0.42 * sin(x * 2 * .pi))) }
        case .saw: p.move(to: pt(0, 0.9)); p.addLine(to: pt(0.5, 0.1)); p.addLine(to: pt(0.5, 0.9)); p.addLine(to: pt(1, 0.1)); p.addLine(to: pt(1, 0.9))
        case .square:
            p.move(to: pt(0, 0.9)); p.addLine(to: pt(0, 0.1)); p.addLine(to: pt(0.5, 0.1)); p.addLine(to: pt(0.5, 0.9)); p.addLine(to: pt(1, 0.9)); p.addLine(to: pt(1, 0.1))
        case .triangle: p.move(to: pt(0, 0.5)); p.addLine(to: pt(0.25, 0.1)); p.addLine(to: pt(0.75, 0.9)); p.addLine(to: pt(1, 0.5))
        }
        return p
    }
}

private struct WavePicker: View {
    let selection: Waveform
    let onSelect: (Waveform) -> Void
    var body: some View {
        let cols = [GridItem(.fixed(26), spacing: 5), GridItem(.fixed(26), spacing: 5)]
        LazyVGrid(columns: cols, spacing: 5) {
            ForEach(Waveform.allCases, id: \.self) { w in
                let on = selection == w
                Button { onSelect(w) } label: {
                    WaveIcon(wave: w).stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .padding(5).frame(width: 26, height: 22)
                }
                .buttonStyle(KeyCapStyle(fill: on ? Theme.mint : Theme.surface, radius: 5, pressed: on, border: 2, depth: 2))
                .help(w.rawValue.capitalized).accessibilityLabel(w.rawValue)
            }
        }
        .frame(width: 57)
        .padding(.trailing, 4)
    }
}

// MARK: - Keyboard

private struct PianoLayout {
    let size: CGSize
    static let span = 24                                              // two octaves plus the top C
    static let black: Set<Int> = [1, 3, 6, 8, 10]
    let whites: [Int] = (0...span).filter { !black.contains($0 % 12) }
    var whiteW: CGFloat { size.width / CGFloat(whites.count) }
    var blackW: CGFloat { whiteW * 0.6 }
    var blackH: CGFloat { size.height * 0.62 }
    func rect(of semi: Int) -> CGRect {
        if Self.black.contains(semi % 12), let i = whites.firstIndex(of: semi - 1) {
            return CGRect(x: CGFloat(i + 1) * whiteW - blackW / 2, y: 0, width: blackW, height: blackH)
        }
        let i = whites.firstIndex(of: semi) ?? 0
        return CGRect(x: CGFloat(i) * whiteW, y: 0, width: whiteW, height: size.height)
    }
    func semitone(at p: CGPoint) -> Int? {
        for s in 0...Self.span where Self.black.contains(s % 12) && rect(of: s).contains(p) { return s }
        for s in 0...Self.span where !Self.black.contains(s % 12) && rect(of: s).contains(p) { return s }
        return nil
    }
}

private struct PianoView: View {
    @Environment(AppModel.self) private var model
    @State private var held: Int?
    /// Which computer key plays which semitone from the octave's C, shown on the keys as a reminder.
    private static let hints: [Int: String] = [0: "A", 1: "W", 2: "S", 3: "E", 4: "D", 5: "F", 6: "T", 7: "G", 8: "Y", 9: "H", 10: "U", 11: "J", 12: "K", 13: "O", 14: "L", 15: "P", 16: ";"]

    var body: some View {
        let synth = model.synth
        let pressed = synth.pressed, base = synth.baseNote
        GeometryReader { geo in
            let layout = PianoLayout(size: geo.size)
            Canvas { g, _ in
                let isOn: (Int) -> Bool = { pressed.contains(base + $0) }
                for s in 0...PianoLayout.span where !PianoLayout.black.contains(s % 12) {
                    let r = layout.rect(of: s)
                    g.fill(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0), cornerRadii: .init(bottomLeading: 5, bottomTrailing: 5)), with: .color(isOn(s) ? Theme.mint : Theme.ivory))
                    g.stroke(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0), cornerRadii: .init(bottomLeading: 5, bottomTrailing: 5)), with: .color(Theme.pianoInk), lineWidth: 2)
                    if let h = Self.hints[s] { g.draw(Text(h).font(Theme.pixel(9)).foregroundStyle(Theme.pianoInk.opacity(0.45)), at: CGPoint(x: r.midX, y: r.maxY - 9)) }
                    if s % 12 == 0 { g.draw(Text("C\(base / 12 - 1 + s / 12)").font(Theme.pixel(8)).foregroundStyle(Theme.pianoInk.opacity(0.4)), at: CGPoint(x: r.midX, y: r.maxY - 21)) }
                }
                for s in 0...PianoLayout.span where PianoLayout.black.contains(s % 12) {
                    let r = layout.rect(of: s)
                    let shape = Path(roundedRect: r, cornerRadii: .init(bottomLeading: 4, bottomTrailing: 4))
                    g.fill(shape, with: .color(isOn(s) ? Theme.coral : Theme.pianoInk))
                    if let h = Self.hints[s] { g.draw(Text(h).font(Theme.pixel(8)).foregroundStyle(.white.opacity(0.6)), at: CGPoint(x: r.midX, y: r.maxY - 8)) }
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let note = layout.semitone(at: v.location).map { base + $0 }
                    guard note != held else { return }
                    if let old = held { synth.noteOff(old) }                         // dragging across keys glides from note to note
                    if let note { synth.noteOn(note) }
                    held = note
                }
                .onEnded { _ in if let old = held { synth.noteOff(old) }; held = nil })
        }
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink, lineWidth: 2.5).allowsHitTesting(false))
        .accessibilityLabel("Keyboard")
    }
}

/// Both instrument panels (synth, drums) share one height, so switching between them never resizes the window.
enum InstrumentPanel { static let height: CGFloat = 330 }
