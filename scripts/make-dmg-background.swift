import AppKit

// Finder uses a 720 × 460 point window. Export both resolutions for Retina displays.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let width = 720
let height = 460

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

for scale in [1, 2] {
    let context = CGContext(data: nil, width: width * scale, height: height * scale,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    let gradient = CGGradient(colorsSpace: nil,
                              colors: [color(0xF8F9FE), color(0xEDF3FC)] as CFArray,
                              locations: [0, 1])!
    context.drawLinearGradient(gradient, start: .zero,
                               end: CGPoint(x: width, y: height), options: [.drawsAfterEndLocation])

    func glow(_ hex: UInt32, at point: CGPoint, radius: CGFloat, opacity: CGFloat) {
        let gradient = CGGradient(colorsSpace: nil,
                                  colors: [color(hex, alpha: opacity), color(hex, alpha: 0)] as CFArray,
                                  locations: [0, 1])!
        context.drawRadialGradient(gradient, startCenter: point, startRadius: 0,
                                   endCenter: point, endRadius: radius, options: [])
    }
    glow(0xAB82F9, at: CGPoint(x: 75, y: 335), radius: 360, opacity: 0.20)
    glow(0x59DAF4, at: CGPoint(x: 650, y: 75), radius: 390, opacity: 0.19)
    glow(0xFFFFFF, at: CGPoint(x: 365, y: 205), radius: 280, opacity: 0.8)

    // Quiet orbital lines echo the time-machine icon without competing with the files.
    context.setLineWidth(0.8)
    context.setStrokeColor(color(0x8A9CCD, alpha: 0.11))
    for inset in [0.0, 24.0] {
        context.strokeEllipse(in: CGRect(x: -180 - inset, y: 326 - inset,
                                         width: 390 + inset * 2, height: 390 + inset * 2))
        context.strokeEllipse(in: CGRect(x: 610 - inset, y: -220 - inset,
                                         width: 340 + inset * 2, height: 340 + inset * 2))
    }

    for x in [205.0, 515.0] {
        let plate = CGRect(x: x - 81, y: 160, width: 162, height: 162)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 7), blur: 22,
                           color: color(0x50629B, alpha: 0.06))
        context.setFillColor(color(0xFFFFFF, alpha: 0.48))
        context.addPath(CGPath(roundedRect: plate, cornerWidth: 35, cornerHeight: 35, transform: nil))
        context.fillPath()
        context.restoreGState()
        context.setStrokeColor(color(0xFFFFFF, alpha: 0.85))
        context.setLineWidth(1)
        context.addPath(CGPath(roundedRect: plate, cornerWidth: 35, cornerHeight: 35, transform: nil))
        context.strokePath()
    }

    context.setStrokeColor(color(0x7F8CB0, alpha: 0.7))
    context.setLineWidth(2)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 333, y: 239))
    context.addLine(to: CGPoint(x: 387, y: 239))
    context.move(to: CGPoint(x: 378, y: 230))
    context.addLine(to: CGPoint(x: 387, y: 239))
    context.addLine(to: CGPoint(x: 378, y: 248))
    context.strokePath()

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    func text(_ value: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, hex: UInt32) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        (value as NSString).draw(in: CGRect(x: 40, y: y, width: 640, height: 45), withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(cgColor: color(hex))!,
            .paragraphStyle: paragraph,
            .kern: size > 20 ? -0.6 : 0
        ])
    }
    text("Action Replay", y: 57, size: 30, weight: .semibold, hex: 0x27304C)
    text("Drag to Applications to install.", y: 383, size: 14, weight: .regular, hex: 0x68738F)
    NSGraphicsContext.restoreGraphicsState()

    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    bitmap.size = NSSize(width: width, height: height)
    let filename = scale == 1 ? "dmg-background.png" : "dmg-background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
}
