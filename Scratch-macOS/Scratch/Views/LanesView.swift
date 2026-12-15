import SwiftUI
import ScratchCore

/// Fixed column geometry shared by the ruler, the layer cards and the playhead, so they line up exactly.
struct LaneLayout {
    static let pad: CGFloat = 20          // lanes inset
    static let cardInset: CGFloat = 15    // card border (3) + padding (12)
    static let label: CGFloat = 156
    static let buttons: CGFloat = 256
    static let gap: CGFloat = 12
    static let waveBorder: CGFloat = 2
    let width: CGFloat
    var waveLeft: CGFloat { Self.pad + Self.cardInset + Self.label + Self.gap }
    var waveWidth: CGFloat { max(60, width - 2 * Self.pad - 2 * Self.cardInset - Self.label - Self.buttons - 2 * Self.gap) }
}

struct LanesView: View {
    @State private var dropping = false
    @Environment(AppModel.self) private var model
    @Environment(\.snapshotting) private var snapshotting

    var body: some View {
        GeometryReader { geo in
            let layout = LaneLayout(width: geo.size.width)
            if snapshotting {
                lanes(layout).frame(maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) { lanes(layout) }
                        .scrollIndicators(.never)
                        .onChange(of: model.layers.count) { _, _ in withAnimation { proxy.scrollTo("bottom") } }
                }
            }
        }
        .background(Theme.window)
        .sheet(isPresented: Binding(get: { model.choosingTrack }, set: { if !$0 { model.cancelTrackChoice() } }),
               onDismiss: { releaseTextFocus(NSApp.mainWindow) }) {
            TrackChoice().environment(model)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            model.acceptDrop(urls)
        } isTargeted: { hovering in
            dropping = hovering
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Theme.tintMint.opacity(0.9))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: 3, dash: [9,6])))
                    .overlay {
                        Text(model.isRecording || model.isArming ? "STOP RECORDING TO ADD AUDIO" : model.importing ? "IMPORTING…" : "DROP AUDIO TO ADD TRACKS")
                            .font(Theme.pixel(16)).foregroundStyle(Theme.ink)
                    }
                    .padding(16).allowsHitTesting(false)
            }
        }
    }

    private func lanes(_ layout: LaneLayout) -> some View {
        VStack(spacing: 0) {
            RulerRow()
            ForEach(model.layers) { layer in
                LayerCardView(layer: layer)
                    .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity),
                                            removal: .opacity.combined(with: .move(edge: .leading))))
            }
            SlotView()
            Color.clear.frame(height: 1).id("bottom")
        }
        .padding(.horizontal, LaneLayout.pad).padding(.top, 14).padding(.bottom, 26)
        .overlay(alignment: .topLeading) { PlayheadView(layout: layout) }
    }
}

// MARK: - Ruler + playhead

private struct RulerRow: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: LaneLayout.gap) {
            Text("TIME").sectionLabel().frame(width: LaneLayout.label, alignment: .leading)
            GeometryReader { geo in
                Canvas { g, size in
                    let inner = size.width - 2 * LaneLayout.waveBorder
                    let secs = Int(model.viewDuration)
                    for s in 0...secs {
                        let x = LaneLayout.waveBorder + CGFloat(s) / CGFloat(model.viewDuration) * inner
                        let big = s % 4 == 0
                        g.fill(Path(CGRect(x: x - 1, y: size.height - (big ? 12 : 7), width: 2, height: big ? 12 : 7)),
                               with: .color(Theme.ink.opacity(big ? 0.6 : 0.28)))
                        if big {
                            let last = s == secs
                            g.draw(Text("\(s)s").font(Theme.pixel(10)).foregroundStyle(Theme.ink.opacity(0.6)),
                                   at: CGPoint(x: last ? x - 3 : x + 3, y: 6), anchor: last ? .trailing : .leading)
                        }
                    }
                }
                .overlay { BarLines(model: model).allowsHitTesting(false) }
                .contentShape(Rectangle())
                .gesture(ScrubGesture(width: geo.size.width, model: model))
            }
            .frame(height: 30)
            Color.clear.frame(width: LaneLayout.buttons, height: 1)
        }
        .padding(.horizontal, LaneLayout.cardInset)
        .padding(.bottom, 10)
    }
}

