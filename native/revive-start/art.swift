import AppKit
import CoreText
// Renders the Revive logo (own drawing) and the word mark; output as raw bytes for the splash and PNG for GRUB and the program.
let out = CommandLine.arguments[1]
CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, .process, nil)
let blue = (CGColor(srgbRed: 0.16, green: 0.52, blue: 1, alpha: 1), CGColor(srgbRed: 0.03, green: 0.16, blue: 0.50, alpha: 1))
func context(_ w: Int, _ h: Int) -> CGContext { CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)! }
/// Logo in a 168 x 168 design box, y down.
func logo(_ c: CGContext, pulse: Bool) {
    let box = CGPath(roundedRect: CGRect(x: 4, y: 4, width: 160, height: 160), cornerWidth: 38, cornerHeight: 38, transform: nil)
    c.saveGState(); c.addPath(box); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [blue.0, blue.1] as CFArray, locations: [0, 1])!, start: CGPoint(x: 30, y: 0), end: CGPoint(x: 138, y: 168), options: [])
    c.setBlendMode(.screen); c.drawRadialGradient(CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 1, green: 0.62, blue: 0.32, alpha: 0.85), CGColor(srgbRed: 1, green: 0.55, blue: 0.3, alpha: 0)] as CFArray, locations: [0, 1])!, startCenter: CGPoint(x: 128, y: 14), startRadius: 0, endCenter: CGPoint(x: 128, y: 14), endRadius: 92, options: [])
    c.restoreGState()
    c.addPath(CGPath(roundedRect: CGRect(x: 4.75, y: 4.75, width: 158.5, height: 158.5), cornerWidth: 37.3, cornerHeight: 37.3, transform: nil)); c.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22)); c.setLineWidth(1.5); c.strokePath()
    // drive
    c.setStrokeColor(.white); c.setLineWidth(7); c.setLineJoin(.round)
    c.addPath(CGPath(roundedRect: CGRect(x: 34, y: 46, width: 100, height: 76), cornerWidth: 15, cornerHeight: 15, transform: nil)); c.strokePath()
    c.setFillColor(CGColor(srgbRed: 0.36, green: 0.95, blue: 0.52, alpha: 1)); c.fillEllipse(in: CGRect(x: 113, y: 101, width: 9, height: 9))
    if pulse { c.setLineCap(.round); c.setLineWidth(6); c.addLines(between: [(47,84),(63,84),(72,66),(85,103),(94,84),(121,84)].map { CGPoint(x: $0.0, y: $0.1) }); c.strokePath() }
}
func write(_ c: CGContext, _ name: String) { try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name)) }
func bytes(_ c: CGContext) -> UnsafeBufferPointer<UInt8> { UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: c.width * c.height * 4) }
func text(_ size: CGFloat) -> CTLine {
    let d = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: "Adwaita Sans", kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.4]] as CFDictionary)
    return CTLineCreateWithAttributedString(NSAttributedString(string: "OSStudio Revive", attributes: [.font: CTFontCreateWithFontDescriptor(d, size, nil), .foregroundColor: NSColor.white, .kern: -0.4 * size / 26]))
}
for k in [1, 2] {
    let c = context(112 * k, 112 * k); c.translateBy(x: 0, y: CGFloat(112 * k)); c.scaleBy(x: CGFloat(k) * 112 / 168, y: -CGFloat(k) * 112 / 168); logo(c, pulse: false)
    try! Data(bytes(c)).write(to: URL(fileURLWithPath: "\(out)/logo\(k).raw"))
    let t = context(260 * k, 40 * k), line = text(26 * CGFloat(k)); let w = CTLineGetTypographicBounds(line, nil, nil, nil)
    t.textPosition = CGPoint(x: (Double(260 * k) - w) / 2, y: Double(11 * k)); CTLineDraw(line, t)
    let b = bytes(t); try! Data(stride(from: 3, to: b.count, by: 4).map { b[$0] }).write(to: URL(fileURLWithPath: "\(out)/text\(k).raw"))
    write(t, "text\(k).png")
}
let big = context(512, 512); big.translateBy(x: 0, y: 512); big.scaleBy(x: 512/168, y: -512/168); logo(big, pulse: true); write(big, "logo.png")
