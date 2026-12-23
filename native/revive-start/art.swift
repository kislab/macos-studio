import AppKit
import CoreText
// Pictures for the start animation, as raw bytes (RGBA, premultiplied): the icon of OS Studio, name and the row of steps.
// art <output folder> <AdwaitaSans.ttf> <AppIcon 1024 px>
let out = CommandLine.arguments[1]
CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, .process, nil)
let icon = NSImage(contentsOfFile: CommandLine.arguments[3])!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
func context(_ w: Int, _ h: Int) -> CGContext { let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; c.interpolationQuality = .high; return c }
func write(_ c: CGContext, _ name: String) { try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name)) }
func bytes(_ c: CGContext) -> Data { Data(bytes: c.data!, count: c.width * c.height * 4) }
func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
func text(_ s: String, _ size: CGFloat, _ weight: CGFloat, _ color: CGColor) -> (CTLine, Double) {
    let d = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: "Adwaita Sans", kCTFontTraitsAttribute: [kCTFontWeightTrait: weight]] as CFDictionary)
    let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: CTFontCreateWithFontDescriptor(d, size, nil), .foregroundColor: NSColor(cgColor: color)!, .kern: -0.014 * size]))
    return (l, CTLineGetTypographicBounds(l, nil, nil, nil))
}
let names = ["System", "Geräte", "Bereit"], green = (48.0, 209.0, 88.0), blue = (10.0, 132.0, 255.0), gray = (152.0, 152.0, 157.0)
for k in [1, 2] {
    let c = context(112 * k, 112 * k); c.draw(icon, in: CGRect(x: 0, y: 0, width: 112 * k, height: 112 * k)); try! bytes(c).write(to: URL(fileURLWithPath: "\(out)/logo\(k).raw"))
    let t = context(440 * k, 90 * k); t.scaleBy(x: CGFloat(k), y: CGFloat(k))
    for (s, size, weight, y, white) in [("OSStudio Revive", 34.0, 0.4, 50.0, 0.95), ("Festplatten retten & sichern", 15.0, 0.0, 18.0, 0.58)] { let (l, w) = text(s, size, weight, color(255, 255, 255, white)); t.textPosition = CGPoint(x: 220 - w / 2, y: y); CTLineDraw(l, t) }
    try! bytes(t).write(to: URL(fileURLWithPath: "\(out)/text\(k).raw")); write(t, "text\(k).png")
    var all = Data()
    for state in 0..<3 {
        let s = context(440 * k, 30 * k); s.scaleBy(x: CGFloat(k), y: CGFloat(k))
        let widths = names.map { text($0, 11.5, 0.23, .white).1 + 44 }; var x = 220 - (widths.reduce(0, +) + 2 * 38) / 2
        for (i, name) in names.enumerated() {
            let done = i < state, (r, g, b) = done ? green : i == state ? blue : gray
            s.addPath(CGPath(roundedRect: CGRect(x: x, y: 2, width: widths[i], height: 26), cornerWidth: 13, cornerHeight: 13, transform: nil)); s.setFillColor(color(r, g, b, i <= state ? 0.18 : 0.10)); s.fillPath()
            let dot = CGRect(x: x + 12, y: 8.5, width: 13, height: 13); s.setFillColor(color(r, g, b, 1)); s.setStrokeColor(color(r, g, b, 1)); s.setLineCap(.round); s.setLineJoin(.round)
            if done { s.fillEllipse(in: dot); s.setStrokeColor(color(30, 34, 40, 1)); s.setLineWidth(1.7); s.addLines(between: [CGPoint(x: x + 15.6, y: 14.8), CGPoint(x: x + 17.8, y: 12.6), CGPoint(x: x + 21.6, y: 17.4)]); s.strokePath() }
            else { s.setLineWidth(1.6); s.strokeEllipse(in: dot.insetBy(dx: 1, dy: 1)); if i == state { s.fillEllipse(in: dot.insetBy(dx: 4, dy: 4)) } }
            let (l, _) = text(name, 11.5, 0.23, color(r, g, b, 1)); s.textPosition = CGPoint(x: x + 31, y: 11); CTLineDraw(l, s)
            x += widths[i]
            if i < 2 { s.addPath(CGPath(roundedRect: CGRect(x: x + 10, y: 14, width: 18, height: 2), cornerWidth: 1, cornerHeight: 1, transform: nil)); s.setFillColor(done ? color(48, 209, 88, 0.5) : color(152, 152, 157, 0.25)); s.fillPath(); x += 38 }
        }
        all += bytes(s); write(s, "steps\(state)-\(k).png")
    }
    try! all.write(to: URL(fileURLWithPath: "\(out)/steps\(k).raw"))
}
// for the program: the icon without the empty edge around it
let edge = CGFloat(icon.width) * 0.08, big = context(256, 256); big.draw(icon.cropping(to: CGRect(x: edge, y: edge, width: CGFloat(icon.width) - 2 * edge, height: CGFloat(icon.height) - 2 * edge))!, in: CGRect(x: 0, y: 0, width: 256, height: 256)); write(big, "logo.png")
