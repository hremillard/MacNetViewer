import AppKit

// Draw the same mark at each size so small icons are crisp on both display scales.
func drawIcon(_ pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    let factor = CGFloat(pixels) / 1024
    ctx.scaleBy(x: factor, y: factor)
    let shape = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 192, yRadius: 192)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * factor), blur: 24 * factor,
                  color: NSColor.black.withAlphaComponent(0.25).cgColor)
    NSColor.systemBlue.setFill()
    shape.fill()
    ctx.restoreGState()
    NSGradient(colors: [
        NSColor(srgbRed: 0.10, green: 0.70, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.09, green: 0.40, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.19, green: 0.16, blue: 0.79, alpha: 1)
    ])!.draw(in: shape, angle: -60)
    shape.lineWidth = 7
    NSColor.white.withAlphaComponent(0.25).setStroke()
    shape.stroke()
    ctx.setShadow(offset: CGSize(width: 0, height: -9 * factor), blur: 18 * factor,
                  color: NSColor.black.withAlphaComponent(0.14).cgColor)
    for i in 0..<2 {
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: 380, y: 731))
        path.line(to: NSPoint(x: 380, y: 302))
        path.move(to: NSPoint(x: 248, y: 424))
        path.line(to: NSPoint(x: 380, y: 292))
        path.line(to: NSPoint(x: 512, y: 424))
        path.lineWidth = pixels <= 32 ? 92 : 80
        if i == 1 {
            path.transform(using: AffineTransform(translationByX: -512, byY: -512))
            path.transform(using: AffineTransform(rotationByDegrees: 180))
            path.transform(using: AffineTransform(translationByX: 512, byY: 512))
        }
        (i == 0 ? NSColor.white : NSColor(srgbRed: 0.44, green: 1, blue: 0.90, alpha: 1)).setStroke()
        path.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for edge in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try drawIcon(edge * scale).write(to: dir.appendingPathComponent("icon_\(edge)x\(edge)\(suffix).png"))
    }
}
