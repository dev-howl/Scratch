import SwiftUI

/// "Layer deleted — UNDO", with a coral bar that drains over its 5 seconds.
struct UndoPillView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let p = model.undoPill {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let remaining = max(0, 1 - ctx.date.timeIntervalSince(p.created) / 5)
                HStack(spacing: 14) {
                    Text(p.text).font(Theme.pixel(12)).tracking(1).foregroundStyle(Theme.ink)
                    Button { model.undoAction() } label: { Text("UNDO").font(Theme.pixel(12)).padding(.horizontal, 10).padding(.vertical, 6) }
                        .buttonStyle(KeyCapStyle(radius: 8))
                }
                .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 10)
                .background(Capsule().fill(Theme.surface))
                .overlay(alignment: .bottomLeading) {
                    GeometryReader { g in Rectangle().fill(Theme.coral).frame(width: g.size.width * remaining, height: 5).frame(maxHeight: .infinity, alignment: .bottom) }
                        .clipShape(Capsule())
                }
                .overlay(Capsule().strokeBorder(Theme.ink, lineWidth: 3))
                .background(Capsule().fill(Theme.shadow).offset(x: 4, y: 4))
            }
            .id(p.token)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let t = model.toastText {
            Text(t).font(Theme.pixel(11)).tracking(1).multilineTextAlignment(.center).lineSpacing(3)
                .foregroundStyle(Theme.onInk)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .frame(maxWidth: 640)
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.ink))
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }
}