/// Click or drag anywhere on a waveform or the ruler to move the playhead.
struct ScrubGesture: Gesture {
    let width: CGFloat
    let model: AppModel
    var body: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let inner = max(1, width - 2 * LaneLayout.waveBorder)
                model.scrub(fraction: Double((v.location.x - LaneLayout.waveBorder) / inner))
            }
            .onEnded { _ in model.endScrub() }
    }
}

private struct PlayheadView: View {
    @Environment(AppModel.self) private var model
    let layout: LaneLayout

    var body: some View {
        let frac = min(1, max(0, model.displayPos / max(1, model.viewDuration)))
        let x = layout.waveLeft + LaneLayout.waveBorder + frac * (layout.waveWidth - 2 * LaneLayout.waveBorder)
        ZStack(alignment: .top) {
            Rectangle().fill(Theme.coral).frame(width: 3).padding(.top, 18).padding(.bottom, 6)
            Triangle().fill(Theme.coral).frame(width: 18, height: 13)
                .overlay(Triangle().stroke(Theme.ink, lineWidth: 2))
                .padding(.top, 6)
        }
        .frame(width: 18)
        .frame(maxHeight: .infinity)
        .offset(x: x - 9)
        .allowsHitTesting(false)
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.closeSubpath()
        return p
    }
}

// MARK: - Layer card

