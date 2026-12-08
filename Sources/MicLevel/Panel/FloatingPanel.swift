import AppKit

// Copied from Simple Clipboard History (~/Projects/simple-clipboard). Keep the two in sync.

/// A borderless panel that does not activate the app, so the user's app stays in front.
final class FloatingPanel: NSPanel {
    init(contentView: NSView, size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        self.contentView = contentView
        isFloatingPanel = true
        level = .modalPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Sizes the control panel and places it under the menu bar item.
final class ControlPanelWindowController {
    let panel: FloatingPanel
    private let view: ControlPanelView
    private let placement: () -> (anchor: NSRect?, visibleFrame: NSRect)

    init(view: ControlPanelView, placement: @escaping () -> (anchor: NSRect?, visibleFrame: NSRect)) {
        self.view = view
        self.placement = placement
        panel = FloatingPanel(contentView: view, size: view.frame.size)
        view.onPreferredSizeChange = { [weak self] in self?.resizeToFit() }
    }

    func prepareToOpen(_ content: ControlPanelContent) {
        view.resetInteraction()
        show(content)
    }

    func show(_ content: ControlPanelContent) {
        view.show(content)
        resizeToFit()
    }

    func resizeToFit() {
        let (anchor, visible) = placement()
        let top = floor(min(anchor.map { $0.minY - 4 } ?? visible.maxY - 4, visible.maxY - 4))
        let bottom = ceil(visible.minY + 4)
        view.maximumHeight = max(1, top - bottom)
        let size = view.frame.size
        let x = min(max(visible.minX + 4, anchor?.minX ?? visible.midX - size.width / 2),
                    visible.maxX - size.width - 4)
        panel.setFrame(NSRect(x: floor(x), y: top - size.height, width: size.width, height: size.height), display: true)
    }
}
