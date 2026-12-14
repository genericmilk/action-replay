import AppKit
import CoreGraphics

let size = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1) // top-left origin

func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff)/255, green: CGFloat((hex >> 8) & 0xff)/255, blue: CGFloat(hex & 0xff)/255, alpha: a)
}

// Squircle plate
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let platePath = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: c(0x000000, 0.35))
ctx.addPath(platePath); ctx.setFillColor(c(0x1C1D22)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(platePath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0x3A3D46), c(0x16171B)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

// Film perforations
for row in [168.0, 818.0] {
    var x = 150.0
    while x < 880 {
        let r = CGRect(x: x, y: row, width: 44, height: 38)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.setFillColor(c(0xFFFFFF, 0.16)); ctx.fillPath()
        x += 76
    }
}

// Screen / frame
let screen = CGRect(x: 160, y: 250, width: 704, height: 524)
let screenPath = CGPath(roundedRect: screen, cornerWidth: 30, cornerHeight: 30, transform: nil)
ctx.saveGState()
ctx.addPath(screenPath); ctx.clip()
let sg = CGGradient(colorsSpace: cs, colors: [c(0x5AA9FF), c(0x2F5BD8)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sg, start: CGPoint(x: 160, y: 250), end: CGPoint(x: 864, y: 774), options: [])
// fake UI blocks
ctx.setFillColor(c(0xFFFFFF, 0.22))
ctx.fill(CGRect(x: 160, y: 250, width: 704, height: 64))
for (i, w) in [300.0, 420, 250, 360].enumerated() {
    ctx.addPath(CGPath(roundedRect: CGRect(x: 210, y: 360 + Double(i) * 80, width: w, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil))
    ctx.setFillColor(c(0xFFFFFF, 0.30)); ctx.fillPath()
}
ctx.restoreGState()

// Red circle annotation
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 14, color: c(0x000000, 0.45))
ctx.setStrokeColor(c(0xFF3B30)); ctx.setLineWidth(30); ctx.setLineCap(.round)
ctx.strokeEllipse(in: CGRect(x: 520, y: 400, width: 270, height: 200))
// Arrow
ctx.setStrokeColor(c(0xFFCC00)); ctx.setLineWidth(28)
ctx.move(to: CGPoint(x: 300, y: 700)); ctx.addLine(to: CGPoint(x: 492, y: 560)); ctx.strokePath()
ctx.setFillColor(c(0xFFCC00))
ctx.move(to: CGPoint(x: 545, y: 520)); ctx.addLine(to: CGPoint(x: 450, y: 535)); ctx.addLine(to: CGPoint(x: 510, y: 615)); ctx.closePath(); ctx.fillPath()
ctx.restoreGState()

// Badge
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 10, color: c(0x000000, 0.4))
ctx.setFillColor(c(0xFF3B30)); ctx.fillEllipse(in: CGRect(x: 480, y: 330, width: 104, height: 104))
ctx.restoreGState()
ctx.setStrokeColor(c(0xFFFFFF)); ctx.setLineWidth(8); ctx.strokeEllipse(in: CGRect(x: 484, y: 334, width: 96, height: 96))
// "1"
ctx.setFillColor(c(0xFFFFFF))
ctx.fill(CGRect(x: 524, y: 352, width: 18, height: 62))
ctx.move(to: CGPoint(x: 524, y: 352)); ctx.addLine(to: CGPoint(x: 542, y: 352)); ctx.addLine(to: CGPoint(x: 508, y: 376)); ctx.addLine(to: CGPoint(x: 504, y: 364)); ctx.closePath(); ctx.fillPath()
ctx.restoreGState()

// Plate highlight
ctx.addPath(CGPath(roundedRect: plate.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
ctx.setStrokeColor(c(0xFFFFFF, 0.12)); ctx.setLineWidth(4); ctx.strokePath()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