struct LayerCardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.snapshotting) private var snapshotting

    @Bindable var layer: Layer

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let armed = model.armedID == layer.id
        let silent = !model.audible(layer) && !layer.muted
        HStack(spacing: LaneLayout.gap) {
            meta(armed: armed).frame(width: LaneLayout.label)
            WaveView(layer: layer).frame(height: 68)
            buttons(armed: armed).frame(width: LaneLayout.buttons, alignment: .trailing)
        }
        .padding(12).padding(3)
        .background(shape.fill(Theme.layerBG(layer.colorIndex)))
        .overlay(shape.strokeBorder(armed ? Theme.coralDark : Theme.ink, lineWidth: 3))
        .overlay(shape.stroke(Theme.coral.opacity(0.4), lineWidth: 3).padding(-3).opacity(armed ? 1 : 0))
        .background(shape.fill(Theme.shadow).offset(x: 4, y: 4))
        .opacity(silent ? 0.55 : 1)
        .padding(.bottom, 14)
        .animation(.easeOut(duration: 0.12), value: armed)
    }

    private func meta(armed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            nameRow(armed: armed)
            HStack(spacing: 6) {
                Text("VOL").font(Theme.pixel(9)).tracking(1).foregroundStyle(Theme.ink.opacity(0.6))
                TrackSlider(value: layer.volume, volume: true) { model.setVolume(layer, $0) }
                Text("\(Int((layer.volume * 100).rounded()))%").font(Theme.pixel(9)).foregroundStyle(Theme.ink.opacity(0.7))
                    .frame(width: 30, alignment: .trailing)
            }
            HStack(spacing: 6) {
                Text("PAN").font(Theme.pixel(9)).tracking(1).foregroundStyle(Theme.ink.opacity(0.6))
                TrackSlider(value: layer.pan, volume: false) { model.setPan(layer, $0) }
                Text(panReadout(layer.pan)).font(Theme.pixel(9)).foregroundStyle(Theme.ink.opacity(0.7))
                    .frame(width: 30, alignment: .trailing)
            }
        }
    }

    private func panReadout(_ p: Double) -> String {
        let pct = Int((abs(p) * 100).rounded())
        return pct == 0 ? "C" : (p < 0 ? "L\(pct)" : "R\(pct)")
    }

    private func nameRow(armed: Bool) -> some View {
        HStack(spacing: 8) {
            Button { model.setArmed(layer.id) } label: {
                Text(String(format: "%02d", model.index(of: layer))).font(Theme.pixel(18)).foregroundStyle(armed ? Color.white : Theme.onInk)
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(armed ? Theme.coral : Theme.ink))
            }
            .buttonStyle(.plain).help("Click to arm this track")
            if snapshotting { Text(layer.name.isEmpty ? layer.typeLabel : layer.name).font(Theme.mono(15)).foregroundStyle(layer.name.isEmpty ? Theme.ink.opacity(0.32) : Theme.ink).frame(maxWidth: .infinity, alignment: .leading) }
            else { TextField("", text: $layer.name, prompt: Text(layer.typeLabel).foregroundStyle(Theme.ink.opacity(0.32)))
                .textFieldStyle(.plain).font(Theme.mono(15)).foregroundStyle(Theme.ink)
                .strikethrough(layer.muted)
                .onSubmit { releaseTextFocus(NSApp.keyWindow) }
                .onChange(of: layer.name) { _, v in
                    let clean = String(v.uppercased().prefix(12))
                    if clean != v { layer.name = clean } else { model.markDirty() }
                }
                .accessibilityLabel("Layer name") }
        }
    }

    private func buttons(armed: Bool) -> some View {
        HStack(spacing: 8) {
            Button { model.setArmed(layer.id) } label: { Text("●").font(Theme.pixel(17)).frame(width: 44, height: 44) }
                .buttonStyle(KeyCapStyle(fill: armed ? Theme.coral : Theme.surface, foreground: armed ? .white : Theme.coral, pressed: armed))
                .help("Arm: REC records into this track").accessibilityLabel("Arm to record")
            if layer.roll != nil {
                let editing = model.editorID == layer.id
                Button { model.toggleEditor(layer) } label: {
                    Image(systemName: "pianokeys").font(.system(size: 18)).frame(width: 44, height: 44)
                }
                .buttonStyle(KeyCapStyle(fill: editing ? Theme.tintMint : Theme.surface, pressed: editing)).help("Show or hide note editor").accessibilityLabel("Piano roll")
                .disabled(model.isRecording || model.isArming)
            } else {
                let on = model.monitorIDs.contains(layer.id)
                Button { Task { await model.toggleMonitor(layer) } } label: {
                    Text("I").font(Theme.pixel(17)).frame(width: 44, height: 44)
                }
                .buttonStyle(KeyCapStyle(fill: on ? Theme.butter : Theme.surface, foreground: on ? Color(hex: 0x231F20) : Theme.ink, pressed: on))
                .disabled(layer.isRecording && (model.synth.isOpen || model.drums.isOpen))
                .help("Input monitoring · Use headphones to prevent feedback").accessibilityLabel("Input monitoring")
                .accessibilityValue(on ? "On" : "Off")
            }
            Button { model.toggleMute(layer) } label: { Text("M").font(Theme.pixel(17)).frame(width: 44, height: 44) }
                .buttonStyle(KeyCapStyle(fill: layer.muted ? Theme.butter : Theme.surface, foreground: layer.muted ? Color(hex: 0x231F20) : Theme.ink, pressed: layer.muted))
                .disabled(layer.isRecording)
                .help("Mute").accessibilityLabel("Mute")
            Button { model.toggleSolo(layer) } label: { Text("S").font(Theme.pixel(17)).frame(width: 44, height: 44) }
                .buttonStyle(KeyCapStyle(fill: layer.solo ? Theme.soloGreen : Theme.surface, foreground: layer.solo ? Color(hex: 0x231F20) : Theme.ink, pressed: layer.solo))
                .disabled(layer.isRecording)
                .help("Solo: hear only soloed tracks").accessibilityLabel("Solo")
            Button { model.deleteLayer(layer) } label: { Text("X").font(Theme.pixel(17)).frame(width: 44, height: 44) }
                .buttonStyle(KeyCapStyle())
                .disabled(layer.isRecording)
                .help("Delete layer").accessibilityLabel("Delete layer")
        }

    }
}

// MARK: - Waveform

private struct WaveView: View {
    @Environment(AppModel.self) private var model
    let layer: Layer

