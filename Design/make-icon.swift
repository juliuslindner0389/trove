// Cuts the logo into the rounded shape macOS icons use. Run: swift Design/make-icon.swift
import AppKit
let logo = NSImage(contentsOfFile: "Design/logo.webp")!
let folder = "App/Assets.xcassets/AppIcon.appiconset"
var entries: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale, unit = CGFloat(pixels) / 1024
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current!.imageInterpolation = .high
        let body = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
        let shape = NSBezierPath(roundedRect: body, xRadius: 185 * unit, yRadius: 185 * unit)
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = 20 * unit
        shadow.shadowOffset = NSSize(width: 0, height: -10 * unit)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        shape.addClip()
        // Trim some of the empty border so the folder stays readable at small sizes.
        let trim = logo.size.width * 0.07
        logo.draw(in: body, from: NSRect(origin: .zero, size: logo.size).insetBy(dx: trim, dy: trim), operation: .sourceOver, fraction: 1)
        let name = "icon-\(points)@\(scale)x.png"
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
        entries.append("{\"idiom\":\"mac\",\"size\":\"\(points)x\(points)\",\"scale\":\"\(scale)x\",\"filename\":\"\(name)\"}")
    }
}
try! "{\"images\":[\(entries.joined(separator: ","))],\"info\":{\"author\":\"xcode\",\"version\":1}}".write(toFile: "\(folder)/Contents.json", atomically: true, encoding: .utf8)
