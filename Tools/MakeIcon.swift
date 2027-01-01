import AppKit
import Foundation

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ ctx: CGContext, _ path: CGPath, _ hex: UInt32, alpha: CGFloat = 1) {
    ctx.addPath(path)
    ctx.setFillColor(color(hex, alpha: alpha))
    ctx.fillPath()
}

func stroke(_ ctx: CGContext, _ path: CGPath, _ hex: UInt32, width: CGFloat, alpha: CGFloat = 1) {
    ctx.addPath(path)
    ctx.setLineWidth(width)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(color(hex, alpha: alpha))
    ctx.strokePath()
}

func layer(_ assets: URL, _ filename: String, draw: (CGContext) -> Void) throws {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx)
    let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: assets.appendingPathComponent(filename))
}

@main
struct BezelsIconGenerator {
    static func main() throws {
        let icon = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let assets = icon.appendingPathComponent("Assets", isDirectory: true)
        try? FileManager.default.removeItem(at: icon)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)

        try layer(assets, "Display.png") { ctx in
            ctx.translateBy(x: 445, y: 600)
            let outer = CGRect(x: -300, y: -190, width: 600, height: 396)
            fill(ctx, rounded(outer, radius: 46), 0xECE9F2)
            fill(ctx, rounded(outer.insetBy(dx: 14, dy: 14), radius: 34), 0x2A2E3F)
            fill(ctx, rounded(CGRect(x: -262, y: -140, width: 148, height: 116), radius: 18), 0x3B4055)
            fill(ctx, rounded(CGRect(x: -96, y: -140, width: 348, height: 36), radius: 14), 0x585967)
            fill(ctx, rounded(CGRect(x: -96, y: -90, width: 268, height: 24), radius: 12), 0x44485B)
            fill(ctx, rounded(CGRect(x: -262, y: -8, width: 514, height: 116), radius: 20), 0x303548)
            stroke(ctx, rounded(CGRect(x: -246, y: 2, width: 118, height: 96), radius: 14), 0xEF8354, width: 5, alpha: 0.85)
            stroke(ctx, rounded(CGRect(x: -110, y: 2, width: 118, height: 96), radius: 14), 0x9DA6B8, width: 4, alpha: 0.6)
            fill(ctx, rounded(CGRect(x: -64, y: -226, width: 128, height: 44), radius: 10), 0xD9D5E6)
            fill(ctx, rounded(CGRect(x: -144, y: -250, width: 288, height: 28), radius: 14), 0xECE9F2)
        }

        try layer(assets, "Phone.png") { ctx in
            ctx.translateBy(x: 678, y: 442)
            ctx.rotate(by: -0.1)
            let body = CGRect(x: -142, y: -232, width: 284, height: 464)
            fill(ctx, rounded(body, radius: 58), 0xEF8354)
            ctx.saveGState()
            ctx.addPath(rounded(body, radius: 58))
            ctx.clip()
            let grad = CGGradient(colorsSpace: space,
                                  colors: [color(0xF9A27F), color(0xEF8354), color(0xE06E40)] as CFArray,
                                  locations: [0, 0.5, 1])!
            ctx.drawLinearGradient(grad, start: CGPoint(x: -142, y: 232), end: CGPoint(x: 142, y: -232), options: [])
            ctx.restoreGState()
            fill(ctx, rounded(body.insetBy(dx: 15, dy: 15), radius: 44), 0x232736)
            fill(ctx, rounded(CGRect(x: -48, y: 192, width: 96, height: 16), radius: 8), 0x2D3142)
            stroke(ctx, rounded(CGRect(x: -102, y: -76, width: 204, height: 236), radius: 30), 0xEF8354, width: 9)
            fill(ctx, rounded(CGRect(x: -76, y: -44, width: 152, height: 22), radius: 11), 0x585967)
            fill(ctx, rounded(CGRect(x: -76, y: 0, width: 112, height: 20), radius: 10), 0x44485B)
        }

        let manifest = """
        {
          "fill-specializations": [
            {
              "value": {
                "linear-gradient": [
                  "extended-srgb:0.34510,0.34902,0.40392,1.00000",
                  "extended-srgb:0.17647,0.19216,0.25882,1.00000"
                ]
              }
            },
            { "appearance": "dark", "value": "system-dark" }
          ],
          "groups": [
            {
              "layers": [{ "image-name": "Phone.png", "name": "移动边框", "glass": false }],
              "shadow": { "kind": "neutral", "opacity": 0.4 },
              "specular": true
            },
            {
              "layers": [{ "image-name": "Display.png", "name": "桌面显示器", "glass": false }],
              "shadow": { "kind": "neutral", "opacity": 0.3 },
              "specular": true
            }
          ],
          "supported-platforms": { "squares": ["macOS"] }
        }
        """
        try manifest.write(to: icon.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
    }
}
