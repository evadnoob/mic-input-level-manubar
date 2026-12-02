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

    private var statusText = "Starting"
    private var isPaused = false
    private var permissionDenied = false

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
            statusText = error.map { "Error: \($0.localizedDescription)" } ?? "Monitoring"
            // The first start may have failed, so the refresh timer may not be running yet.
            if error == nil, refreshTimer == nil {
                startRefreshTimer()
            }
            updateDeviceName()
            render()
        }

        render()
        requestPermissionAndStart()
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
        pauseItem.isEnabled = !permissionDenied
        showDecibelsItem.state = showDecibels ? .on : .off
        permissionItem.isHidden = !permissionDenied

        if meter.isRunning {
            levelItem.title = String(
                format: "Level: %@ dBFS   Peak: %@ dBFS",
                formatDB(displayLevel), formatDB(peakHold)
            )
        } else {
            levelItem.title = statusText
        }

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
        permissionDenied = true
        statusText = "Microphone access denied"
        render()
    }

    private func startMonitoring() {
        permissionDenied = false
        do {
            try meter.start()
            isPaused = false
            statusText = "Monitoring"
            startRefreshTimer()
        } catch {
            statusText = "Error: \(error.localizedDescription)"
        }
        updateDeviceName()
        render()
    }

    private func stopMonitoring() {
        meter.stop()
        refreshTimer?.invalidate()
        refreshTimer = nil
        pendingRMS = LevelMeter.floorDB
        pendingPeak = LevelMeter.floorDB
        displayLevel = LevelMeter.floorDB
        peakHold = LevelMeter.floorDB
        statusText = "Paused"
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

        if !meter.isRunning {
            let symbol = permissionDenied ? "mic.slash" : (isPaused ? "mic.slash" : "mic")
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: statusText)
            button.image?.isTemplate = true
            button.toolTip = statusText
            return
        }

        button.image = MeterImage.make(
            level: displayLevel,
            peak: peakHold,
            text: showDecibels ? formatDB(displayLevel) : nil
        )
        button.toolTip = "Mic level \(formatDB(displayLevel)) dBFS, peak \(formatDB(peakHold)) dBFS"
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
