import SwiftUI
import ScratchCore

private let pitches = ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"]

struct TunePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var settings = Tuning()
    @State private var busy = false
    @State private var preview = false
    @State private var liveTarget: Layer?
    private var layer: Layer? { model.audioTracks.first { $0.id == selected } }
    private var input: Bool { liveTarget != nil }
    private func monitorName(_ track: Layer) -> String {
        "MONITOR · " + trackName(track)
    }
    private var targetName: String {
        if let liveTarget { return monitorName(liveTarget) }
        return layer.map(trackName) ?? "SELECT AUDIO"
    }
    private func trackName(_ track: Layer) -> String {
        String(format: "%02d  ", model.index(of: track)) + (track.name.isEmpty ? track.typeLabel : track.name.uppercased())
    }
    private func restorePreview() {
        if let liveTarget { model.previewMonitor(liveTarget,liveTarget.monitorTuning) }
    }
    private func choose(_ track: Layer?, monitor: Bool = false) {
        restorePreview()
        liveTarget = monitor ? track : nil
        selected = monitor ? nil : track?.id
        settings = (monitor ? track?.monitorTuning : track?.tuning) ?? Tuning()
        preview = monitor && track?.monitorTuning != nil
    }
    private func apply(_ enabled: Bool) {
        if let liveTarget {
            liveTarget.monitorTuning = enabled ? settings : nil
            restorePreview()
            dismiss()
        } else if let layer {
            if !enabled {
                model.commit(layer, roll: nil, tuning: nil, result: [])
                dismiss()
                return
            }
            let dry = layer.samples, tuning = settings
            busy = true
            Task {
                let wet = await Task.detached { tuning.process(dry) }.value
                model.commit(layer, roll: nil, tuning: tuning, result: wet)
                dismiss()
            }
        }
    }

    private func selector<Items: View>(_ value: String, @ViewBuilder items: () -> Items) -> some View {
        Menu { items() } label: {
            HStack(spacing: 10) {
                Text(value).font(Theme.pixel(13)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 11,weight: .heavy))
            }
            .foregroundStyle(Theme.ink).padding(.horizontal,12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.ink,lineWidth: 2))
            .hardShadow(3,radius: 7)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false,vertical: true)
    }

    private var sensitivity: some View {
        HStack(spacing: 14) {
            Text("SENSITIVITY")
            GeometryReader { geo in
                let travel = max(1,geo.size.width-18)
                let offset = travel*settings.sensitivity/100
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.ink.opacity(0.16)).frame(height: 7)
                    Capsule().fill(Theme.coral).frame(width: offset+9,height: 7)
                    RoundedRectangle(cornerRadius: 4).fill(Theme.surface)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.ink,lineWidth: 2))
                        .frame(width: 18,height: 23).offset(x: offset)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    settings.sensitivity = clamp(((drag.location.x-9)*100/travel).rounded(),0,100)
                })
            }.frame(height: 32)
            Text("\(Int(settings.sensitivity))%").frame(width: 44,alignment: .trailing)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Sensitivity")
        .accessibilityValue("\(Int(settings.sensitivity)) percent")
        .accessibilityAdjustableAction { direction in
            settings.sensitivity = clamp(settings.sensitivity + (direction == .increment ? 1 : -1),0,100)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("AUTO TUNE").font(Theme.pixel(18))
                Spacer()
                if input {
                    Button {
                        preview.toggle()
                        if let liveTarget { model.previewMonitor(liveTarget,preview ? settings : nil) }
                    } label: {
                        Text(preview ? "PREVIEW ON" : "PREVIEW OFF").font(Theme.pixel(11)).frame(width: 112,height: 30)
                    }
                    .buttonStyle(KeyCapStyle(fill: preview ? Theme.mint : Theme.surface, foreground: preview ? Theme.pianoInk : Theme.ink, radius: 7, pressed: preview, border: 2, depth: 3))
                }
            }.frame(height: 34)
            HStack(spacing: 12) {
                Text("TRACK")
                selector(targetName) {
                    ForEach(model.monitored) { track in
                        Button(monitorName(track)) { choose(track,monitor: true) }
                    }
                    if !model.isRecording {
                        ForEach(model.audioTracks) { track in
                            Button(trackName(track)) { choose(track) }
                        }
                    }
                }
            }
            HStack(spacing: 12) {
                Text("KEY")
                selector(pitches[clamp(settings.root,0,11)]) {
                    ForEach(pitches.indices,id: \.self) { i in
                        Button(pitches[i]) { settings.root = i }
                    }
                }.frame(width: 86)
                Text("MODE").padding(.leading,8)
                selector(settings.scale.uppercased()) {
                    ForEach(Tuning.scales,id: \.self) { scale in
                        Button(scale) { settings.scale = scale }
                    }
                }
            }
            sensitivity
            if input { Text("MONITOR ONLY · RECORDING STAYS DRY").sectionLabel() }
            HStack(spacing: 14) {
                Button { apply(false) } label: { Text("BYPASS").frame(width: 100,height: 40) }
                    .buttonStyle(KeyCapStyle(fill: Theme.tintButter))
                    .disabled(input ? liveTarget?.monitorTuning == nil && !preview : layer?.tuning == nil)
                Spacer()
                Button { dismiss() } label: { Text("CANCEL").frame(width: 96,height: 40) }
                    .buttonStyle(KeyCapStyle())
                Button { apply(true) } label: { Text(busy ? "TUNING…" : "APPLY").frame(width: 112,height: 40) }
                    .buttonStyle(KeyCapStyle(fill: Theme.blue,foreground: .white,lip: Theme.blueDark))
                    .disabled(!input && layer == nil)
            }
        }
        .font(Theme.pixel(13)).foregroundStyle(Theme.ink).padding(26).frame(width: 476)
        .background(Theme.deck).disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            let armed = model.audioTracks.first { $0.id == model.armedID }
            if let target = model.monitored.first(where: { $0.id == model.armedID }) ?? model.monitored.first {
                choose(target,monitor: true)
            } else { choose(armed ?? model.audioTracks.first) }
        }
        .onChange(of: settings) {
            if preview, let liveTarget { model.previewMonitor(liveTarget,settings) }
        }
        .onDisappear { restorePreview() }
    }
}

