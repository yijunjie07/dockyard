// 生成 App 图标：swift tools/make_icon.swift <输出目录>.iconset
// 圆角方块 + 深海蓝渐变底色 + 白色的锚（Dockyard = 船坞：船停稳、出事了能回来）
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS 图标网格：内容区约 80%，留阴影边
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset * 1.1, width: s - inset * 2, height: s - inset * 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = s * 0.025
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.set()
    NSGradient(colors: [NSColor(calibratedRed: 0.12, green: 0.52, blue: 0.66, alpha: 1),
                        NSColor(calibratedRed: 0.07, green: 0.20, blue: 0.42, alpha: 1)])!
        .draw(in: path, angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    // 锚：上面一个环，一根竖杆、一道横杆，下面一道弧，两头是爪。线条粗、轮廓简单，16 像素也认得出
    let r = rect, lw = r.width * 0.075
    func P(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
    NSColor.white.setStroke()
    NSColor.white.setFill()
    let ring = NSBezierPath(ovalIn: NSRect(x: r.minX + 0.435 * r.width, y: r.minY + 0.70 * r.height,
                                           width: 0.13 * r.width, height: 0.13 * r.height))
    ring.lineWidth = lw * 0.8
    ring.stroke()
    // 竖杆用平头，免得圆头伸进环里；横杆用圆头
    for (from, to, cap) in [(P(0.5, 0.70), P(0.5, 0.20), NSBezierPath.LineCapStyle.butt),
                            (P(0.33, 0.62), P(0.67, 0.62), .round)] {
        let line = NSBezierPath()
        line.move(to: from)
        line.line(to: to)
        line.lineWidth = lw
        line.lineCapStyle = cap
        line.stroke()
    }
    let arc = NSBezierPath()
    arc.appendArc(withCenter: P(0.5, 0.44), radius: r.width * 0.25, startAngle: 200, endAngle: 340, clockwise: false)
    arc.lineWidth = lw
    arc.lineCapStyle = .round
    arc.stroke()
    let c20 = cos(20 * CGFloat.pi / 180), s20 = sin(20 * CGFloat.pi / 180)
    for dir: CGFloat in [-1, 1] {
        let cx = 0.5 + dir * 0.25 * c20, cy = 0.44 - 0.25 * s20
        let fluke = NSBezierPath()
        fluke.move(to: P(cx - 0.075 * dir, cy + 0.01))
        fluke.line(to: P(cx + 0.045 * dir, cy + 0.11))
        fluke.line(to: P(cx + 0.06 * dir, cy - 0.04))
        fluke.close()
        fluke.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
