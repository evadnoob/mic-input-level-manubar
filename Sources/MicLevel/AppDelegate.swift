import AppKit
import AVFoundation
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private enum DefaultsKey {
        static let showDecibels = "showDecibels"
        static let smoothDecibels = "smoothDecibels"
        static let preferredDeviceUID = "preferredDeviceUID"
        static let preferredDeviceName = "preferredDeviceName"
    }

    private static let refreshInterval: TimeInterval = 1.0 / 20.0
    private static let horizontalPadding: CGFloat = 6
    private static let levelDecayPerSecond: Float = 30
    private static let peakHoldSeconds: TimeInterval = 1.5
    /// How often the dB number changes. The bar keeps the fast refresh; the number averages over this window
    /// so it stays readable.
    private static let readoutInterval: TimeInterval = 0.5
    private static let peakDecayPerSecond: Float = 20
    private static let clipThresholdDB: Float = -0.1
    /// If no audio arrives for this long while monitoring, the meter restarts.
    private static let silenceRestartSeconds: TimeInterval = 3

    private var statusItem: NSStatusItem!
    private let meter = LevelMeter()
    private var refreshTimer: Timer?

    // Maximum values received since the last refresh tick.
    private var pendingRMS: Float = LevelMeter.floorDB
    private var pendingPeak: Float = LevelMeter.floorDB
    private var lastAudioAt = Date()

    // Displayed values with meter ballistics applied.
    private var displayLevel: Float = LevelMeter.floorDB
    private var peakHold: Float = LevelMeter.floorDB
    private var peakHoldSetAt = Date.distantPast
    private var lastClipAt: Date?
    /// The dB number: average power over the last readout window, in dB.
    private var readoutLevel: Float = LevelMeter.floorDB
    private var readoutPowerSum: Float = 0
    private var readoutTicks = 0
    private var readoutStartedAt = Date()

    private enum Access {
        case waiting   // not asked yet, or the prompt is open
        case denied    // denied or restricted
        case granted
    }

    private static let accessCheckInterval: TimeInterval = 2

    private var access: Access = .waiting
    private var accessTimer: Timer?
    private var isPaused = false
    private var startError: String?
    private var loginMessage: String?
    /// Polled with the access check, because reading it on every refresh tick is too slow.
    private var isLidClosed = AudioDevices.isLidClosed

    private var showDecibels: Bool {
        get { UserDefaults.standard.object(forKey: DefaultsKey.showDecibels) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.showDecibels) }
    }

    /// When on, the dB number is averaged over readoutInterval. When off, it follows the bar.
    private var smoothDecibels: Bool {
        get { UserDefaults.standard.object(forKey: DefaultsKey.smoothDecibels) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.smoothDecibels) }
    }

    private var preferredDevice: (uid: String, name: String)? {
        get {
            let defaults = UserDefaults.standard
            guard let uid = defaults.string(forKey: DefaultsKey.preferredDeviceUID) else { return nil }
            return (uid, defaults.string(forKey: DefaultsKey.preferredDeviceName) ?? uid)
        }
        set {
            UserDefaults.standard.set(newValue?.uid, forKey: DefaultsKey.preferredDeviceUID)
            UserDefaults.standard.set(newValue?.name, forKey: DefaultsKey.preferredDeviceName)
        }
    }

    // MARK: - Panel

    private let panelView = ControlPanelView()
    private lazy var panelController: ControlPanelWindowController = {
        let controller = ControlPanelWindowController(view: panelView) { [weak self] in
            let window = self?.statusItem.button?.window
            return (window?.frame, (window?.screen ?? NSScreen.main)?.visibleFrame
                    ?? NSRect(x: 0, y: 0, width: 800, height: 600))
        }
        controller.panel.delegate = self
        return controller
    }()
    private var panel: FloatingPanel { panelController.panel }
    /// When the panel last closed because it lost the keyboard. A click on the menu bar item closes the panel
    /// that way just before the click's action arrives; the action must not reopen it.
    private var closedByResignAt = Date.distantPast
    /// The state the open panel shows, so a tick can rebuild the panel when the state changes.
    private var panelState: MonitorState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // A fixed name and accessibility identifier give the item the same identity on every launch and build.
        // Without them, macOS names it "Item-N" and AppKit sets a placeholder identifier that changes each launch,
        // so menu bar managers such as Thaw can treat MicLevel as a new item and move it to a hidden section.
        statusItem.autosaveName = "MicLevel"
        statusItem.button?.setAccessibilityIdentifier("MicLevel")
        // The label names the item and never changes; the live level and status go in the accessibility value.
        statusItem.button?.setAccessibilityLabel("MicLevel")
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.title = ""
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        panelView.actions = makeActions()

        meter.preferredDeviceUID = preferredDevice?.uid
        meter.onLevels = { [weak self] rms, peak in
            guard let self else { return }
            pendingRMS = max(pendingRMS, rms)
            pendingPeak = max(pendingPeak, peak)
            lastAudioAt = Date()
        }
        meter.onConfigurationChange = { [weak self] error in
            guard let self else { return }
            startError = error?.localizedDescription
            lastAudioAt = Date()
            // The first start may have failed, so the refresh timer may not be running yet.
            if error == nil, refreshTimer == nil {
                startRefreshTimer()
            }
            render()
            refreshPanel()
        }
        meter.onDevicesChange = { [weak self] in self?.refreshPanel() }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.meter.isRunning else { return }
            self.lastAudioAt = Date()
            self.meter.restart(reason: "wake from sleep")
        }

        render()
        requestPermissionAndStart()
        startAccessTimer()

        // For screenshots: `open build/MicLevel.app --args --show-panel`. The panel stays open until Esc.
        if keepsPanelOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.togglePanel() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        meter.stop()
    }

    @objc private func togglePanel() {
        if panel.isVisible { closePanel(); return }
        if Date().timeIntervalSince(closedByResignAt) < 0.3 { return }
        panelController.prepareToOpen(panelContent())
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panelView)
        // A click outside MicLevel does not always take the keyboard from the panel (for example, a click on an
        // empty part of the menu bar), so close on any click in another app too.
        if !keepsPanelOpen, outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                guard let self, self.panel.isVisible else { return }
                self.closedByResignAt = Date()
                self.closePanel()
            }
        }
    }

    private var outsideClickMonitor: Any?

    private func closePanel() {
        panel.orderOut(nil)
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    private let keepsPanelOpen = CommandLine.arguments.contains("--show-panel")

    func windowDidResignKey(_ notification: Notification) {
        guard panel.isVisible, !keepsPanelOpen else { return }
        closedByResignAt = Date()
        closePanel()
    }

    private func refreshPanel() {
        guard panel.isVisible else { return }
        panelController.show(panelContent())
    }

    private func panelContent() -> ControlPanelContent {
        panelState = monitorState
        return ControlPanelContent(
            state: monitorState,
            devices: AudioDevices.inputDevices(),
            preferredDevice: preferredDevice,
            currentDevice: meter.isRunning ? meter.currentDevice : nil,
            isLidClosed: isLidClosed,
            showDecibels: showDecibels,
            smoothDecibels: smoothDecibels,
            loginEnabled: SMAppService.mainApp.status == .enabled,
            loginMessage: loginMessage
        )
    }

    private func makeActions() -> ControlPanelActions {
        var actions = ControlPanelActions()
        actions.selectDevice = { [weak self] device in
            guard let self else { return }
            preferredDevice = device
            meter.preferredDeviceUID = device?.uid
            render()
            refreshPanel()
        }
        actions.setMonitoring = { [weak self] on in
            guard let self else { return }
            if on {
                startMonitoring()
            } else {
                isPaused = true
                stopMonitoring()
            }
            refreshPanel()
        }
        actions.setShowDecibels = { [weak self] on in
            self?.showDecibels = on
            self?.render()
            self?.refreshPanel()
        }
        actions.setSmoothDecibels = { [weak self] on in
            self?.smoothDecibels = on
            self?.resetReadout(keepingLevel: true)
            self?.render()
            self?.refreshPanel()
        }
        actions.setLoginEnabled = { [weak self] on in self?.setLaunchAtLogin(on) }
        actions.openLoginSettings = { Self.openSettings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension") }
        actions.openPrivacySettings = { [weak self] in
            self?.closePanel()
            Self.openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        }
        actions.openSoundSettings = { [weak self] in
            self?.closePanel()
            Self.openSettings("x-apple.systempreferences:com.apple.Sound-Settings.extension")
        }
        actions.quit = { NSApplication.shared.terminate(nil) }
        actions.close = { [weak self] in self?.closePanel() }
        return actions
    }

    // MARK: - Permission and lifecycle

    private func requestPermissionAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startMonitoring()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.startMonitoring()
                    } else {
                        self?.markPermissionDenied()
                    }
                }
            }
        default:
            markPermissionDenied()
        }
    }

    private func markPermissionDenied() {
        access = .denied
        if meter.isRunning {
            stopMonitoring()
        }
        render()
        refreshPanel()
    }

    private func startMonitoring() {
        access = .granted
        isPaused = false
        lastAudioAt = Date()
        do {
            try meter.start()
            startError = nil
            startRefreshTimer()
        } catch {
            startError = error.localizedDescription
        }
        render()
        refreshPanel()
    }

    /// Polls the microphone authorization so the app notices when access is
    /// granted or removed in System Settings while it is running.
    private func startAccessTimer() {
        let timer = Timer(timeInterval: Self.accessCheckInterval, repeats: true) { [weak self] _ in
            self?.checkAccess()
        }
        RunLoop.main.add(timer, forMode: .common)
        accessTimer = timer
    }

    private func checkAccess() {
        let lidClosed = AudioDevices.isLidClosed
        if lidClosed != isLidClosed {
            isLidClosed = lidClosed
            render()
            refreshPanel()
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            if access != .granted, !isPaused {
                startMonitoring()
            }
        case .denied, .restricted:
            if access != .denied {
                markPermissionDenied()
            }
        case .notDetermined:
            break
        @unknown default:
            break
        }
    }

    private func stopMonitoring() {
        meter.stop()
        refreshTimer?.invalidate()
        refreshTimer = nil
        pendingRMS = LevelMeter.floorDB
        pendingPeak = LevelMeter.floorDB
        displayLevel = LevelMeter.floorDB
        peakHold = LevelMeter.floorDB
        resetReadout()
        render()
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // Common mode keeps the meter moving while the panel's dropdowns are open.
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginMessage = SMAppService.mainApp.status == .requiresApproval
                ? "Approve MicLevel in Login Items settings\u{2026}" : nil
        } catch {
            loginMessage = "Could not change: \(error.localizedDescription)"
        }
        refreshPanel()
    }

    private static func openSettings(_ address: String) {
        if let url = URL(string: address) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Rendering

    private func tick() {
        let dt = Float(Self.refreshInterval)
        let now = Date()

        if meter.isRunning, now.timeIntervalSince(lastAudioAt) > Self.silenceRestartSeconds {
            lastAudioAt = now
            meter.restart(reason: "no audio for \(Int(Self.silenceRestartSeconds)) seconds")
        }

        displayLevel = max(pendingRMS, displayLevel - Self.levelDecayPerSecond * dt)

        if pendingPeak >= peakHold {
            peakHold = pendingPeak
            peakHoldSetAt = now
        } else if now.timeIntervalSince(peakHoldSetAt) > Self.peakHoldSeconds {
            peakHold = max(pendingPeak, peakHold - Self.peakDecayPerSecond * dt)
        }

        if pendingPeak >= Self.clipThresholdDB {
            lastClipAt = now
        }

        // Average in power, not in dB, so the number matches how loud the window was.
        readoutPowerSum += powf(10, pendingRMS / 10)
        readoutTicks += 1
        if !smoothDecibels {
            readoutLevel = displayLevel
            readoutPowerSum = 0
            readoutTicks = 0
        } else if now.timeIntervalSince(readoutStartedAt) >= Self.readoutInterval {
            readoutLevel = max(LevelMeter.floorDB, 10 * log10f(readoutPowerSum / Float(readoutTicks)))
            readoutPowerSum = 0
            readoutTicks = 0
            readoutStartedAt = now
        }

        pendingRMS = LevelMeter.floorDB
        pendingPeak = LevelMeter.floorDB

        render()
        if panel.isVisible {
            if panelState != monitorState { refreshPanel() }
            panelView.update(ControlPanelLevels(level: displayLevel, readout: readoutLevel, peak: peakHold,
                                                lastClipAt: lastClipAt))
        }
    }

    /// Starts a new averaging window. Keeping the level avoids a blank number when only the setting changes.
    private func resetReadout(keepingLevel: Bool = false) {
        if !keepingLevel { readoutLevel = LevelMeter.floorDB }
        readoutPowerSum = 0
        readoutTicks = 0
        readoutStartedAt = Date()
    }

    private var monitorState: MonitorState {
        switch access {
        case .waiting: return .waitingForAccess
        case .denied: return .accessDenied
        case .granted:
            if isPaused { return .paused }
            if !meter.isRunning { return .noInput(startError ?? "No input device") }
            return .monitoring
        }
    }

    /// True when the meter reads the built-in microphone while the lid is closed, so it can only read silence.
    private var readsDisabledBuiltInMicrophone: Bool {
        meter.isRunning && meter.currentDevice?.isBuiltIn == true && isLidClosed
    }

    private func render() {
        guard let button = statusItem.button else { return }

        // Fixed width in every state so the item never shifts in the menu bar.
        // The width changes only when the user toggles Show dB Value.
        let length = MeterImage.width(showsText: showDecibels) + Self.horizontalPadding * 2
        if statusItem.length != length {
            statusItem.length = length
        }

        if let status = currentStatus {
            button.image = MeterImage.make(status: status, showsText: showDecibels)
            button.toolTip = nil
            button.setAccessibilityValue(status.label)
            return
        }

        button.image = MeterImage.make(
            level: displayLevel,
            peak: peakHold,
            text: showDecibels ? ControlPanelView.formatDB(readoutLevel) : nil
        )
        button.toolTip = nil
        button.setAccessibilityValue("level \(ControlPanelView.formatDB(readoutLevel)) dB")
    }

    /// The state shown instead of the meter, or nil when the meter is running.
    private var currentStatus: MeterImage.Status? {
        switch monitorState {
        case .waitingForAccess:
            return .init(symbol: "mic", label: "Allow mic", color: .systemOrange)
        case .accessDenied:
            return .init(symbol: "mic.slash", label: "No access", color: .systemRed)
        case .paused:
            return .init(symbol: "mic.slash", label: "Paused", color: .secondaryLabelColor)
        case .noInput:
            return .init(symbol: "exclamationmark.triangle", label: "No input", color: .systemOrange)
        case .monitoring:
            if readsDisabledBuiltInMicrophone {
                return .init(symbol: "exclamationmark.triangle", label: "Mic off", color: .systemOrange)
            }
            return nil
        }
    }
}
