import AppKit

// Copied from Simple Clipboard History (~/Projects/simple-clipboard). Keep the two in sync.

/// Shared typography and geometry for the control panel.
enum InterfaceStyle {
    static let font = NSFont.systemFont(ofSize: 13, weight: .regular)
    static let smallFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let controlFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    static var panelBackground: NSColor { .windowBackgroundColor }
    static var sectionBackground: NSColor { .quaternaryLabelColor }
    static var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }
    static var rowHeight: CGFloat { lineHeight + 4 }
    static let gap: CGFloat = 8

    static func width(of text: String, font: NSFont = InterfaceStyle.font) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Draws one line of text, centered vertically in the rect and cut with an ellipsis at its end.
    static func draw(_ text: String, in rect: NSRect, font: NSFont = InterfaceStyle.font, color: NSColor = .labelColor,
                     alignment: NSTextAlignment = .left) {
        guard rect.width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let height = ceil(font.ascender - font.descender)
        let target = NSRect(x: rect.minX, y: rect.minY + floor((rect.height - height) / 2), width: rect.width, height: height)
        (text as NSString).draw(with: target, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    static func drawSymbol(_ name: String, in rect: NSRect, color: NSColor = .labelColor) {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        let tinted = NSImage(size: rect.size, flipped: false) { bounds in
            symbol.draw(in: bounds)
            color.setFill()
            bounds.fill(using: .sourceIn)
            return true
        }
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func selectionFill(_ rect: NSRect) {
        NSColor.selectedContentBackgroundColor.setFill()
        rect.fill()
    }

    static func strokeFocus(_ rect: NSRect) {
        NSColor.secondaryLabelColor.setStroke()
        let path = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        path.lineWidth = 2
        path.stroke()
    }

    static func strokeBorder(_ rect: NSRect, color: NSColor = .separatorColor) {
        color.setStroke()
        NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}
