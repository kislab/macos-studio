import AppKit
// Picture for the seconds in which the boot loader reads the system: logo and glow, like the first frame of the animation.
// The boot loader stretches it to the screen; the shape lies between 16:9 and 16:10, so the logo stays round on both.
let H = 800, W = 1350, k = 0.9
let logo = NSImage(contentsOfFile: CommandLine.arguments[2])!
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: W * 4, bitsPerPixel: 32)!
var seed: UInt32 = 7
let cx = Double(W) / 2, cy = Double(H) * 0.448
for y in 0..<H { for x in 0..<W {
    let dx = Double(x) - cx, dy = Double(y) - cy, d = max(0, 1 - (dx*dx + dy*dy).squareRoot() / (190 * k)), h = d*d*(3-2*d) * 0.16
    seed = seed &* 1664525 &+ 1013904223
    let g = h > 0 ? Double(seed >> 24) / 255 - 0.5 : 0, p = rep.bitmapData! + (y * W + x) * 4
    for (i, c) in [30.0, 120, 255].enumerated() { p[i] = UInt8((50 + (c - 50) * h + g).rounded()) }
    p[3] = 255
} }
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep); NSGraphicsContext.current!.imageInterpolation = .high
let s = 112 * k; logo.draw(in: NSRect(x: cx - s/2, y: Double(H) - cy - s/2, width: s, height: s))
// GRUB reads plain RGB without transparency
let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: W * 3, bitsPerPixel: 24)!
for i in 0..<(W * H) { for c in 0..<3 { out.bitmapData![i * 3 + c] = rep.bitmapData![i * 4 + c] } }
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
