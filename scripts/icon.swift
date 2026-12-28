// 앱 아이콘을 그려 iconset 폴더로 저장한다. 사용법: swift scripts/icon.swift <폴더>
import AppKit
let dir = CommandLine.arguments[1]
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale, u = CGFloat(px) / 1024
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: NSColor) {
            c.setFill()
            NSBezierPath(roundedRect: NSRect(x: x * u, y: y * u, width: w * u, height: h * u), xRadius: r * u, yRadius: r * u).fill()
        }
        box(100, 100, 824, 824, 186, NSColor(red: 0.10, green: 0.24, blue: 0.36, alpha: 1))
        for (i, y) in [CGFloat(270), 442, 614].enumerated() {
            box(262, y, 500, 140, 36, .white)
            box(310, y + 46, 48, 48, 24, i == 2 ? NSColor(red: 0.93, green: 0.30, blue: 0.22, alpha: 1) : NSColor(red: 0.13, green: 0.62, blue: 0.48, alpha: 1))
        }
        try! rep.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: "\(dir)/icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"))
    }
}
