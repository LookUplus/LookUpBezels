import AppKit

@main
struct MakeIcon {
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        var representations = Data()
        for (tag, pixels) in [("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64),
                              ("ic07", 128), ("ic08", 256), ("ic13", 256), ("ic09", 512),
                              ("ic14", 512), ("ic10", 1024)] {
            let image = draw(pixels: pixels)
            representations.append(contentsOf: tag.utf8)
            appendLength(image.count + 8, to: &representations)
            representations.append(image)
        }
        var icon = Data("icns".utf8)
        appendLength(representations.count + 8, to: &icon)
        icon.append(representations)
        try icon.write(to: output)
    }

    private static func appendLength(_ length: Int, to data: inout Data) {
        var encoded = UInt32(length).bigEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }

    private static func draw(pixels: Int) -> Data {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let graphics = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high
        let scale = Double(pixels) / 1024
        graphics.cgContext.scaleBy(x: scale, y: scale)

        let background = rounded(72, 72, 880, 880, radius: 206)
        rgb(0x161827).withAlphaComponent(0.18).setFill()
        rounded(72, 58, 880, 880, radius: 206).fill()
        NSGradient(starting: rgb(0x4A4E66), ending: rgb(0x222534))?.draw(in: background, angle: -55)
        rgb(0xC1BAD6).withAlphaComponent(0.28).setStroke()
        background.lineWidth = 3
        background.stroke()

        let display = rounded(229, 356, 508, 337, radius: 58)
        rgb(0x292C40).setFill()
        display.fill()
        rgb(0xDDD8F0).setStroke()
        display.lineWidth = 26
        display.stroke()
        let screen = rounded(268, 395, 430, 259, radius: 25)
        rgb(0x77788D).setStroke()
        screen.lineWidth = 7
        screen.stroke()
        let stand = NSBezierPath()
        stand.move(to: NSPoint(x: 215, y: 317))
        stand.line(to: NSPoint(x: 739, y: 317))
        stand.lineCapStyle = .round
        stand.lineWidth = 14
        rgb(0xB6B2CE).setStroke()
        stand.stroke()

        let phone = rounded(563, 259, 212, 369, radius: 48)
        rgb(0x382D3A).setFill()
        phone.fill()
        rgb(0xFF9F75).setStroke()
        phone.lineWidth = 25
        phone.stroke()
        let phoneScreen = rounded(595, 291, 148, 305, radius: 24)
        rgb(0xD2846B).setStroke()
        phoneScreen.lineWidth = 7
        phoneScreen.stroke()
        rgb(0xFFAD8A).setFill()
        rounded(640, 559, 58, 10, radius: 5).fill()

        return image.representation(using: .png, properties: [:])!
    }

    private static func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                                radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius)
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                blue: Double(hex & 255) / 255, alpha: 1)
    }
}
