import AppKit

/// The monitoring state shown in the panel header and the menu bar item.
enum MonitorState: Equatable {
    case waitingForAccess
    case accessDenied
    case paused
    case noInput(String)
    case monitoring

    var title: String {
        switch self {
        case .waitingForAccess: return "Waiting"
        case .accessDenied: return "No access"
        case .paused: return "Paused"
        case .noInput: return "No input"
        case .monitoring: return "Active"
        }
    }

    var color: NSColor {
        switch self {
        case .monitoring: return .systemGreen
        case .paused: return .secondaryLabelColor
        case .accessDenied: return .systemRed
        case .waitingForAccess, .noInput: return .systemOrange
        }
    }
}

/// What the control panel shows. Built by the app delegate each time the panel opens or a setting changes.
struct ControlPanelContent {
    var state: MonitorState
    var devices: [InputDevice]
    /// The device the user chose, or nil for the system default.
    var preferredDevice: (uid: String, name: String)?
    /// The device the meter is reading, or nil when it is not running.
    var currentDevice: InputDevice?
    var isLidClosed: Bool
    var showDecibels: Bool
    var smoothDecibels: Bool
    var loginEnabled: Bool
    var loginMessage: String?
}

/// Values that change many times a second. The panel updates them in place, without a rebuild.
struct ControlPanelLevels {
    /// Level for the bar, refreshed quickly.
    var level: Float
    /// Level for the dB number. Averaged and refreshed slowly when Smooth dB value is on.
    var readout: Float
    var peak: Float
    var lastClipAt: Date?
}

/// What the panel asks its owner to do.
struct ControlPanelActions {
    var selectDevice: ((uid: String, name: String)?) -> Void = { _ in }
    var setMonitoring: (Bool) -> Void = { _ in }
    var setShowDecibels: (Bool) -> Void = { _ in }
    var setSmoothDecibels: (Bool) -> Void = { _ in }
    var setLoginEnabled: (Bool) -> Void = { _ in }
    var openLoginSettings: () -> Void = {}
    var openPrivacySettings: () -> Void = {}
    var openSoundSettings: () -> Void = {}
    var quit: () -> Void = {}
    var close: () -> Void = {}
}

enum PanelNotice: Equatable {
    case accessDenied
    case builtInMicrophoneOff
    case preferredDeviceMissing(String)

    var title: String {
        switch self {
        case .accessDenied: return "Microphone access is off. Open Privacy Settings\u{2026}"
        case .builtInMicrophoneOff: return "Built-in microphone is off while the lid is closed. Choose another input."
        case .preferredDeviceMissing(let name): return "\(name) is not connected. Reading the system default."
        }
    }
}

/// Flat control panel in the style of the Simple Clipboard History control panel. Changes apply immediately.
final class ControlPanelView: NSView {
    static let width: CGFloat = 390

    var actions = ControlPanelActions()
    private(set) var content: ControlPanelContent?
    private var levels = ControlPanelLevels(level: LevelMeter.floorDB, readout: LevelMeter.floorDB, peak: LevelMeter.floorDB)
    private(set) var controls: [PanelControl] = []
    private var focused: PanelControl?
    let scrollView = NSScrollView()
    private let body = PanelSectionView()
    private let footer = PanelSectionView()
    private var bodyHeight: CGFloat = 0
    private var footerHeight: CGFloat = 0
    var onPreferredSizeChange: (() -> Void)?
    var maximumHeight: CGFloat = .greatestFiniteMagnitude { didSet { layoutContents() } }
    private(set) var preferredHeight: CGFloat = 200

    // Views that change with every level update.
    private var meterView: NSImageView?
    private var levelLabel: NSTextField?
    private var peakLabel: NSTextField?
    private var lastClipLabel: NSTextField?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = body
        addSubview(scrollView)
        addSubview(footer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ content: ControlPanelContent) {
        self.content = content
        rebuild()
    }

    /// Opening starts without focus.
    func resetInteraction() {
        focused = nil
        scrollView.contentView.scroll(to: .zero)
        rebuild()
    }

    func control(named name: String) -> PanelControl? { controls.first { $0.partName == name } }

    func notices(for content: ControlPanelContent) -> [PanelNotice] {
        var notices: [PanelNotice] = []
        if content.state == .accessDenied { notices.append(.accessDenied) }
        if let preferred = content.preferredDevice, !content.devices.contains(where: { $0.uid == preferred.uid }) {
            notices.append(.preferredDeviceMissing(preferred.name))
        }
        if content.isLidClosed, content.currentDevice?.isBuiltIn == true { notices.append(.builtInMicrophoneOff) }
        return notices
    }

    // MARK: levels

