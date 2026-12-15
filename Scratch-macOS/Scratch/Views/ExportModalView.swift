import SwiftUI
import ScratchCore

struct ExportModalView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let plan = model.currentExportPlan()
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        ZStack {
            Theme.cream.opacity(0.8).contentShape(Rectangle()).onTapGesture { model.closeExport() }
            VStack(spacing: 0) {
                header
                ScrollView { content(plan).padding(20) }
            }
            .frame(width: 620)
            .frame(maxHeight: 640)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.window)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.ink, lineWidth: 3))
            .background(shape.fill(Theme.shadow).offset(x: 6, y: 6))
        }
    }

    private var header: some View {
        ZStack {
            Canvas { g, size in
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.surface))
                for y in stride(from: 3.0, to: size.height, by: 4) { g.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Theme.ink)) }
            }
            HStack {
                Text("EXPORT").font(Theme.pixel(13)).tracking(2)
                    .padding(.horizontal, 12).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink, lineWidth: 2))
                Spacer()
                Button { model.closeExport() } label: { Text("X").font(Theme.pixel(12)).padding(.horizontal, 10).padding(.vertical, 5) }
                    .buttonStyle(KeyCapStyle(radius: 8)).disabled(model.exportBusy).accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 52)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink).frame(height: 3) }
    }

    @ViewBuilder private func content(_ plan: ExportPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let quality = plan.format == .wav ? "24-BIT" : "320 kbps"
            let tempo = model.bpm.map { "\($0) BPM EMBEDDED" } ?? "NO BPM SET"
            Text("ZERO-ALIGNED · \(quality) / 48 kHz · \(formatTime(plan.duration))\n\(tempo)")
                .font(Theme.pixel(11)).tracking(1).lineSpacing(4).foregroundStyle(Theme.ink.opacity(0.78))

            VStack(spacing: 9) {
                ForEach(plan.items, id: \.id) { item in
                    row(file: item.file, chip: String(format: "%02d", item.n) + (item.name.isEmpty ? "" : " " + item.name),
                        chipFill: Theme.layerBG(model.layers.first { $0.id == item.id }?.colorIndex ?? 0),
                        size: item.included ? humanSize(plan.bytes) : "MUTED · SKIPPED", skipped: !item.included)
                }
                if plan.mixIncluded {
                    row(file: plan.mixFile, chip: plan.mixIsStereo ? "STEREO · PANNED" : "ALL UNMUTED", chipFill: Theme.surface, size: humanSize(plan.mixBytes), skipped: false, tint: Theme.tintPeriwinkle)
                }
            }

            HStack(spacing: 12) {
                Button { Task { await model.saveExportToFolder() } } label: {
                    Text("EXPORT TO FOLDER").font(Theme.pixel(12)).tracking(1).frame(maxWidth: .infinity).padding(.vertical, 13)
                }
                .buttonStyle(KeyCapStyle(fill: Theme.blue, foreground: .white, lip: Theme.blueDark))
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    let selected = plan.format == format
                    Button {
                        model.exportFormat = format
                        model.exportProgress = nil
                    } label: {
                        Text(format.rawValue.uppercased()).font(Theme.pixel(12)).tracking(1)
                            .frame(width: 125).padding(.vertical, 13)
                    }
                    .buttonStyle(KeyCapStyle(fill: selected ? Theme.mint : Theme.surface,
                                             foreground: selected ? Theme.pianoInk : Theme.ink, pressed: selected))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .disabled(model.exportBusy || !plan.mixIncluded)
            .padding(.bottom, 4)

            if let p = model.exportProgress {
                VStack(alignment: .leading, spacing: 10) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 8).fill(Theme.surface)
                            RoundedRectangle(cornerRadius: 4).fill(Theme.mint).frame(width: max(0, (g.size.width - 6) * p.fraction)).padding(3)
                        }
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.ink, lineWidth: 3))
                    }
                    .frame(height: 18)
                    Text(p.message).font(Theme.pixel(11)).tracking(1).foregroundStyle(Theme.ink)
                }
            }

            Text("All stems start at 00:00.0. Use WAV for sample-accurate alignment. Tempo matching depends on your DAW’s import settings.")
                .font(Theme.mono(12, .regular)).foregroundStyle(Theme.ink.opacity(0.72)).lineSpacing(2)
                .padding(.top, 12)
                .overlay(alignment: .top) { Rectangle().fill(Theme.ink.opacity(0.25)).frame(height: 2) }
        }
    }

    private func row(file: String, chip: String, chipFill: Color, size: String, skipped: Bool, tint: Color = Theme.surface) -> some View {
        HStack(spacing: 12) {
            Text(model.exportFormat.rawValue.uppercased()).font(Theme.pixel(10)).foregroundStyle(Theme.onInk).padding(.horizontal, 6).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.ink))
            Text(file).font(Theme.mono(13)).strikethrough(skipped).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Pill(text: chip, fill: chipFill)
            Text((model.exportFormat == .mp3 && !skipped ? "≈ " : "") + size).font(Theme.mono(12, .regular)).foregroundStyle(Theme.ink.opacity(0.7)).frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: 3, dash: skipped ? [6, 4] : [])))
        .opacity(skipped ? 0.5 : 1)
    }
}
