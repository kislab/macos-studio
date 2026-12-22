import AppKit
// Picture for the seconds in which the boot loader reads the system: only a soft glow, because it gets stretched to the screen.
let W = 1280, H = 800
var px = [UInt8](repeating: 0, count: W * H * 3), seed: UInt32 = 7
for y in 0..<H { for x in 0..<W {
    let dx = Double(x - W/2), dy = Double(y) - Double(H) * 0.44, d = max(0, 1 - (dx*dx + dy*dy).squareRoot() / 190), h = d*d*(3-2*d) * 0.16
    seed = seed &* 1664525 &+ 1013904223
    let g = h > 0 ? Double(seed >> 24) / 255 - 0.5 : 0
    for (i, c) in [(28.0, 30.0), (28, 120), (30, 255)].enumerated() { px[(y*W+x)*3+i] = UInt8((c.0 + (c.1 - c.0) * h + g).rounded()) }
} }
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: W*3, bitsPerPixel: 24)!
px.withUnsafeBufferPointer { rep.bitmapData!.update(from: $0.baseAddress!, count: px.count) }
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