    func update(_ levels: ControlPanelLevels) {
        self.levels = levels
        guard let content else { return }
        let running = content.state == .monitoring
        meterView?.image = MeterImage.make(level: running ? levels.level : LevelMeter.floorDB,
                                           peak: running ? levels.peak : LevelMeter.floorDB, text: nil)
        levelLabel?.stringValue = "Level " + Self.formatLabel(running ? levels.readout : LevelMeter.floorDB)
        peakLabel?.stringValue = "Peak " + Self.formatLabel(running ? levels.peak : LevelMeter.floorDB)
        lastClipLabel?.stringValue = levels.lastClipAt.map { Self.clipTimeFormatter.string(from: $0) } ?? "None"
    }

    static func formatDB(_ value: Float) -> String {
        value <= MeterImage.minDB ? "---" : String(format: "%.0f", value)
    }

    private static func formatLabel(_ value: Float) -> String {
        value <= MeterImage.minDB ? "---" : formatDB(value) + " dB"
    }

    private static let clipTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter
    }()

    // MARK: layout

    private func rebuild() {
        guard let content else { return }
        let focusedName = focused?.partName
        let showFocus = focused?.isFocused == true
        body.subviews.forEach { $0.removeFromSuperview() }
        footer.subviews.forEach { $0.removeFromSuperview() }
        body.separators = []
        body.sectionHeaders = []
        footer.separators = []
        controls = []
        var container = body
        let gap = InterfaceStyle.gap
        let rowInset: CGFloat = 16
        let rowHeight: CGFloat = 22
        let controlHeight: CGFloat = 24
        let width = Self.width
        let labelWidth: CGFloat = 154
        let valueX = rowInset + labelWidth
        var y: CGFloat = 0

        @discardableResult
        func text(_ string: String, x: CGFloat, width: CGFloat, height: CGFloat = rowHeight, font: NSFont = InterfaceStyle.controlFont,
                  color: NSColor = .labelColor, alignment: NSTextAlignment = .left, identifier: String? = nil) -> NSTextField {
            let label = NSTextField(labelWithString: string)
            label.font = font
            label.textColor = color
            label.alignment = alignment
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: x, y: y + max(0, (height - 17) / 2), width: max(0, width), height: 17)
            label.toolTip = string
            if let identifier {
                label.setAccessibilityIdentifier(identifier)
                label.setAccessibilityLabel(string)
            }
            container.addSubview(label)
            return label
        }
        func separator() {
            container.separators.append(NSRect(x: 0, y: y, width: width, height: 1))
            y += 1 + gap
        }
        func add(_ control: PanelControl, x: CGFloat, width controlWidth: CGFloat? = nil, height: CGFloat = controlHeight) {
            control.frame = NSRect(x: x, y: y, width: min(controlWidth ?? control.preferredWidth, width - x - gap), height: height)
            control.onFocusRequest = { [weak self] in self?.setFocus($0) }
            control.onNavigationKey = { [weak self] in self?.keyDown(with: $0) }
            container.addSubview(control)
            controls.append(control)
        }
        func section(_ title: String) {
            container.sectionHeaders.append(NSRect(x: 0, y: y, width: width, height: 20))
            text(title, x: gap, width: width - gap * 2, height: 20,
                 font: .systemFont(ofSize: 11, weight: .semibold), identifier: "section:\(title)")
            y += 22
        }
        func checkbox(_ name: String, _ title: String, _ on: Bool, _ change: @escaping (Bool) -> Void) {
            let control = PanelCheckbox(partName: name, title: title, isOn: on)
            control.onChange = change
            add(control, x: rowInset, width: width - rowInset * 2, height: rowHeight)
            y += rowHeight
        }
        func dropdown(_ name: String, _ label: String, _ titles: [String], _ selected: Int?, _ change: @escaping (Int) -> Void) {
            text(label, x: rowInset, width: labelWidth, height: controlHeight, color: .labelColor)
            let control = PanelDropdown(partName: name, label: label, titles: titles, selectedIndex: selected)
            control.onChange = change
            add(control, x: valueX, width: width - valueX - rowInset)
            y += controlHeight
        }
        @discardableResult
        func valueRow(_ label: String, _ value: String, identifier: String) -> NSTextField {
            text(label, x: rowInset, width: labelWidth, color: .labelColor)
            let field = text(value, x: valueX + 3, width: width - valueX - rowInset - 3, color: .secondaryLabelColor,
                             identifier: identifier)
            y += rowHeight
            return field
        }

        // Header: icon, title and live meter, then state, level and peak.
        let header = PanelHeaderView(frame: NSRect(x: 0, y: 0, width: width, height: 64))
        let icon = NSImageView(frame: NSRect(x: gap, y: 8, width: 24, height: 26))
        icon.image = NSImage(systemSymbolName: "mic", accessibilityDescription: "Microphone")?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        icon.contentTintColor = .labelColor
        header.addSubview(icon)
        let title = NSTextField(labelWithString: "MicLevel")
        title.font = .systemFont(ofSize: 16, weight: .bold)
        title.frame = NSRect(x: gap + 32, y: 8, width: width - (gap + 32) - 68 - gap, height: 24)
        title.setAccessibilityIdentifier("panelTitle")
        header.addSubview(title)
        let meter = NSImageView(frame: NSRect(x: width - 14 - 47, y: 9, width: 47, height: 20))
        meter.imageScaling = .scaleNone
        meter.setAccessibilityLabel("Input level meter")
        header.addSubview(meter)
        meterView = meter
        let groups = [(content.state.title, gap + 18, 68.0), ("", 107.0, 96.0), ("", 215.0, 167.0)]
        var groupLabels: [NSTextField] = []
        for (index, group) in groups.enumerated() {
            let label = NSTextField(labelWithString: group.0)
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            label.frame = NSRect(x: group.1, y: 40, width: group.2, height: 18)
            label.setAccessibilityIdentifier("headerStat:\(index)")
            header.addSubview(label)
            groupLabels.append(label)
            if index == 0 {
                let square = NSView(frame: NSRect(x: gap, y: 45, width: 10, height: 10))
                square.wantsLayer = true
                square.layer?.backgroundColor = content.state.color.cgColor
                square.setAccessibilityLabel(content.state.title)
                header.addSubview(square)
            }
            if index < 2 {
                let divider = NSView(frame: NSRect(x: index == 0 ? 100 : 207, y: 40, width: 1, height: 18))
                divider.wantsLayer = true
                divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
                header.addSubview(divider)
            }
        }
        levelLabel = groupLabels[1]
        peakLabel = groupLabels[2]
        container.addSubview(header)
        y += 66

        section("Input")
        let monitoringAllowed = content.state != .accessDenied && content.state != .waitingForAccess
        checkbox("monitor", "Monitor microphone input", content.state != .paused) { [weak self] on in
            self?.actions.setMonitoring(on)
        }
        control(named: "monitor")?.isEnabled = monitoringAllowed
        var titles = ["System default"]
        var uids: [(uid: String, name: String)?] = [nil]
        for device in content.devices {
            let off = device.isBuiltIn && content.isLidClosed ? " (off, lid closed)" : ""
            titles.append(device.name + off)
            uids.append((device.uid, device.name))
        }
        if let preferred = content.preferredDevice, !content.devices.contains(where: { $0.uid == preferred.uid }) {
            titles.append("\(preferred.name) (not connected)")
            uids.append(preferred)
        }
        let selected = content.preferredDevice.flatMap { preferred in uids.firstIndex { $0?.uid == preferred.uid } } ?? 0
        dropdown("device", "Input device", titles, selected) { [weak self] index in
            self?.actions.selectDevice(uids[index])
        }
        valueRow("Reading from", content.currentDevice?.name ?? "Nothing", identifier: "currentDevice")
        lastClipLabel = valueRow("Last clip", "None", identifier: "lastClip")

        section("Menu bar")
        checkbox("showDecibels", "Show dB value", content.showDecibels) { [weak self] on in self?.actions.setShowDecibels(on) }
        checkbox("smoothDecibels", "Smooth dB value", content.smoothDecibels) { [weak self] on in
            self?.actions.setSmoothDecibels(on)
        }

        section("General")
        checkbox("login", "Launch at login", content.loginEnabled) { [weak self] on in self?.actions.setLoginEnabled(on) }
        if let message = content.loginMessage {
            let notice = PanelButton(partName: "loginStatus", title: message, isLink: true)
            notice.toolTip = message
            notice.onPress = { [weak self] in self?.actions.openLoginSettings() }
            add(notice, x: gap, width: width - gap * 2, height: rowHeight)
            y += rowHeight
        }

        let notices = notices(for: content)
        if !notices.isEmpty {
            separator()
            for notice in notices {
                if notice == .accessDenied {
                    let button = PanelButton(partName: "notice", title: notice.title, isLink: true)
                    button.symbolName = "exclamationmark.triangle"
                    button.textColor = .systemOrange
                    button.toolTip = notice.title
                    button.onPress = { [weak self] in self?.actions.openPrivacySettings() }
                    add(button, x: gap - 3, width: width - gap * 2, height: rowHeight)
                } else {
                    // Information only: the input device dropdown is the fix, so this is not a control.
                    let symbol = NSImageView(frame: NSRect(x: gap, y: y + 5, width: 12, height: 12))
                    symbol.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                    symbol.contentTintColor = .systemOrange
                    container.addSubview(symbol)
                    text(notice.title, x: gap + 18, width: width - gap * 2 - 18, color: .systemOrange, identifier: "notice")
                }
                y += rowHeight + 2
            }
            y += gap - 2
        }

        // The action bar stays visible while the body scrolls.
        bodyHeight = y
        container = footer
        y = 0
        separator()
        let sound = PanelButton(partName: "soundSettings", title: "Sound Settings", isLink: true)
        sound.symbolName = "speaker.wave.2"
        sound.onPress = { [weak self] in self?.actions.openSoundSettings() }
        let quit = PanelButton(partName: "quit", title: "Quit", isLink: true)
        quit.symbolName = "power"
        quit.onPress = { [weak self] in self?.actions.quit() }
        let buttons = [sound, quit]
        let dividerGap: CGFloat = 10
        let totalWidth = buttons.reduce(CGFloat(0)) { $0 + $1.preferredWidth } + dividerGap * CGFloat(buttons.count * 2 - 2) + 1
        var x = (width - totalWidth) / 2
        for (index, button) in buttons.enumerated() {
            add(button, x: x, width: button.preferredWidth)
            x += button.preferredWidth
            if index < buttons.count - 1 {
                x += dividerGap
                footer.separators.append(NSRect(x: x, y: y + 3, width: 1, height: 18))
                x += 1 + dividerGap
            }
        }
        y += controlHeight + gap

        footerHeight = y
        let oldPreferredHeight = preferredHeight
        preferredHeight = bodyHeight + footerHeight
        layoutContents()
        focused = focusedName.flatMap { name in controls.first { $0.partName == name } }
        focused?.isFocused = showFocus
        if window?.isKeyWindow == true { window?.makeFirstResponder(self) }
        if preferredHeight != oldPreferredHeight { onPreferredSizeChange?() }
        update(levels)
        body.needsDisplay = true
        footer.needsDisplay = true
        needsDisplay = true
    }

    private func layoutContents() {
        let height = min(preferredHeight, maximumHeight)
        setFrameSize(NSSize(width: Self.width, height: height))
        let viewportHeight = max(0, height - footerHeight)
        scrollView.frame = NSRect(x: 0, y: 0, width: Self.width, height: viewportHeight)
        body.frame = NSRect(x: 0, y: 0, width: Self.width, height: bodyHeight)
        footer.frame = NSRect(x: 0, y: viewportHeight, width: Self.width, height: footerHeight)
        let clip = scrollView.contentView
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        InterfaceStyle.panelBackground.setFill()
        bounds.fill()
        InterfaceStyle.strokeBorder(bounds, color: .tertiaryLabelColor)
    }

    // MARK: focus and keys

    private func setFocus(_ control: PanelControl?, showFocus: Bool = true) {
        focused?.isFocused = false
        focused = control
        control?.isFocused = showFocus
        if let focused, focused.isDescendant(of: body) { focused.scrollToVisible(focused.bounds.insetBy(dx: 0, dy: -4)) }
        window?.makeFirstResponder(self)
    }

    func moveFocus(by delta: Int) {
        let available = controls.filter { $0.isEnabled }
        guard !available.isEmpty else { return }
        let current = focused.flatMap { available.firstIndex(of: $0) }
        let next = current.map { ($0 + delta + available.count) % available.count } ?? (delta > 0 ? 0 : available.count - 1)
        setFocus(available[next])
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: actions.close(); return
        case 48: moveFocus(by: event.modifierFlags.contains(.shift) ? -1 : 1); return
        default: break
        }
        if let focused, focused.handleKey(event) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, event.charactersIgnoringModifiers == "w" { actions.close(); return true }
        if flags == .command, event.charactersIgnoringModifiers == "q" { actions.quit(); return true }
        return super.performKeyEquivalent(with: event)
    }
}

final class PanelHeaderView: NSView {
    override var isFlipped: Bool { true }
}

/// Flipped body and fixed footer share the panel's flat separator treatment.
final class PanelSectionView: NSView {
    var separators: [NSRect] = []
    var sectionHeaders: [NSRect] = []
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 0)).addClip()
        defer { NSGraphicsContext.restoreGraphicsState() }
        InterfaceStyle.sectionBackground.setFill()
        sectionHeaders.forEach { $0.fill() }
        NSColor.separatorColor.setFill()
        for header in sectionHeaders {
            NSRect(x: header.minX, y: header.minY, width: header.width, height: 1).fill()
            NSRect(x: header.minX, y: header.maxY - 1, width: header.width, height: 1).fill()
        }
        separators.forEach { $0.fill() }
    }
}
