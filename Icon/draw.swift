import AppKit

// Draws AppIcon.icns and icon.png (for the README). Only needed after changing the icon:
//   cd Icon && swift draw.swift
func gray(_ w: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: w, green: w, blue: w * 1.02, alpha: a) }

/// The dock with the notch cut out of its top edge.
func dock(_ r: NSRect, corner: CGFloat, notch: NSSize) -> NSBezierPath {
    let p = CGMutablePath(), left = r.midX - notch.width / 2, right = r.midX + notch.width / 2, floor = r.minY + notch.height, inner: CGFloat = 50, lip: CGFloat = 26
    func turn(_ x: CGFloat, _ y: CGFloat, _ toX: CGFloat, _ toY: CGFloat, _ radius: CGFloat) { p.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: toX, y: toY), radius: radius) }
    p.move(to: CGPoint(x: r.minX + corner, y: r.minY))
    turn(left, r.minY, left, floor, lip); turn(left, floor, right, floor, inner)
    turn(right, floor, right, r.minY, inner); turn(right, r.minY, r.maxX, r.minY, lip)
    turn(r.maxX, r.minY, r.maxX, r.maxY, corner); turn(r.maxX, r.maxY, r.minX, r.maxY, corner)
    turn(r.minX, r.maxY, r.minX, r.minY, corner); turn(r.minX, r.minY, r.maxX, r.minY, corner)
    p.closeSubpath()
    return NSBezierPath(cgPath: p)
}

func draw(small: Bool) { // On a 1024 square, y down. Small sizes get a heavier shape without fine details.
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowBlurRadius = 28; shadow.shadowOffset = NSSize(width: 0, height: -12); shadow.shadowColor = .black.withAlphaComponent(0.35); shadow.set()
    gray(0.1).setFill(); body.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [gray(0.23), gray(0.045)])!.draw(in: body, angle: 90)

    let rim = NSBezierPath(roundedRect: NSRect(x: 106, y: 106, width: 812, height: 812), xRadius: 180, yRadius: 180)
    rim.append(body); rim.windingRule = .evenOdd
    NSGradient(colors: [gray(1, 0.42), gray(1, 0.07)])!.draw(in: rim, angle: 90)

    let shape = small ? dock(NSRect(x: 176, y: 306, width: 672, height: 280), corner: 90, notch: NSSize(width: 232, height: 136))
                      : dock(NSRect(x: 190, y: 330, width: 644, height: 260), corner: 84, notch: NSSize(width: 220, height: 132))
    NSGradient(colors: [gray(1), gray(0.81)])!.draw(in: shape, angle: 90)
    let d: CGFloat = small ? 64 : 46, gap: CGFloat = small ? 104 : 78, y: CGFloat = small ? 694 : 680
    gray(1).setFill()
    for i in -1...1 { NSBezierPath(ovalIn: NSRect(x: 512 + CGFloat(i) * gap - d / 2, y: y - d / 2, width: d, height: d)).fill() }
}

func png(_ size: Int) -> Data {
    let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: b)!.cgContext, scale = CGFloat(size) / 1024
    c.translateBy(x: 0, y: CGFloat(size)); c.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
    draw(small: size <= 32)
    return b.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    try! png(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
    try! png(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
try! png(256).write(to: URL(fileURLWithPath: "icon.png"))
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", set.path, "-o", "AppIcon.icns"]
try! p.run(); p.waitUntilExit()
try! FileManager.default.removeItem(at: set)
