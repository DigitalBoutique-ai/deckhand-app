// Renders Deckhand's icon: a graphite glass tile with a 3x3 dot grid, one dot Apple system red.
// Usage: swift scripts/make-icon.swift <outdir>   -> AppIcon.iconset/*, apple-touch-icon.png, favicon.png
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/icon")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int, inset: Bool) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // macOS icons sit inside a ~10% margin; touch icons fill the square (iOS masks them).
    let m = inset ? s * 0.098 : 0
    let rect = CGRect(x: m, y: m, width: s - 2 * m, height: s - 2 * m)
    let radius = inset ? rect.width * 0.225 : 0
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    if inset {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                      color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        ctx.addPath(path); ctx.setFillColor(CGColor(red: 0.1, green: 0.11, blue: 0.13, alpha: 1)); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let cs = CGColorSpaceCreateDeviceRGB()
    // Graphite -> deep teal, with a warm amber glow low right. No purple.
    let bg = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.16, green: 0.18, blue: 0.2, alpha: 1),
                                                   CGColor(red: 0.06, green: 0.2, blue: 0.24, alpha: 1)] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    let glow = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.85, green: 0.5, blue: 0.16, alpha: 0.45),
                                                     CGColor(red: 0.85, green: 0.5, blue: 0.16, alpha: 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: rect.maxX - rect.width * 0.15, y: rect.minY + rect.height * 0.12),
                           startRadius: 0, endCenter: CGPoint(x: rect.maxX - rect.width * 0.15, y: rect.minY + rect.height * 0.12),
                           endRadius: rect.width * 0.7, options: [])
    // Specular top highlight
    let spec = CGGradient(colorsSpace: cs, colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 0.18),
                                                     CGColor(red: 1, green: 1, blue: 1, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(spec, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY), options: [])
    // 3x3 dots; top-right dot red.
    let grid = rect.width * 0.56
    let dot = grid * 0.23
    let step = (grid - dot) / 2
    let ox = rect.midX - grid / 2, oy = rect.midY - grid / 2
    for r in 0..<3 {
        for c in 0..<3 {
            let isRed = (r == 2 && c == 2)
            let d = CGRect(x: ox + CGFloat(c) * step, y: oy + CGFloat(r) * step, width: dot, height: dot)
            if isRed {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: dot * 0.6, color: CGColor(red: 1, green: 0.23, blue: 0.19, alpha: 0.8))
                ctx.setFillColor(CGColor(red: 1, green: 0.231, blue: 0.188, alpha: 1))
                ctx.fillEllipse(in: d)
                ctx.restoreGState()
            } else {
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.82))
                ctx.fillEllipse(in: d)
            }
        }
    }
    ctx.restoreGState()
    if inset {
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.setLineWidth(max(1, s * 0.004))
        ctx.strokePath()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = out.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for sc in scales {
        let name = sc == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
        try! render(pt * sc, inset: true).write(to: iconset.appendingPathComponent(name))
    }
}
try! render(180, inset: false).write(to: out.appendingPathComponent("apple-touch-icon.png"))
try! render(64, inset: true).write(to: out.appendingPathComponent("favicon.png"))
print("wrote \(out.path)")
