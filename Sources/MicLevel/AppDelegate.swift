import AppKit
import AVFoundation
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum DefaultsKey {
        static let showDecibels = "showDecibels"
    }

    private static let refreshInterval: TimeInterval = 1.0 / 20.0
    private static let horizontalPadding: CGFloat = 6
    private static let levelDecayPerSecond: Float = 30
    private static let peakHoldSeconds: TimeInterval = 1.5
    private static let peakDecayPerSecond: Float = 20
    private static let clipThresholdDB: Float = -0.1

    private var statusItem: NSStatusItem!
    private let meter = LevelMeter()
    private var refreshTimer: Timer?

    // Maximum values received since the last refresh tick.
    private var pendingRMS: Float = LevelMeter.floorDB
    private var pendingPeak: Float = LevelMeter.floorDB

    // Displayed values with meter ballistics applied.
    private var displayLevel: Float = LevelMeter.floorDB
    private var peakHold: Float = LevelMeter.floorDB
    private var peakHoldSetAt = Date.distantPast
    private var lastClipAt: Date?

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

    private var showDecibels: Bool {
        get { UserDefaults.standard.object(forKey: DefaultsKey.showDecibels) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.showDecibels) }
    }

    private let deviceItem = NSMenuItem(title: "Input: -", action: nil, keyEquivalent: "")
    private let levelItem = NSMenuItem(title: "Level: -", action: nil, keyEquivalent: "")
    private let clipItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "Pause Monitoring", action: #selector(togglePause), keyEquivalent: "p")
    private let showDecibelsItem = NSMenuItem(title: "Show dB Value", action: #selector(toggleShowDecibels), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: "Open Microphone Privacy Settings", action: #selector(openPrivacySettings), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.title = ""
        buildMenu()

        meter.onLevels = { [weak self] rms, peak in
            guard let self else { return }
            pendingRMS = max(pendingRMS, rms)
            pendingPeak = max(pendingPeak, peak)
        }
        meter.onConfigurationChange = { [weak self] error in
            guard let self else { return }
            startError = error?.localizedDescription
            // The first start may have failed, so the refresh timer may not be running yet.
            if error == nil, refreshTimer == nil {
                startRefreshTimer()
            }
            updateDeviceName()
            render()
        }

        render()
        requestPermissionAndStart()
        startAccessTimer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        meter.stop()
    }

    // MARK: - Menu

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        deviceItem.isEnabled = false
        levelItem.isEnabled = false
        clipItem.isEnabled = false
        clipItem.isHidden = true
        permissionItem.isHidden = true

        for item in [pauseItem, showDecibelsItem, loginItem, permissionItem] {
            item.target = self
        }

        menu.addItem(deviceItem)
        menu.addItem(levelItem)
        menu.addItem(clipItem)
        menu.addItem(.separator())
        menu.addItem(pauseItem)
        menu.addItem(showDecibelsItem)
        menu.addItem(loginItem)
        menu.addItem(permissionItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit MicLevel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateDeviceName()
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        updateMenuItems()
    }

    private static let clipTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter
    }()

    private func updateMenuItems() {
        pauseItem.title = isPaused ? "Resume Monitoring" : "Pause Monitoring"
        pauseItem.isEnabled = access == .granted
        showDecibelsItem.state = showDecibels ? .on : .off
        permissionItem.isHidden = access == .granted
        levelItem.title = statusDescription

        if let lastClipAt {
            clipItem.title = "Last clip: \(Self.clipTimeFormatter.string(from: lastClipAt))"
            clipItem.isHidden = false
        } else {
            clipItem.isHidden = true
        }
    }

    private func updateDeviceName() {
        // Show the device the meter is reading, not the system default.
        let name = meter.currentDeviceName ?? "Not monitoring"
        deviceItem.title = "Input: \(name)"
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
        updateMenuItems()
    }

    private func startMonitoring() {
        access = .granted
        do {
            try meter.start()
            isPaused = false
            startError = nil
            startRefreshTimer()
        } catch {
            startError = error.localizedDescription
        }
        updateDeviceName()
        render()
        updateMenuItems()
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
        render()
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // Common mode keeps the meter moving while the menu is open.
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    // MARK: - Rendering

    private func tick() {
        let dt = Float(Self.refreshInterval)
        let now = Date()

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

        pendingRMS = LevelMeter.floorDB
        pendingPeak = LevelMeter.floorDB

        render()
        updateMenuItems()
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
            button.toolTip = statusDescription
            return
        }

        button.image = MeterImage.make(
            level: displayLevel,
            peak: peakHold,
            text: showDecibels ? formatDB(displayLevel) : nil
        )
        button.toolTip = "Mic level \(formatDB(displayLevel)) dBFS, peak \(formatDB(peakHold)) dBFS"
    }

    /// The state shown instead of the meter, or nil when the meter is running.
    private var currentStatus: MeterImage.Status? {
        switch access {
        case .waiting:
            return .init(symbol: "mic", label: "Allow mic", color: .systemOrange)
        case .denied:
            return .init(symbol: "mic.slash", label: "No access", color: .systemRed)
        case .granted:
            if isPaused {
                return .init(symbol: "mic.slash", label: "Paused", color: .secondaryLabelColor)
            }
            if !meter.isRunning {
                return .init(symbol: "exclamationmark.triangle", label: "No input", color: .systemOrange)
            }
            return nil
        }
    }

    /// Longer description of the current state for the menu and tooltip.
    private var statusDescription: String {
        switch access {
        case .waiting:
            return "MicLevel needs microphone access. Click Allow on the macOS prompt."
        case .denied:
            return "No microphone access. Allow MicLevel in Privacy & Security."
        case .granted:
            if isPaused { return "Paused" }
            if !meter.isRunning { return "Not monitoring: \(startError ?? "no input device")" }
            return String(
                format: "Level: %@ dBFS   Peak: %@ dBFS",
                formatDB(displayLevel), formatDB(peakHold)
            )
        }
    }

    private func formatDB(_ value: Float) -> String {
        // At or below the meter floor there is effectively no input.
        if value <= MeterImage.minDB { return "---" }
        return String(format: "%.0f", value)
    }

    // MARK: - Actions

    @objc private func togglePause() {
        if isPaused || !meter.isRunning {
            startMonitoring()
        } else {
            isPaused = true
            stopMonitoring()
        }
        updateMenuItems()
    }

    @objc private func toggleShowDecibels() {
        showDecibels.toggle()
        render()
        updateMenuItems()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Could not change Launch at Login"
            alert.runModal()
        }
        updateMenuItems()
    }

    @objc private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}
