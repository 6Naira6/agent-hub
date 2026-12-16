import AppKit

// Draws the Agent Hub icon into an .iconset folder (argv[1]).
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)

    // Body
    NSGradient(colors: [c(0x1A2130), c(0x07090D)])!.draw(in: shape, angle: -90)
    c(0xFFFFFF, 0.08).setStroke(); shape.lineWidth = max(1, s * 0.006); shape.stroke()

    // Title-bar dots in the four provider colours.
    let dots: [UInt32] = [0x5EEAD4, 0xF0936A, 0x7AA7FF, 0xC4A1FF]
    let d = rect.width * 0.06
    for (i, h) in dots.enumerated() {
        let x = rect.minX + rect.width * 0.12 + CGFloat(i) * d * 1.7
        let y = rect.maxY - rect.width * 0.17
        c(h).setFill(); NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
    }

    // Prompt glyph ">_"
    let font = NSFont.monospacedSystemFont(ofSize: rect.width * 0.36, weight: .bold)
    let para = NSMutableParagraphStyle(); para.alignment = .left
    let shadow = NSShadow(); shadow.shadowColor = c(0x5EEAD4, 0.55); shadow.shadowBlurRadius = s * 0.04
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: c(0x5EEAD4), .paragraphStyle: para, .shadow: shadow]
    let text = NSAttributedString(string: ">_", attributes: attrs)
    let size = text.size()
    text.draw(at: NSPoint(x: rect.minX + rect.width * 0.13, y: rect.minY + rect.height * 0.40 - size.height / 2))

    // Stacked "agent" lines on the right.
    for i in 0..<3 {
        let w = rect.width * [0.30, 0.22, 0.26][i]
        let y = rect.minY + rect.height * (0.22 + CGFloat(i) * 0.085)
        let line = NSBezierPath(roundedRect: NSRect(x: rect.maxX - rect.width * 0.12 - w, y: y, width: w, height: rect.height * 0.035),
                                xRadius: rect.height * 0.0175, yRadius: rect.height * 0.0175)
        c(dots[i + 1], 0.8).setFill(); line.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(base * scale).write(to: out.appendingPathComponent(name))
    }
}
