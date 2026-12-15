import SwiftUI
import AppKit
import ScratchCore

/// The window is transparent: the retro card, its border and its hard shadow are all drawn here.
struct RootView: View {
    var body: some View {
        WindowCard()
            .padding(EdgeInsets(top: 6, leading: 6, bottom: 12, trailing: 12))
            .background(WindowConfigurator())
    }
}

struct BPMAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

struct WindowCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(spacing: 0) {
            TitleBarView()
            TopBarView()
            LanesView()
            if model.synth.isOpen { SynthPanelView().transition(.move(edge: .bottom).combined(with: .opacity)) }
            if model.drums.isOpen { DrumPanelView().transition(.move(edge: .bottom).combined(with: .opacity)) }
            if let layer = model.editorLayer, let roll = layer.pendingRoll ?? layer.roll {
                PianoRoll(layer: layer, initial: roll).id(layer.id)
            }
            TransportDeckView()
            FooterView()
        }
        .overlayPreferenceValue(BPMAnchorKey.self) { anchor in
            GeometryReader { geo in
                if model.showBPM, let anchor {
                    let r = geo[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { model.showBPM = false }   // click outside closes it
                        BPMPopover().offset(x: r.maxX - 272 + 6, y: r.maxY + 14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .overlay(alignment: .bottom) { UndoPillView().padding(.bottom, 202) }
        .overlay(alignment: .top) { ToastView().padding(.top, 52) }
        .overlay { if model.showExport { ExportModalView() } }
        .background(Theme.window)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.ink, lineWidth: 3))
        .background(shape.fill(Theme.shadow).offset(x: 6, y: 6))
    }
}

/// Makes the hosting window transparent, hides the stock traffic lights, and acts as the window's catch-all key receiver.
///
/// macOS plays its "that key does nothing" beep when a key press travels the whole responder chain and nobody wants it,
/// and with nothing focused the first responder is the window itself, which is exactly where that happens. This view sits
/// in that spot instead and swallows leftovers silently. The app's real key handling lives in AppModel's event monitor.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { KeyCatcherView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Last stop of the responder chain. A key nobody claimed ends here, silently, instead of at macOS's beep.
final class KeySink: NSResponder {
    nonisolated(unsafe) static var enabled = true       // only ever switched off by the developer self-test, to prove the detector works
    override func keyDown(with event: NSEvent) {
        if Self.enabled { KeyLog.write("sink swallowed keyDown \(event.keyCode)") } else { super.keyDown(with: event) }
    }
    override func keyUp(with event: NSEvent) {}
}

final class KeyCatcherView: NSView {
    static weak var current: KeyCatcherView?
    static var sink: KeySink?

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { KeyLog.write("catcher swallowed keyDown \(event.keyCode)") }
    override func keyUp(with event: NSEvent) {}
    override func flagsChanged(with event: NSEvent) {}
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }       // ⌘ shortcuts still reach the menu bar

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let w = window else { return }
        Self.current = self
        if !(w.nextResponder is KeySink) {                 // slot the sink in after the window, keeping the rest of the chain intact
            let sink = KeySink(); sink.nextResponder = w.nextResponder; w.nextResponder = sink; Self.sink = sink
        }
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.styleMask.insert(.fullSizeContentView)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isMovableByWindowBackground = false
        for b: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
        // SwiftUI focuses the first text field on open, which would swallow Space, R and the synth keys. Start on this view.
        DispatchQueue.main.async {
            let ok = w.makeFirstResponder(self)
            KeyLog.write("launch: window=\(type(of: w)) isPanel=\(w is NSPanel) canBecomeKey=\(w.canBecomeKey) styleMask=\(w.styleMask.rawValue) "
                         + "catcherIsFirstResponder=\(ok && w.firstResponder === self) firstResponder=\(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
        }
    }
}

/// Ends text editing and hands keyboard focus back to the catch-all view (never to the bare window).
func releaseTextFocus(_ window: NSWindow?) { window?.makeFirstResponder(KeyCatcherView.current) }

/// Developer aid: records what happened to each key press, in the app's temp folder. No-op in release builds.
enum KeyLog {
    static func write(_ line: @autoclosure () -> String) {
        #if DEBUG
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("keys.log")
        let text = String(format: "%.3f ", Date().timeIntervalSince1970) + line() + "\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
        #endif
    }
}

struct TitleBarView: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        ZStack {
            Canvas { g, size in
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.surface))
                for y in stride(from: 3.0, to: size.height, by: 4) {
                    g.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Theme.ink))
                }
            }
            Text("SCRATCH").font(Theme.pixel(13)).tracking(2).foregroundStyle(Theme.ink)
                .padding(.horizontal, 16).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink, lineWidth: 2))
            HStack {
                TrafficLights()
                Spacer()
                Button { openSettings() } label: { Image(systemName: "gearshape.fill").font(.system(size: 12, weight: .bold)).frame(width: 24, height: 20) }
                    .buttonStyle(KeyCapStyle(radius: 6, border: 2.5, depth: 3))
                    .help("Settings: audio input, output and appearance (⌘,)").accessibilityLabel("Settings")
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 40)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink).frame(height: 3) }
        .gesture(WindowDragGesture())
    }
}

private struct TrafficLights: View {
    var body: some View {
        HStack(spacing: 8) {
            light(0xFF6B6B, "Close") { NSApp.keyWindow?.performClose(nil) }
            light(0xFFD166, "Minimize") { NSApp.keyWindow?.miniaturize(nil) }
            light(0x4ECDC4, "Zoom") { NSApp.keyWindow?.zoom(nil) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().strokeBorder(Theme.ink, lineWidth: 2))
    }
    private func light(_ hex: UInt32, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(Color(hex: hex)).frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(Theme.ink, lineWidth: 2))
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// Credit line along the bottom edge of the window.
struct FooterView: View {
    var body: some View {
        Text("made by howldev")
            .font(Theme.mono(11, .medium)).tracking(1.2)
            .foregroundStyle(Theme.ink.opacity(0.55))
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(Theme.deck)
            .overlay(alignment: .top) { Rectangle().fill(Theme.ink.opacity(0.18)).frame(height: 2) }
            .accessibilityLabel("Made by howldev")
    }
}

#if DEBUG
/// Developer aid: macOS beeps by calling `noResponderFor:` on the end of the responder chain. This logs that moment
/// (and suppresses the sound) so a test can prove a key press would have beeped.
enum BeepDetector {
    nonisolated(unsafe) static var installed = false
    static func install() {
        guard !installed, let a = class_getInstanceMethod(NSResponder.self, #selector(NSResponder.noResponder(for:))),
              let b = class_getInstanceMethod(NSResponder.self, #selector(NSResponder.nt_noResponderFor(_:))) else { return }
        method_exchangeImplementations(a, b); installed = true
    }
}
extension NSResponder {
    @objc func nt_noResponderFor(_ selector: Selector) { KeyLog.write("!!! BEEP: no responder claimed \(selector)") }
}
#endif
