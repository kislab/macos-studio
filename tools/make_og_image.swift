import AppKit
let a = CommandLine.arguments
let W: CGFloat = 1200, H: CGFloat = 630
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let bg = NSGradient(starting: NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.18, alpha: 1), ending: NSColor(calibratedRed: 0.10, green: 0.22, blue: 0.48, alpha: 1))!
bg.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 30)
// screenshot on the right, clipped with rounded corners
let shot = NSImage(contentsOfFile: a[2])!
let sw: CGFloat = 600, sh = sw * shot.size.height / shot.size.width
let sr = NSRect(x: W - sw - 50, y: (H - sh) / 2, width: sw, height: sh)
NSGraphicsContext.saveGraphicsState()
NSBezierPath(roundedRect: sr, xRadius: 18, yRadius: 18).addClip()
shot.draw(in: sr)
NSGraphicsContext.restoreGraphicsState()
NSImage(contentsOfFile: a[1])!.draw(in: NSRect(x: 70, y: H - 60 - 110, width: 110, height: 110))
func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ top: CGFloat, _ alpha: CGFloat) {
    let p = NSMutableParagraphStyle(); p.lineSpacing = 6
    NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.white.withAlphaComponent(alpha), .paragraphStyle: p])
        .draw(in: NSRect(x: 70, y: H - top - 200, width: 470, height: 200))
}
text("OS Studio", 72, .bold, 200, 1)
text("macOS-Installer, USB-Sticks und iPhone-Firmware für die Mac-Werkstatt", 30, .medium, 310, 0.88)
text("osstudio.shop", 26, .semibold, 520, 0.6)
try! rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])!.write(to: URL(fileURLWithPath: a[3]))
