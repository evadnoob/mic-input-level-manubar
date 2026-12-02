import AppKit

/// Draws a horizontal segmented level meter for the status bar.
enum MeterImage {
    static let minDB: Float = -60
    static let segments = 12
    private static let segmentWidth: CGFloat = 3
    private static let gap: CGFloat = 1
    private static let height: CGFloat = 20
    private static let barInset: CGFloat = 2
    private static let textSpacing: CGFloat = 4
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let meterWidth = CGFloat(segments) * (segmentWidth + gap) - gap

    /// Fixed width of the dB text slot, sized for the widest possible text.
    private static let textWidth: CGFloat = ["-60", "---", "-00"]
        .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
        .max() ?? 0

    /// Image width, which depends only on whether the dB text is shown.
    static func width(showsText: Bool) -> CGFloat {
        showsText ? meterWidth + textSpacing + textWidth : meterWidth
    }

    /// Draws the meter and, if `text` is not nil, the text right-aligned in a fixed slot.
    static func make(level: Float, peak: Float, text: String?) -> NSImage {
        let width = width(showsText: text != nil)
        let litCount = segmentIndex(for: level)
        let peakIndex = segmentIndex(for: peak) - 1

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            if let text {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                ]
                let size = (text as NSString).size(withAttributes: attributes)
                let origin = NSPoint(x: width - size.width, y: (height - size.height) / 2)
                (text as NSString).draw(at: origin, withAttributes: attributes)
            }
            for index in 0..<segments {
                let rect = NSRect(
                    x: CGFloat(index) * (segmentWidth + gap),
                    y: barInset,
                    width: segmentWidth,
                    height: height - barInset * 2
                )
                let isLit = index < litCount || index == peakIndex
                let color = isLit ? color(forSegment: index) : NSColor.tertiaryLabelColor
                color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = String(format: "Microphone level %.0f dB", level)
        return image
    }

    /// Number of segments lit for a level in dBFS (0...segments).
    private static func segmentIndex(for db: Float) -> Int {
        let fraction = (db - minDB) / -minDB
        let index = Int((fraction * Float(segments)).rounded(.up))
        return min(max(index, 0), segments)
    }

    /// Upper bound of each segment: -55, -50, ... 0 dBFS.
    private static func color(forSegment index: Int) -> NSColor {
        let upperDB = minDB + Float(index + 1) / Float(segments) * -minDB
        if upperDB > -6 { return .systemRed }
        if upperDB > -18 { return .systemYellow }
        return .systemGreen
    }
}
