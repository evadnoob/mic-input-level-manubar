// Generates the README header images: the menu bar meter drawn large, in a light and a dark version.
// Writes docs/images/meter-light.png and docs/images/meter-dark.png.
// The geometry and colors copy Sources/MicLevel/MeterImage.swift; keep the two in sync.
// Usage: swift scripts/make-readme-meter.swift
import AppKit

let segments = 12
let minDB: Float = -60
let segmentWidth: CGFloat = 3
let gap: CGFloat = 1
let height: CGFloat = 20
let barInset: CGFloat = 2
let textSpacing: CGFloat = 4
let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
let meterWidth = CGFloat(segments) * (segmentWidth + gap) - gap
let textWidth = ["-60", "---", "-00"].map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
let width = meterWidth + textSpacing + textWidth

// A level that lights green and yellow segments, with the peak marker in the red segment.
let level: Float = -14
let peak: Float = -4
let text = "-14"
let scale: CGFloat = 8
let padding: CGFloat = 2

func segmentIndex(for db: Float) -> Int {
    let fraction = (db - minDB) / -minDB
    return min(max(Int((fraction * Float(segments)).rounded(.up)), 0), segments)
}

// System colors as macOS draws them in the menu bar.
func segmentColor(_ index: Int, dark: Bool) -> NSColor {
    let upperDB = minDB + Float(index + 1) / Float(segments) * -minDB
    if upperDB > -6 { return dark ? NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1) : NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1) }
    if upperDB > -18 { return dark ? NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1) : NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1) }
    return dark ? NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1) : NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)
}

func render(dark: Bool, to path: String) throws {
    let size = NSSize(width: (width + padding * 2) * scale, height: (height + padding * 2) * scale)
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = NSAffineTransform()
    transform.scale(by: scale)
    transform.translateX(by: padding, yBy: padding)
    transform.concat()

    let textColor: NSColor = dark ? .white : .black
    let unlit = textColor.withAlphaComponent(0.25)
    let litCount = segmentIndex(for: level)
    let peakIndex = segmentIndex(for: peak) - 1
    for index in 0..<segments {
        let rect = NSRect(x: CGFloat(index) * (segmentWidth + gap), y: barInset, width: segmentWidth, height: height - barInset * 2)
        let isLit = index < litCount || index == peakIndex
        (isLit ? segmentColor(index, dark: dark) : unlit).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
    }
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
    let textSize = (text as NSString).size(withAttributes: attributes)
    (text as NSString).draw(at: NSPoint(x: width - textSize.width, y: (height - textSize.height) / 2), withAttributes: attributes)

    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    print("Wrote \(path) (\(Int(size.width))x\(Int(size.height)))")
}

try FileManager.default.createDirectory(atPath: "docs/images", withIntermediateDirectories: true)
try render(dark: false, to: "docs/images/meter-light.png")
try render(dark: true, to: "docs/images/meter-dark.png")
