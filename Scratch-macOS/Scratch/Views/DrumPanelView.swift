import SwiftUI
import ScratchCore

/// Pads, voice controls and a paintable step grid.
struct DrumPanelView: View {
    static let height: CGFloat = InstrumentPanel.height
    @Environment(AppModel.self) private var model
    @State private var stroke = DrumStroke()
    private var drums: DrumModel { model.drums }
    private static let keyLetters = ["A", "S", "D", "F", "G", "H", "J", "K"]

    var body: some View {
        VStack(spacing: 0) {
            header
            columnHeads
            HStack(spacing: 8) {
                VStack(spacing: 4) { ForEach(DrumVoice.allCases, id: \.rawValue) { row($0) } }
                    .fixedSize(horizontal: true, vertical: false)
                patternGrid
            }.padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
        .frame(height: Self.height)
        .background(Theme.topBar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.ink).frame(height: 3) }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 8) {
            Text("DRAG TO ADD OR ERASE").font(Theme.pixel(9)).tracking(1).foregroundStyle(Theme.ink.opacity(0.6))
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Text("TIME").font(Theme.pixel(9)).tracking(1).foregroundStyle(Theme.ink.opacity(0.6))
                ForEach([4, 3], id: \.self) { beats in
                    let on = model.beatsPerBar == beats
                    Button { model.setMeter(beats) } label: { Text("\(beats)/4").font(Theme.pixel(10)).padding(.horizontal, 7).padding(.vertical, 5) }
                        .buttonStyle(KeyCapStyle(fill: on ? Theme.mint : Theme.surface, foreground: on ? Color(hex: 0x231F20) : Theme.ink, radius: 7, pressed: on, border: 2.5, depth: 3))
                }
            }
            tempoReadout
            Knob(label: "SWING", value: drums.kit.swing, range: SynthRanges.unit, steps: nil, format: { String(format: "%.0f%%", $0 * 100) },
                 reset: 0, diameter: 28) { var k = drums.kit; k.swing = $0; drums.kit = k }
            Knob(label: "VOLUME", value: drums.kit.volume, range: SynthRanges.unit, steps: nil, format: { String(format: "%.0f%%", $0 * 100) },
                 reset: 0.8, diameter: 28) { var k = drums.kit; k.volume = $0; drums.kit = k }
            Button { drums.clearPattern() } label: {
                Text("CLEAR ALL").font(Theme.pixel(10)).tracking(0.6).padding(.horizontal,10).padding(.vertical,6)
            }
            .buttonStyle(KeyCapStyle(fill: Theme.tintRose,radius: 7,border: 2,depth: 3))
            .disabled(drums.kit.isPatternEmpty())
            .help("Clear every drum step")
            Button { model.toggleDrums() } label: { Text("X").font(Theme.pixel(11)).frame(width: 22, height: 22) }
                .buttonStyle(KeyCapStyle(radius: 6, border: 2.5, depth: 3)).help("Close the drum machine (Caps Lock)").accessibilityLabel("Close drums")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    /// The sequencer follows the project tempo; with none set it runs at 100 and says so.
    private var tempoReadout: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("\(model.bpm ?? 100) BPM").font(Theme.pixel(12)).foregroundStyle(Theme.ink)
            Text(model.bpm == nil ? "NO TEMPO SET · USING 100" : "\(model.beatsPerBar)/4 · FROM THE TOP BAR").font(Theme.pixel(8)).tracking(1).foregroundStyle(Theme.ink.opacity(0.55))
        }
        .padding(.trailing, 6)
    }

    private var columnHeads: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 104)
            HStack(spacing: 6) { ForEach(["TUNE", "DECAY", "LEVEL"], id: \.self) { Text($0).font(Theme.pixel(8)).tracking(0.5).frame(width: 30) } }
            HStack(spacing: 8) {
                ForEach(0..<model.beatsPerBar, id: \.self) { beat in
                    Text("\(beat + 1)").font(Theme.pixel(9)).foregroundStyle(Theme.ink.opacity(0.55)).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 3)
                }
            }
        }
        .foregroundStyle(Theme.ink.opacity(0.6))
        .padding(.horizontal, 16).padding(.bottom, 2)
    }

    // MARK: one drum

    private func row(_ v: DrumVoice) -> some View {
        let i = v.rawValue
        let s = drums.kit.voices[i]
        return HStack(spacing: 8) {
            Button { drums.hit(v) } label: {
                HStack(spacing: 6) {
                    Text(Self.keyLetters[i]).font(Theme.pixel(9)).foregroundStyle(Theme.onInk).frame(width: 16, height: 16)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.ink))
                    Text(v.title).font(Theme.pixel(9)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).frame(width: 104, height: 24)
            }
            .buttonStyle(KeyCapStyle(fill: Theme.surface, radius: 7, pressed: drums.flashing.contains(i), pressedFill: Theme.layerBG(i), border: 2.5, depth: 2))
            .help("Hit \(v.title.lowercased()) (key \(Self.keyLetters[i]))")

            HStack(spacing: 6) {
                Knob(label: "TUNE", value: s.tune, range: ParamRange(-12, 12), steps: nil, format: { String(format: "%+.1f st", $0) }, reset: 0, diameter: 24, compact: true) { x in drums.setVoice(v) { $0.tune = x } }
                    .frame(width: 30)
                Knob(label: "DECAY", value: s.decay, range: ParamRange(0.4, 2.5, .exponential), steps: nil, format: { String(format: "×%.2f", $0) }, reset: 1, diameter: 24, compact: true) { x in drums.setVoice(v) { $0.decay = x } }
                    .frame(width: 30)
                Knob(label: "LEVEL", value: s.level, range: SynthRanges.unit, steps: nil, format: { String(format: "%.0f%%", $0 * 100) }, reset: 0.8, diameter: 24, compact: true) { x in drums.setVoice(v) { $0.level = x } }
                    .frame(width: 30)
            }

        }
        .frame(height: 26)
    }

    private var patternGrid: some View {
        GeometryReader { geo in
            VStack(spacing: 4) {
                ForEach(DrumVoice.allCases, id: \.rawValue) { voice in
                    HStack(spacing: 8) {
                        ForEach(0..<model.beatsPerBar,id: \.self) { beat in
                            HStack(spacing: 3) {
                                ForEach(0..<4,id: \.self) { step(voice,beat*4+$0) }
                            }
                        }
                    }.frame(height: 26)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in paint(drag.location, width: geo.size.width) }
                .onEnded { _ in stroke = DrumStroke() })
        }
        .frame(height: CGFloat(DrumVoice.allCases.count*30-4))
        .onDisappear { stroke = DrumStroke() }
    }

    private func paint(_ point: CGPoint, width: CGFloat) {
        let beatWidth = (width+8)/CGFloat(model.beatsPerBar)
        guard beatWidth > 8, point.x >= 0, point.x < width,
              point.y >= 0, point.y < CGFloat(DrumVoice.allCases.count*30-4) else { return }
        let beat = Int(point.x/beatWidth)
        let withinBeat = point.x-CGFloat(beat)*beatWidth
        let column = beat*4+min(3,Int((withinBeat+1.5)*4/(beatWidth-5)))
        let row = Int((point.y+2)/30)
        guard let voice = DrumVoice(rawValue: row), column < model.beatsPerBar*4 else { return }
        var kit = drums.kit
        let cells = stroke.visit(.init(row,column),occupied: kit.pattern[voice,column] != 0)
        guard !cells.isEmpty else { return }
        for cell in cells {
            guard let v = DrumVoice(rawValue: cell.row) else { continue }
            if !stroke.adding || kit.pattern[v,cell.column] == 0 {
                kit.pattern[v,cell.column] = stroke.adding ? 1 : 0
            }
        }
        drums.kit = kit
    }

    private func step(_ v: DrumVoice, _ n: Int) -> some View {
        let state = drums.kit.pattern[v,n]
        let playing = drums.playStep == n && (model.isPlaying || model.isRecording)
        let shape = RoundedRectangle(cornerRadius: 5,style: .continuous)
        return shape.fill(state == 0 ? Theme.surface : Theme.layerBar(v.rawValue))
            .overlay(shape.strokeBorder(Theme.ink,lineWidth: 2))
            .overlay(shape.strokeBorder(Theme.coral,lineWidth: playing ? 3 : 0).padding(-1))
            .frame(maxWidth: .infinity).frame(height: 24)
            .accessibilityElement().accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(v.title) step \(n+1)")
            .accessibilityValue(state == 0 ? "Rest" : "Hit")
            .accessibilityAction { drums.cycle(v,n) }
    }
}
