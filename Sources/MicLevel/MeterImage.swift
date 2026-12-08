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

    /// A state shown in place of the meter, such as missing microphone access.
    struct Status {
        let symbol: String
        let label: String
        let color: NSColor
    }

    /// Every status label, used to size the image so all states have the same width.
    static let statusLabels = ["No access", "Allow mic", "Paused", "No input", "Mic off"]
    private static let statusFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let symbolSize: CGFloat = 14

    private static let statusLabelWidth: CGFloat = statusLabels
        .map { ceil(($0 as NSString).size(withAttributes: [.font: statusFont]).width) }
        .max() ?? 0

    /// Image width, which depends only on whether the dB text is shown.
    /// Status images use the same width, so the item never changes size between states.
    static func width(showsText: Bool) -> CGFloat {
        guard showsText else { return meterWidth }
        let meterWithText = meterWidth + textSpacing + textWidth
        let statusWithLabel = symbolSize + textSpacing + statusLabelWidth
        return max(meterWithText, statusWithLabel)
    }

    /// Draws a status symbol and, if `showsText` is true, its label.
    static func make(status: Status, showsText: Bool) -> NSImage {
        let width = width(showsText: showsText)
        let configuration = NSImage.SymbolConfiguration(pointSize: symbolSize - 1, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [status.color]))
        let symbol = NSImage(systemSymbolName: status.symbol, accessibilityDescription: status.label)?
            .withSymbolConfiguration(configuration)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            if let symbol {
                let size = symbol.size
                // Without a label, center the symbol in the meter's space.
                let x = showsText ? 0 : (width - size.width) / 2
                symbol.draw(in: NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height))
            }
            if showsText {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: statusFont,
                    .foregroundColor: status.color,
                ]
                let size = (status.label as NSString).size(withAttributes: attributes)
                let origin = NSPoint(x: symbolSize + textSpacing, y: (height - size.height) / 2)
                (status.label as NSString).draw(at: origin, withAttributes: attributes)
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = status.label
        return image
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