    var body: some View {
        let pos = model.displayPos, view = model.viewDuration
        let audible = model.audible(layer), playing = model.isPlaying
        let bar = Theme.layerBar(layer.colorIndex)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                shape.fill(Theme.well)
                Canvas { g, size in draw(g, size, pos: pos, view: view, audible: audible, playing: playing, bar: bar) }
                if layer.isRecording { RecBadge() }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.ink, lineWidth: LaneLayout.waveBorder))
            .contentShape(Rectangle())
            .gesture(ScrubGesture(width: geo.size.width, model: model))
        }
    }

    /// Chunky pixel bars: height snaps to 4 pt steps, bars before the playhead are full colour, the ones after are dimmed.
    private func draw(_ g: GraphicsContext, _ size: CGSize, pos: Double, view: Double, audible: Bool, playing: Bool, bar: Color) {
        let bw = 7.0, gap = 3.0, step = 4.0
        let inner = size.width - 2 * LaneLayout.waveBorder
        let n = max(1, Int((inner + gap) / (bw + gap)))
        let x0 = LaneLayout.waveBorder + (inner - (Double(n) * (bw + gap) - gap)) / 2
        let per = view / Double(n), maxH = size.height - 10, mid = size.height / 2
        let atStart = pos < 0.001, dur = layer.duration
        for i in 0..<n {
            let t0 = Double(i) * per, t1 = t0 + per, x = x0 + Double(i) * (bw + gap)
            var h = 2.0, color = Theme.ink.opacity(0.16)
            if t0 < dur {
                var amp = Double(peakRange(layer.peaks, t0, min(t1, dur)))
                amp = min(1, pow(amp, 0.55) * 1.35)
                h = max(step, (amp * maxH / step).rounded() * step)
                let played = atStart || t0 + per / 2 <= pos
                if playing && abs(t0 + per / 2 - pos) < per * 2.2 { h = min(maxH, h + step) }       // little bounce at the playhead
                color = (audible ? bar : Theme.ink.opacity(0.28)).opacity(played ? 1 : 0.45)
            }
            g.fill(Path(CGRect(x: x, y: (mid - h / 2).rounded(), width: bw, height: h)), with: .color(color))
        }
    }
}

private struct RecBadge: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            Text("● REC").font(Theme.pixel(10)).tracking(1).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Theme.coral)).overlay(Capsule().strokeBorder(Theme.ink, lineWidth: 2))
                .opacity(Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 1 : 0.35)
        }
        .padding(8).allowsHitTesting(false)
    }
}

// MARK: - Next-layer slot

private struct SlotView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button { model.chooseTrack() } label: {
            Text("+ ADD TRACK").font(Theme.pixel(13)).tracking(1.5)
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity).frame(height: 76)
                .background(shape.fill(Theme.ink.opacity(0.03)))
                .overlay(shape.strokeBorder(Theme.ink.opacity(0.55), style: StrokeStyle(lineWidth: 3, dash: [9, 6])))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(model.importing || model.isRecording || model.isArming)
        .help("Choose Synth, Drum or Audio")

    }
}

private struct TrackChoice: View {
    @Environment(AppModel.self) private var model
    private func key(_ title: String, _ symbol: String, _ color: Color, _ instrument: AppModel.Instrument?) -> some View {
        Button { model.addTrack(instrument) } label: {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 22,weight: .bold)).frame(height: 26)
                Text(title).font(Theme.pixel(14)).tracking(1)
            }
            .frame(width: 128,height: 92)
        }
        .buttonStyle(KeyCapStyle(fill: color))
        .accessibilityLabel("Add " + title.lowercased() + " track")
    }
    var body: some View {
        VStack(alignment: .leading,spacing: 20) {
            HStack {
                Text(model.pendingFiles.isEmpty ? "ADD TRACK" : "IMPORT AUDIO")
                    .font(Theme.pixel(15)).tracking(1.5)
                Spacer()
                Button { model.cancelTrackChoice() } label: {
                    Text("X").font(Theme.pixel(13)).frame(width: 34,height: 28)
                }
                .buttonStyle(KeyCapStyle(radius: 7,border: 2,depth: 3))
                .keyboardShortcut(.cancelAction).accessibilityLabel("Cancel")
            }
            if model.pendingFiles.isEmpty {
                HStack(spacing: 16) {
                    key("SYNTH","pianokeys",Theme.tintMint,.synth)
                    key("DRUM","square.grid.3x3.fill",Theme.tintButter,.drums)
                    key("AUDIO","waveform",Theme.tintPeriwinkle,nil)
                }
            } else {
                Text(model.pendingFiles.map(\.lastPathComponent).joined(separator: " · "))
                    .font(Theme.mono(13)).lineLimit(3).truncationMode(.middle)
                Button { model.confirmAudioImport() } label: {
                    Text(model.pendingFiles.count == 1 ? "ADD AUDIO TRACK" : "ADD \(model.pendingFiles.count) AUDIO TRACKS")
                        .font(Theme.pixel(13)).tracking(1).frame(maxWidth: .infinity).frame(height: 44)
                }.buttonStyle(KeyCapStyle(fill: Theme.blue,foreground: .white,lip: Theme.blueDark))
            }
        }
        .foregroundStyle(Theme.ink).frame(width: 416).padding(24).background(Theme.deck)
    }
}

