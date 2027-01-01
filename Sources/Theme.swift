import AppKit
import SwiftUI

enum BezelTheme {
    static let canvas = color(0xF2F1F6, 0x1F2230)
    static let sidebar = color(0xF8F7FB, 0x252837)
    static let surface = color(0xFFFFFF, 0x2D3142)
    static let border = color(0xE2DFE9, 0x44485B)
    static let ink = color(0x2D3142, 0xF2F1F6)
    static let muted = color(0x585967, 0xC6C8D8)
    static let graphite = color(0x2D3142, 0x2D3142)
    static let coral = color(0xEF8354, 0xEF8354)
    static let coralInk = color(0x864128, 0xFFB496)
    static let coralWash = color(0xFCE6DD, 0x503A3B)
    static let neutralWash = color(0xECE9F2, 0x3B4055)
    static let lavender = color(0x69568D, 0xD1BFF7)
    static let jade = color(0x256B58, 0x8DDBC2)
    static let jadeWash = color(0xE1F3EA, 0x2D4947)
    static let warning = color(0x8D4F22, 0xF9BA81)

    static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            rgb(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                blue: Double(hex & 255) / 255, alpha: 1)
    }
}

struct BezelButton: ButtonStyle {
    var prominent = false
    var small = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: small ? 8 : 10, style: .continuous)
        configuration.label
            .font(.system(size: small ? 12 : 13, weight: .semibold))
            .foregroundStyle(prominent ? BezelTheme.graphite : BezelTheme.ink)
            .padding(.horizontal, small ? 11 : 13)
            .padding(.vertical, small ? 6 : 9)
            .background(prominent ? BezelTheme.coral : BezelTheme.surface, in: shape)
            .overlay { shape.strokeBorder(prominent ? .clear : BezelTheme.border, lineWidth: 1) }
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.48)
            .contentShape(shape)
    }
}

extension View {
    func bezelPanel(radius: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(BezelTheme.surface, in: shape)
            .overlay { shape.strokeBorder(BezelTheme.border, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct BezelGlyph: View {
    let symbol: String
    var tint = BezelTheme.coralInk
    var fill = BezelTheme.coralWash
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.43, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(fill, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct WindowIllustration: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 276, size.height / 166)
            let x = (size.width - 276 * scale) / 2
            let y = (size.height - 166 * scale) / 2
            func rect(_ left: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
                CGRect(x: x + left * scale, y: y + top * scale, width: width * scale, height: height * scale)
            }

            for row in 0..<8 {
                for column in 0..<12 {
                    let dot = rect(30 + CGFloat(column) * 20, 13 + CGFloat(row) * 20, 1.35, 1.35)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.13)))
                }
            }

            let monitor = Path(roundedRect: rect(28, 32, 166, 100), cornerRadius: 10 * scale)
            let screen = Path(roundedRect: rect(37, 41, 148, 82), cornerRadius: 4 * scale)
            context.fill(monitor, with: .color(Color(red: 0.18, green: 0.20, blue: 0.28)))
            context.stroke(monitor, with: .color(.white.opacity(0.64)), lineWidth: 1.25 * scale)
            context.stroke(screen, with: .color(.white.opacity(0.23)), lineWidth: scale)
            var base = Path()
            base.move(to: CGPoint(x: x + 21 * scale, y: y + 139 * scale))
            base.addLine(to: CGPoint(x: x + 202 * scale, y: y + 139 * scale))
            context.stroke(base, with: .color(.white.opacity(0.34)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))

            let phone = Path(roundedRect: rect(160, 44, 65, 107), cornerRadius: 13 * scale)
            let phoneScreen = Path(roundedRect: rect(167, 51, 51, 93), cornerRadius: 8 * scale)
            let slot = Path(roundedRect: rect(185, 58, 15, 3), cornerRadius: 1.5 * scale)
            context.fill(phone, with: .color(Color(red: 0.24, green: 0.21, blue: 0.27)))
            context.stroke(phone, with: .color(BezelTheme.coral), lineWidth: 1.5 * scale)
            context.stroke(phoneScreen, with: .color(BezelTheme.coral.opacity(0.48)), lineWidth: scale)
            context.fill(slot, with: .color(BezelTheme.coral.opacity(0.8)))

            let corner = Path(roundedRect: rect(229, 26, 24, 24), cornerRadius: 6 * scale)
            context.stroke(corner, with: .color(BezelTheme.coral.opacity(0.5)), lineWidth: scale)
            var plus = Path()
            plus.move(to: CGPoint(x: x + 236 * scale, y: y + 38 * scale))
            plus.addLine(to: CGPoint(x: x + 246 * scale, y: y + 38 * scale))
            plus.move(to: CGPoint(x: x + 241 * scale, y: y + 33 * scale))
            plus.addLine(to: CGPoint(x: x + 241 * scale, y: y + 43 * scale))
            context.stroke(plus, with: .color(BezelTheme.coral), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}


enum BezelAppearanceMode: String, CaseIterable {
    case system, light, dark

    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色模式"
        case .dark: "深色模式"
        }
    }

    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static func load() -> BezelAppearanceMode {
        UserDefaults.standard.string(forKey: "appearance.v1")
            .flatMap(BezelAppearanceMode.init(rawValue:)) ?? .system
    }
}
