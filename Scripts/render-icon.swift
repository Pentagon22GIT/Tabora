// Run from the project root with swift Scripts/render-icon.swift, then
// iconutil -c icns build/Tabora.iconset -o Sources/Tabora/Resources/Tabora.icns
import AppKit

let folder = URL(fileURLWithPath: "build/Tabora.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        let unit = CGFloat(px) / 1024
        context.cgContext.scaleBy(x: unit, y: unit)
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                                xRadius: 185, yRadius: 185)
        NSGraphicsContext.saveGraphicsState()
        context.cgContext.setShadow(offset: CGSize(width: 0, height: -12 * unit), blur: 22 * unit,
                                    color: NSColor.black.withAlphaComponent(0.24).cgColor)
        NSColor.white.setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: .white, ending: NSColor(srgbRed: 0.94, green: 0.96, blue: 1, alpha: 1))!
            .draw(in: tile, angle: -90)
        // Two equal panes, with one shared divider. Snap the outside edges at small sizes.
        let line: CGFloat = px <= 32 ? 64 : 48
        let split = NSBezierPath(roundedRect: NSRect(x: 224 + line/2, y: 288 + line/2,
            width: 576 - line, height: 448 - line), xRadius: 58, yRadius: 58)
        split.move(to: NSPoint(x: 512, y: 304))
        split.line(to: NSPoint(x: 512, y: 720))
        split.lineWidth = line
        NSColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1).setStroke()
        split.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
