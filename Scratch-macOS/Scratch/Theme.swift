import SwiftUI
import ScratchCore

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: opacity)
    }
}

/// Sunlit modern-retro hardware: thick espresso-ink borders, hard offset shadows, tactile keycaps.
enum Theme {
    /// A colour that switches with the window's appearance (the Appearance setting drives `NSApp.appearance`).
    private static func dyn(_ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light, alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
        })
    }

    // Lines, text and the hard shadows: espresso ink in light mode, warm cream in dark mode.
    static let ink = dyn(0x231F20, 0xF1EBDF)
    static let onInk = dyn(0xFFFFFF, 0x1B1817)               // text sitting on an ink-coloured badge
    static let shadow = dyn(0x231F20, 0x000000)              // the hard offset shadows and the lip under keycaps
    // Surfaces.
    static let window = dyn(0xFFFFFF, 0x211E1D)
    static let surface = dyn(0xFFFFFF, 0x3A3532)             // keycaps, pills, knob faces
    static let topBar = dyn(0xFFFDF8, 0x2A2523)
    static let deck = dyn(0xF4EBDB, 0x302A27)
    static let screw = dyn(0xD9CDB7, 0x4A423D)
    static let cream = dyn(0xFAF7F2, 0x141211)
    static let dots = dyn(0xE8E2D5, 0x2B2625)
    static let well = dyn(0xFFFFFF, 0x000000, lightAlpha: 0.6, darkAlpha: 0.30)   // the inset behind a waveform
    // Pastel tints (module cards, status pills).
    static let tintTangerine = dyn(0xFFE8D6, 0x4A3426)
    static let tintMint = dyn(0xD8F3DC, 0x2A4733)
    static let tintPeriwinkle = dyn(0xE0EAFF, 0x2E3560)
    static let tintButter = dyn(0xFFF3B0, 0x4D4724)
    static let tintRose = dyn(0xFFD0CC, 0x5A2D2B)
    // The piano is an object, not chrome: it stays ivory and ebony in both modes.
    static let pianoInk = Color(hex: 0x231F20)
    static let ivory = Color(hex: 0xFFFFFF)

    // Accents are the same in both modes.
    static let coral = Color(hex: 0xFF4D4D)
    static let coralDark = Color(hex: 0xB91C1C)
    static let blue = Color(hex: 0x3B82F6)
    static let blueDark = Color(hex: 0x1D4ED8)
    static let oled = Color(hex: 0x18181B)
    static let mint = Color(hex: 0x4ADE80)
    static let butter = Color(hex: 0xFFD166)
    static let soloGreen = Color(hex: 0x7DF0B0)

    static func pixel(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .monospaced) }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: .monospaced) }

    static func layerBG(_ i: Int) -> Color {
        [tintTangerine, tintMint, tintPeriwinkle, tintButter][i % 4]       // same hues as layerPalette, deeper in dark mode
    }
    static func layerBar(_ i: Int) -> Color { Color(hex: layerPalette[i % layerPalette.count].bar) }
}

/// A mechanical keycap: ink border, hard lip underneath, drops when pressed.
struct KeyCapStyle: ButtonStyle {
    var fill: Color = Theme.surface
    var foreground: Color = Theme.ink
    var lip: Color? = nil                    // coloured lip (record, export); the ink outline sits below it
    var radius: CGFloat = 10
    var pressed = false                       // held down by a keyboard shortcut or an "on" state
    var pressedFill: Color? = nil
    var border: CGFloat = 3
    var depth: CGFloat = 4                   // how far the key stands proud of the panel
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed || pressed
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .foregroundStyle(foreground)
            .background(shape.fill(down ? (pressedFill ?? fill) : fill))
            .overlay(shape.strokeBorder(Theme.ink, lineWidth: border))
            .offset(y: down ? depth - 1 : 0)
            .background(alignment: .top) {
                ZStack {
                    if lip != nil { shape.fill(Theme.shadow).offset(y: depth + 3) }
                    shape.fill(lip ?? Theme.shadow).offset(y: depth)
                }
            }
            .padding(.bottom, lip == nil ? depth : depth + 3)
            .opacity(enabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.05), value: down)
    }
}

extension View {
    /// Small caps label used all over the hardware panel.
    func sectionLabel(_ color: Color = Theme.ink.opacity(0.6)) -> some View {
        font(Theme.pixel(10)).tracking(1.5).foregroundStyle(color)
    }
    func hardShadow(_ d: CGFloat = 4, radius: CGFloat, color: Color = Theme.shadow) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(color).offset(x: d, y: d))
    }
}

struct Pill: View {
    let text: String
    var fill: Color = Theme.surface
    var foreground: Color = Theme.ink
    var body: some View {
        Text(text).font(Theme.pixel(11)).tracking(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(Theme.ink, lineWidth: 2))
    }
}

/// Set only by the developer snapshot mode, where AppKit-backed controls are drawn as plain shapes (ImageRenderer cannot draw them).
private struct SnapshottingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var snapshotting: Bool { get { self[SnapshottingKey.self] } set { self[SnapshottingKey.self] = newValue } } }
