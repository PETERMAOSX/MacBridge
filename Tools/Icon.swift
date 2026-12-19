import AppKit

let dir = URL(fileURLWithPath: ".build/MacBridge.iconset")
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let n = size * scale
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
        let tile = NSBezierPath(
            roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 190, yRadius: 190)
        NSGradient(
            starting: NSColor(srgbRed: 0.10, green: 0.16, blue: 0.63, alpha: 1),
            ending: NSColor(srgbRed: 0.17, green: 0.80, blue: 1, alpha: 1))!.draw(in: tile, angle: 68)
        NSColor.white.withAlphaComponent(0.32).setStroke()
        tile.lineWidth = 7
        tile.stroke()
        for i in 0...1 {
            ctx.saveGState()
            if i == 1 {
                ctx.translateBy(x: 1024, y: 1024)
                ctx.rotate(by: .pi)
            }
            let path = NSBezierPath()
            path.move(to: .init(x: 268, y: 613))
            path.line(to: .init(x: 756, y: 613))
            path.move(to: .init(x: 625, y: 744))
            path.line(to: .init(x: 756, y: 613))
            path.line(to: .init(x: 625, y: 482))
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = 77
            (i == 0 ? NSColor.white : NSColor(srgbRed: 0.61, green: 1, blue: 0.95, alpha: 1)).setStroke()
            path.stroke()
            ctx.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(file))
    }
}