// MARK: - Pan

/// Drag to pan, double-click to recentre. It snaps to centre near the middle so "C" is easy to hit.
private struct TrackSlider: View {
    let value: Double
    let volume: Bool
    let onChange: (Double) -> Void
    private let thumbW: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, travel = max(1, w - thumbW)
            let x = CGFloat(volume ? value : (value + 1) / 2) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.16)).frame(height: 6)
                if volume {
                    Capsule().fill(Theme.coral).frame(width: x + thumbW / 2, height: 6)
                } else {
                    Rectangle().fill(Theme.ink.opacity(0.5)).frame(width: 2, height: 12).offset(x: w / 2 - 1)
                }
                RoundedRectangle(cornerRadius: 3).fill(volume || abs(value) < 0.001 ? Theme.surface : Theme.coral)
                    .frame(width: thumbW, height: 18)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.ink, lineWidth: 2))
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(TapGesture(count: 2).onEnded { onChange(volume ? 1 : 0) })
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let fraction = Double((v.location.x - thumbW / 2) / travel)
                if volume { onChange(clamp(fraction,0,1)); return }
                var p = fraction * 2 - 1
                if abs(p) < 0.07 { p = 0 }
                onChange(min(1, max(-1, p)))
            })
        }
        .frame(height: 18)
        .help(volume ? "Track volume · Double-click to reset to 100%" : "Pan: drag, double-click to centre")
        .accessibilityElement().accessibilityLabel(volume ? "Track volume" : "Pan")
        .accessibilityValue(volume ? "\(Int((value*100).rounded())) percent" : value == 0 ? "Center" : value < 0 ? "Left \(Int(abs(value) * 100))" : "Right \(Int(value * 100))")
        .accessibilityAdjustableAction { dir in onChange(clamp(value + (dir == .increment ? 1 : -1) * (volume ? 0.01 : 0.1), volume ? 0 : -1, 1)) }
    }
}

/// With a tempo set, marks where each bar starts (and numbers it), so 3/4 and 4/4 are visible on the timeline.
private struct BarLines: View {
    let model: AppModel
    var body: some View {
        Canvas { g, size in
            guard let bpm = model.bpm else { return }
            let barSeconds = Double(model.beatsPerBar) * 60 / Double(bpm)
            let inner = size.width - 2 * LaneLayout.waveBorder, pxPerBar = inner * barSeconds / model.viewDuration
            let every = pxPerBar >= 26 ? 1 : pxPerBar >= 13 ? 2 : 4                 // thin the numbers out when bars get tiny
            var bar = 0
            while Double(bar) * barSeconds <= model.viewDuration + 1e-6 {
                let x = LaneLayout.waveBorder + CGFloat(Double(bar) * barSeconds / model.viewDuration) * inner
                g.fill(Path(CGRect(x: x - 1, y: 14, width: 2, height: size.height - 14)), with: .color(Theme.coral.opacity(bar % every == 0 ? 0.85 : 0.35)))
                if bar % every == 0 {
                    g.draw(Text("\(bar + 1)").font(Theme.pixel(8)).foregroundStyle(Theme.coralDark), at: CGPoint(x: x + 3, y: 20), anchor: .leading)
                }
                bar += 1
            }
        }
    }
}
