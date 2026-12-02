// Generates Resources/AppIcon.icns: a dark rounded square with a segmented
// level meter in the same green/yellow/red colors as the menu bar meter.
// Usage: swift scripts/make-icon.swift
import AppKit

let columns = 6
let rows = 8
// Lit segments per column (bottom-up), shaped like a level display.
let litCounts = [3, 5, 7, 8, 6, 4]

func segmentColor(row: Int) -> NSColor {
    if row >= rows - 1 { return NSColor(srgbRed: 1.00, green: 0.27, blue: 0.23, alpha: 1) }
    if row >= rows - 3 { return NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1) }
    return NSColor(srgbRed: 0.20, green: 0.84, blue: 0.29, alpha: 1)
}

func drawIcon(in canvas: CGFloat) {
    let scale = canvas / 1024

    // Body: standard macOS icon grid, 824pt square inset 100pt, with a soft shadow.
    let body = NSRect(x: 100 * scale, y: 100 * scale, width: 824 * scale, height: 824 * scale)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 185 * scale, yRadius: 185 * scale)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -10 * scale)
    shadow.shadowBlurRadius = 24 * scale
    shadow.set()
    NSColor.black.setFill()
    bodyPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    let background = NSGradient(
        starting: NSColor(srgbRed: 0.19, green: 0.21, blue: 0.25, alpha: 1),
        ending: NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1)
    )!
    background.draw(in: bodyPath, angle: -90)

    // Meter grid.
    let gridInset: CGFloat = 200 * scale
    let grid = body.insetBy(dx: gridInset - 100 * scale, dy: gridInset - 100 * scale)
    let columnGap = 28 * scale
    let rowGap = 22 * scale
    let segmentWidth = (grid.width - columnGap * CGFloat(columns - 1)) / CGFloat(columns)
    let segmentHeight = (grid.height - rowGap * CGFloat(rows - 1)) / CGFloat(rows)
    let radius = min(segmentWidth, segmentHeight) * 0.22

    for column in 0..<columns {
        for row in 0..<rows {
            let rect = NSRect(
                x: grid.minX + CGFloat(column) * (segmentWidth + columnGap),
                y: grid.minY + CGFloat(row) * (segmentHeight + rowGap),
                width: segmentWidth,
                height: segmentHeight
            )
            let lit = row < litCounts[column]
            let color = lit ? segmentColor(row: row) : NSColor.white.withAlphaComponent(0.08)
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
    }
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawIcon(in: CGFloat(pixels))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let output = root.appendingPathComponent("Resources/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }
try png(pixels: 1024).write(to: root.appendingPathComponent("Resources/AppIcon.png"))
print("Wrote \(output.path)")
