// 生成 App 图标：swift tools/make_icon.swift <输出目录>.iconset
// 圆角方块 + 深海蓝渐变底色 + 白色船（Dockyard = 船坞）+ 底部一道水线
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

    let cfg = NSImage.SymbolConfiguration(pointSize: rect.width * 0.40, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let sym = NSImage(systemSymbolName: "ferry.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg) {
        let sz = sym.size
        sym.draw(in: NSRect(x: rect.midX - sz.width / 2, y: rect.minY + rect.height * 0.34,
                            width: sz.width, height: sz.height))
    }
    // 水线：两道浅色波浪
    for (k, alpha) in [(0, 0.55), (1, 0.30)] {
        let y = rect.minY + rect.height * (0.25 - 0.08 * CGFloat(k))
        let wave = NSBezierPath()
        let left = rect.minX + rect.width * 0.2, right = rect.maxX - rect.width * 0.2
        let n = 4, step = (right - left) / CGFloat(n), amp = rect.height * 0.025
        wave.move(to: NSPoint(x: left, y: y))
        for t in 0..<n {
            let x0 = left + CGFloat(t) * step
            wave.curve(to: NSPoint(x: x0 + step, y: y),
                       controlPoint1: NSPoint(x: x0 + step * 0.25, y: y + amp),
                       controlPoint2: NSPoint(x: x0 + step * 0.75, y: y - amp))
        }
        wave.lineWidth = rect.width * 0.03
        wave.lineCapStyle = .round
        NSColor.white.withAlphaComponent(alpha).setStroke()
        wave.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
