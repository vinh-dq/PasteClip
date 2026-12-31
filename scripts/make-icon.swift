// Draws the app icon (one wire bent into a paper clip that is also a P, on off-white) and writes
// Resources/AppIcon.icns and docs/icon.png. The menu bar has the same wire (MenuBarIcon.swift).
// Run from the project root: swift scripts/make-icon.swift [preview.png]
import AppKit

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The macOS icon shape: a superellipse, smoother at the corners than a rounded rectangle. On macOS's
/// grid it is 824 of 1024, centred.
let tile: CGPath = {
    let path = CGMutablePath(), centre: CGFloat = 512, radius: CGFloat = 412, n: CGFloat = 5
    for i in 0..<720 {
        let t = CGFloat(i) / 720 * 2 * .pi, c = cos(t), s = sin(t)
        let point = CGPoint(x: centre + radius * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n),
                            y: centre + radius * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n))
        i == 0 ? path.move(to: point) : path.addLine(to: point)
    }
    path.closeSubpath()
    return path
}()

/// Up the stem, over the top, round the bowl and back up inside it.
let wire: CGPath = {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 362, y: 252))
    path.addArc(center: CGPoint(x: 512, y: 622), radius: 150, startAngle: .pi, endAngle: 0, clockwise: true)
    path.addArc(center: CGPoint(x: 587, y: 504), radius: 75, startAngle: 0, endAngle: .pi, clockwise: true)
    path.addLine(to: CGPoint(x: 512, y: 610))
    return path
}()

func icon(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    // A thin, soft edge of shadow below.
    for (drop, alpha) in [(6.0, 0.10), (12.0, 0.05)] {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: -drop)
        ctx.addPath(tile)
        ctx.setFillColor(rgb(0x000000, alpha))
        ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let paper = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0xFFFFFF), rgb(0xF1EFEA)] as CFArray, locations: nil)!
    ctx.drawLinearGradient(paper, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    ctx.restoreGState()
    ctx.addPath(tile)
    ctx.setLineWidth(3)
    ctx.setStrokeColor(rgb(0x000000, 0.16))
    ctx.strokePath()

    ctx.addPath(wire)
    // Thicker where it would come to a pixel or two.
    ctx.setLineWidth(size <= 32 ? 80 : 66)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(rgb(0x2B2C30))
    ctx.strokePath()
    return rep.representation(using: .png, properties: [:])!
}

if CommandLine.arguments.count > 1 {
    try icon(size: 1024).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    print("Wrote \(CommandLine.arguments[1])")
    exit(0)
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try icon(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try icon(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try icon(size: 256).write(to: URL(fileURLWithPath: "docs/icon.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns and docs/icon.png" : "iconutil failed")
