import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024, c = NSPoint(x: 512 * s, y: 512 * s)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 186 * s, yRadius: 186 * s)
    NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.17, blue: 0.33, alpha: 1), ending: NSColor(srgbRed: 0.04, green: 0.06, blue: 0.14, alpha: 1))!.draw(in: tile, angle: -90)
    func ring(_ r: CGFloat, _ w: CGFloat, _ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        let p = NSBezierPath(); p.appendArc(withCenter: c, radius: r * s, startAngle: from, endAngle: to, clockwise: true); p.lineWidth = w * s; p.lineCapStyle = .round; color.setStroke(); p.stroke()
    }
    ring(250, 44, 90, 90.01 - 360, NSColor(white: 1, alpha: 0.13))
    ring(250, 44, 90, -150, NSColor(srgbRed: 0.93, green: 0.95, blue: 1, alpha: 1))
    NSColor(srgbRed: 1, green: 0.78, blue: 0.42, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - 62 * s, y: c.y - 62 * s, width: 124 * s, height: 124 * s)).fill()
    return rep.representation(using: .png, properties: [:])!
}
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    try! draw(pt * scale).write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
}