struct PianoRoll: View {
    @Environment(AppModel.self) private var model
    let layer: Layer
    @State private var roll: Roll
    @State private var history: [[Note]] = []
    @State private var selected: Int?
    @State private var velocity = 80.0
    @State private var original: [Note]?
    @State private var stroke = DrumStroke()
    @State private var dragged = false
    @State private var selecting = false
    @State private var erasing = false
    @State private var target: Int?
    @State private var scroll = ScrollPosition()
    @State private var offset = CGPoint.zero
    @State private var follow = true
    @AppStorage("rollSnap") private var snap: NoteGrid = .sixteenth
    @State private var width: CGFloat = 24
    // Zoom is independent of snapping so changing grids keeps time under the pointer.
    private var unit: Double { snap.interval(bpm: model.bpm ?? roll.bpm) }
    private var cellWidth: CGFloat { width*unit/step }
    private var hitWidth: CGFloat { min(width,cellWidth)*0.86 }
    private var cellCount: Int { Int(ceil(Double(bars)*bar/unit)) }
    @State private var duration: Double
    private let height: CGFloat = 17
    private let labels: CGFloat = 74
    private let ruler: CGFloat = 20
    private var drums: Bool { roll.kit != nil }
    private var rows: Int { drums ? 8 : 128 }
    private var columns: Int { model.beatsPerBar * 4 }
    private var step: Double { 15 / Double(clamp(model.bpm ?? roll.bpm,40,240)) }
    private var bar: Double { step * Double(columns) }
    private var bars: Int { max(4,Int(ceil(max(duration,model.maxDuration)/bar))+1) }
    private var cursor: CGFloat { model.displayPos / step * width }
    init(layer: Layer, initial: Roll) {
        self.layer = layer
        _roll = State(initialValue: initial)
        _duration = State(initialValue: layer.duration)
    }
    private func key(_ row: Int) -> Int { drums ? row : 127-row }
    private func black(_ row: Int) -> Bool { !drums && [1,3,6,8,10].contains(key(row)%12) }
    private func label(_ row: Int) -> String {
        let n = key(row)
        if drums { return DrumVoice(rawValue: n)?.title ?? "" }
        return pitches[n%12] + String(n/12-1)
    }
    private func rect(_ n: Note) -> CGRect {
        let row = drums ? n.key : 127-n.key
        return CGRect(x: n.start/step*width,y: CGFloat(row)*height+1,
                      width: drums ? hitWidth : max(6,n.length/step*width-1),height: height-2)
    }
    private func publish() {
        roll.bpm = model.bpm ?? roll.bpm
        if drums && roll.notes.isEmpty { roll.kit = roll.kit?.withoutPattern() }
        let end = roll.notes.reduce(0.0) { max($0,$1.start+$1.length) }
        if end > duration { duration = max(bar,ceil(end/bar)*bar) }
        model.editNotes(layer,sequence: roll,frames: Int((duration*NT.sampleRate).rounded()))
    }
    private func finish() {
        if let original, original != roll.notes {
            history.append(original)
            if history.count > 64 { history.removeFirst() }
            publish()
        }
        original = nil
        stroke = DrumStroke()
    }
    private func undo() {
        guard original == nil, let previous = history.popLast() else { return }
        roll.notes = previous
        selected = nil
        publish()
    }
    private func removeSelection() {
        guard original == nil, let i = selected, roll.notes.indices.contains(i) else { return }
        original = roll.notes
        roll.notes.remove(at: i)
        selected = nil
        finish()
    }
    private func change(_ d: DragGesture.Value) {
        let p = d.startLocation, q = d.location
        let row = clamp(Int(q.y/height),0,rows-1)
        let col = clamp(Int(q.x/cellWidth),0,cellCount-1)
        if original == nil {
            original = roll.notes
            dragged = false
            selecting = NSEvent.modifierFlags.contains(.shift)
            erasing = drums && NSEvent.modifierFlags.contains(.control)
            target = roll.notes.lastIndex { rect($0).insetBy(dx: 0,dy: -1).contains(p) }
            selected = erasing ? nil : target
            if let i = selected { velocity = (roll.notes[i].velocity*100).rounded() }
        }
        guard let before = original else { return }
        if hypot(q.x-p.x,q.y-p.y) >= 3 { dragged = true }
        if let i = target, !erasing {
            let note = before[i], box = rect(note)
            guard dragged else { return }
            let free = NSEvent.modifierFlags.contains(.option)
            let delta = (q.x-p.x)/width*step
            if !drums && p.x >= box.maxX-min(8,box.width*0.35) {
                let end = note.start+note.length+delta
                roll.notes[i].length = free ? max(0.01,end-note.start) : max((floor(note.start/unit+1e-8)+1)*unit,snap.nearest(end,bpm: model.bpm ?? roll.bpm))-note.start
            } else {
                let shift = Int(((q.y-p.y)/height).rounded())
                roll.notes[i] = note
                if abs(q.x-p.x) >= 2 {
                    let time = max(0,note.start+delta)
                    roll.notes[i].move(to: free ? time : snap.nearest(time,bpm: model.bpm ?? roll.bpm))
                }
                roll.notes[i].key = clamp(note.key+(drums ? shift : -shift),0,rows-1)
            }
        } else if drums {
            let cell = DrumStroke.Cell(row,col)
            for c in stroke.visit(cell,occupied: erasing) {
                let x = Double(c.column)*unit
                if erasing {
                    roll.notes.removeAll { $0.key == c.row && $0.start < x+unit && $0.start+hitWidth/width*step > x }
                } else if !roll.notes.contains(where: { $0.key == c.row && abs($0.start-x) < min(unit,step)*0.5 }) {
                    roll.notes.append(Note(c.row,x,0.06,velocity/100))
                    selected = roll.notes.count-1
                }
            }
        } else {
            let start = max(0,Int(p.x/cellWidth))
            let length = abs(start-col)+1
            roll.notes = before
            selected = before.count
            roll.notes.append(Note(key(row),Double(min(start,col))*unit,Double(length)*unit,velocity/100))
        }
    }
    private func endGesture(_ d: DragGesture.Value) {
        change(d)
        if drums, !dragged, !selecting, !erasing, let i = target {
            roll.notes.remove(at: i)
            selected = nil
        }
        target = nil
        finish()
    }
    private func quantize(_ grid: NoteGrid?, at index: Int?) {
        guard original == nil else { return }
        original = roll.notes
        roll.quantize(to: grid, tempo: model.bpm ?? roll.bpm, index: index)
        finish()
    }
    private var snapMenu: some View {
        Menu {
            Picker("Snap",selection: $snap) {
                ForEach(NoteGrid.allCases,id: \.self) { grid in
                    Text(grid.rawValue + (grid.rawValue.hasSuffix("T") ? "  Triplet" : "")).tag(grid)
                }
            }.pickerStyle(.inline)
        } label: {
            Text("SNAP " + snap.rawValue + " ▾").font(Theme.pixel(11))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 106,height: 26).foregroundStyle(Theme.ink)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink,lineWidth: 2).allowsHitTesting(false))
        .hardShadow(2,radius: 6)
        .help("Grid for drawing, moving and resizing. Hold Option while moving or resizing to bypass snap.")
    }
    private var quantizeMenu: some View {
        Menu {
            Section("Whole roll") {
                ForEach(NoteGrid.allCases,id: \.self) { grid in
                    Button(grid.rawValue + (grid.rawValue.hasSuffix("T") ? "  Triplet" : "")) { quantize(grid,at: nil) }
                }
            }
            if let i = selected {
                Section("Selected note") {
                    ForEach(NoteGrid.allCases,id: \.self) { grid in
                        Button(grid.rawValue + (grid.rawValue.hasSuffix("T") ? "  Triplet" : "")) { quantize(grid,at: i) }
                    }
                }
            }
        } label: {
            Text("QUANTIZE ▾").font(Theme.pixel(11))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 92,height: 26)
        .foregroundStyle(Theme.ink)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink,lineWidth: 2).allowsHitTesting(false))
        .hardShadow(2,radius: 6)
        .disabled(roll.notes.isEmpty)
        .help("Snap note starts to the nearest beat subdivision. Undo with ⌘Z.")
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let x = max(0,Int(offset.x/width)-1), y = max(0,Int(offset.y/height)-1)
        let last = min(bars*columns,x+Int(size.width/width)+4)
        let bottom = min(rows,y+Int(size.height/height)+4)
        guard last > x, bottom > y else { return }
        ctx.translateBy(x: -offset.x,y: -offset.y)
        for r in y..<bottom {
            let box = CGRect(x: offset.x,y: CGFloat(r)*height,width: size.width,height: height-1)
            ctx.fill(Path(box),with: .color(Theme.ink.opacity(black(r) ? 0.14 : 0.045)))
        }
        let firstCell = max(0,Int(offset.x/cellWidth))
        let limit = min(cellCount,firstCell+Int(size.width/cellWidth)+2)
        if limit > firstCell {
            for c in firstCell..<limit {
                let box = CGRect(x: CGFloat(c)*cellWidth,y: offset.y,width: 1,height: size.height)
                ctx.fill(Path(box),with: .color(Theme.ink.opacity(0.14)))
            }
        }
        for c in x..<last where c%4 == 0 {
            let box = CGRect(x: CGFloat(c)*width,y: offset.y,width: c%columns == 0 ? 2 : 1,height: size.height)
            ctx.fill(Path(box),with: .color(Theme.ink.opacity(c%columns == 0 ? 0.48 : 0.28)))
        }
        for (i,n) in roll.notes.enumerated() {
            let box = rect(n)
            guard box.intersects(CGRect(origin: offset,size: size)) else { continue }
            let shape = Path(roundedRect: box,cornerRadius: 3)
            ctx.fill(shape,with: .color(i == selected ? Theme.butter : Theme.layerBar(layer.colorIndex).opacity(0.55+0.45*n.velocity)))
            ctx.stroke(shape,with: .color(Theme.ink),lineWidth: i == selected ? 2 : 1)
            if !drums && box.width > 13 {
                ctx.fill(Path(CGRect(x: box.maxX-5,y: box.minY+3,width: 2,height: box.height-6)),with: .color(Theme.pianoInk.opacity(0.6)))
            }
        }
    }

    private func keyboard(_ size: CGSize) -> some View {
        Canvas { ctx, _ in
            for r in 0..<rows {
                let top = CGFloat(r)*height-offset.y
                guard top+height > 0, top < size.height else { continue }
                let box = CGRect(x: 0,y: top,width: labels-2,height: height-1)
                let dark = black(r)
                ctx.fill(Path(box),with: .color(dark ? Theme.pianoInk : drums ? Theme.surface : Theme.ivory))
                let text = Text(label(r)).font(Theme.pixel(10)).foregroundStyle(dark ? Theme.ivory : drums ? Theme.ink : Theme.pianoInk)
                ctx.draw(text,at: CGPoint(x: labels-8,y: box.midY),anchor: .trailing)
            }
        }.frame(width: labels,height: size.height).clipped()
    }
    private var timeline: some View {
        Canvas { ctx, size in
            let first = max(0,Int(offset.x/width)/4)
            for beat in first...(first+Int(size.width/(4*width))+1) {
                let x = CGFloat(beat*4)*width-offset.x
                let measure = beat/model.beatsPerBar+1, index = beat%model.beatsPerBar
                let text = Text(index == 0 ? String(measure) : "· "+String(index+1)).font(Theme.pixel(10))
                ctx.draw(text,at: CGPoint(x: x+3,y: 10),anchor: .leading)
            }
        }.frame(height: ruler).clipped().contentShape(Rectangle())
        .onTapGesture { p in
            let time = ((p.x+offset.x)/cellWidth).rounded()*unit
            model.scrub(fraction: time/max(0.001,model.viewDuration))
            model.endScrub()
        }
    }
    private func initialAnchor(_ w: CGFloat, _ h: CGFloat) -> UnitPoint {
        let first = roll.notes.first
        let pos = model.isPlaying || model.displayPos > 0 ? model.displayPos : first?.start ?? 0
        let y = drums ? 0 : CGFloat(127-(first?.key ?? 60))*height-h/2
        let x = pos/step*width-w/4
        return UnitPoint(x: clamp(x/max(1,CGFloat(bars*columns)*width-w),0,1),
                         y: clamp(y/max(1,CGFloat(rows)*height-h),0,1))
    }
    private func grid(_ size: CGSize) -> some View {
        let w = size.width-labels, h = size.height-ruler
        return HStack(spacing: 0) {
            keyboard(CGSize(width: labels,height: h)).padding(.top,ruler)
            VStack(spacing: 0) {
                timeline
                ScrollView([.horizontal,.vertical]) {
                    Color.clear.frame(width: max(w,CGFloat(bars*columns)*width),height: CGFloat(rows)*height)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged(change).onEnded(endGesture))
                }
                .defaultScrollAnchor(initialAnchor(w,h),for: .initialOffset)
                .scrollPosition($scroll)
                .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, point in offset = point }
                .background(Canvas { ctx, size in draw(&ctx,size) }.clipped())
                .overlay(alignment: .topLeading) {
                    Rectangle().fill(Theme.coral).frame(width: 2).offset(x: cursor-offset.x).allowsHitTesting(false)
                }.clipped()
                .onChange(of: model.displayPos) {
                    if follow && model.isPlaying && original == nil && (cursor > offset.x+w-4 || cursor < offset.x-1) {
                        scroll.scrollTo(x: max(0,cursor-20))
                    }
                }
            }.frame(width: w)
        }
    }
    private func cap(_ title: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).padding(.horizontal,7).frame(height: 26) }
            .buttonStyle(KeyCapStyle(fill: on ? Theme.tintMint : Theme.surface,radius: 6,pressed: on,border: 2,depth: 2))
    }
    private var controls: some View {
        HStack(spacing: 7) {
            Text(String(format: "%02d",model.index(of: layer))).padding(5).background(Theme.layerBG(layer.colorIndex),in: RoundedRectangle(cornerRadius: 4))
            Text(drums ? "DRUM ROLL" : "PIANO ROLL").font(Theme.pixel(13))
            Spacer()
            snapMenu
            quantizeMenu
            Button { quantize(nil,at: nil) } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 13,weight: .bold))
                    .frame(width: 27,height: 26)
            }
            .buttonStyle(KeyCapStyle(radius: 6,border: 2,depth: 2))
            .disabled(!roll.notes.contains { $0.unquantizedStart != nil })
            .accessibilityLabel("Revert quantization")
            .help("Restore timing before quantization for the whole roll")
            Text("VEL \(Int(velocity))").frame(width: 55)
            Slider(value: Binding(get: { velocity },set: { value in
                velocity = value
                if let i = selected, roll.notes.indices.contains(i) {
                    if original == nil { original = roll.notes }
                    roll.notes[i].velocity = value/100
                }
            }),in: 1...100,step: 1,onEditingChanged: { if !$0 { finish() } }).tint(Theme.coral).frame(width: 64)
            cap("−") { zoom(-6) }.disabled(width <= 12)
            cap("+") { zoom(6) }.disabled(width >= 54)
            cap("FOLLOW",on: follow) { follow.toggle() }
            if drums {
                cap("CLEAR ALL") { selected = nil; original = roll.notes; roll.notes.removeAll(); finish() }.disabled(roll.notes.isEmpty)
            } else {
                cap("DELETE",action: removeSelection).disabled(selected == nil)
            }
            cap("UNDO",action: undo).disabled(history.isEmpty)
            cap("X") { model.editorID = nil }.accessibilityLabel("Close editor")
        }
    }
    private func zoom(_ by: CGFloat) {
        let column = offset.x/width
        width += by
        scroll.scrollTo(x: column*width)
    }
    var body: some View {
        VStack(spacing: 6) {
            controls
            GeometryReader { geo in grid(geo.size) }.frame(height: ruler+height*(drums && NSScroller.preferredScrollerStyle == .legacy ? 9 : drums ? 8 : 10))
            Text(drums ? "DRAG TO MOVE  ·  SHIFT-CLICK TO SELECT  ·  DRAG EMPTY TO PAINT  ·  ⌥ DRAG TO FINE-TUNE" : "CLICK TO DRAW OR SELECT   ·   DRAG TO MOVE   ·   DRAG RIGHT EDGE TO RESIZE   ·   DELETE TO REMOVE").sectionLabel()
        }
        .font(Theme.pixel(11)).foregroundStyle(Theme.ink)
        .padding(.horizontal,20).padding(.vertical,9)
        .background(Theme.deck).overlay(alignment: .top) { Theme.ink.frame(height: 2) }
        .onChange(of: model.editorUndo) { undo() }
        .onChange(of: model.editorDelete) { removeSelection() }
    }
}
