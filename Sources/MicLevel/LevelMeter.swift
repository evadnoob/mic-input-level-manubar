import AVFoundation
import Accelerate
import CoreAudio
import os

enum MeterError: LocalizedError {
    case noInputDevice

    var errorDescription: String? {
        switch self {
        case .noInputDevice: return "No input device"
        }
    }
}

/// Reads an input device with AVAudioEngine and reports RMS and peak levels in
/// dBFS on the main queue.
///
/// The meter reads the preferred device when it is connected, and the system
/// default input device otherwise. AVAudioEngine does not reliably follow device
/// changes, so the meter listens for them with Core Audio and builds a new engine
/// bound to the new device.
final class LevelMeter {
    static let floorDB: Float = -120

    private let logger = Logger(subsystem: "dev.davidboon.MicLevel", category: "LevelMeter")
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private(set) var isRunning = false
    /// True between start() and stop(), even if the engine failed to start,
    /// so a later device change can retry.
    private var wantsRunning = false
    private var currentDeviceID: AudioDeviceID?
    private var currentFormat: AVAudioFormat?

    /// Name of the device the meter is reading, or nil when not running.
    private(set) var currentDeviceName: String?

    /// UID of the device to read, or nil for the system default input device.
    var preferredDeviceUID: String? {
        didSet {
            guard preferredDeviceUID != oldValue else { return }
            reconcile(reason: "preferred device changed")
        }
    }

    /// True when a preferred device is set but not connected, so the meter reads the system default.
    var isUsingFallback: Bool {
        guard let preferredDeviceUID else { return false }
        return AudioDevices.deviceID(forUID: preferredDeviceUID) == nil
    }

    /// The device the meter is reading, or nil when not running.
    private(set) var currentDevice: InputDevice?

    /// Called on the main queue with (rmsDB, peakDB) for each audio buffer.
    var onLevels: ((Float, Float) -> Void)?
    /// Called on the main queue after the meter restarts on a different device or format.
    var onConfigurationChange: ((Error?) -> Void)?
    /// Called on the main queue when devices are connected or disconnected, or the default input changes.
    var onDevicesChange: (() -> Void)?

    init() {
        addDeviceListeners()
    }

    deinit {
        removeDeviceListeners()
    }

    func start() throws {
        wantsRunning = true
        try startEngine()
    }

    func stop() {
        wantsRunning = false
        stopEngine()
    }

    private func startEngine() throws {
        guard !isRunning else { return }

        guard let (deviceID, explicit) = targetDevice() else {
            logger.error("start failed: no input device")
            throw MeterError.noInputDevice
        }

        // A new engine for each start binds to the current default input device.
        // Set the device only when it is not the default: setting it posts a
        // configuration change, which handleConfigurationChange ignores when the
        // device and format did not change.
        let engine = AVAudioEngine()
        var started = false
        defer { if !started { Self.retire(engine) } }
        let input = engine.inputNode
        if explicit {
            guard let unit = input.audioUnit else { throw MeterError.noInputDevice }
            var id = deviceID
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr {
                logger.error("cannot select device \(deviceID): \(status)")
                throw MeterError.noInputDevice
            }
        }
        // The engine reads through a private aggregate device, so name the
        // device it wraps instead.
        let device = AudioDevices.device(deviceID)
        let deviceName = device?.name ?? "Unknown device"

        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            logger.error("start failed: device \(deviceName, privacy: .public) has no input format")
            throw MeterError.noInputDevice
        }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            logger.error("start failed on \(deviceName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }

        started = true
        self.engine = engine
        currentDeviceID = deviceID
        currentFormat = format
        currentDeviceName = deviceName
        currentDevice = device
        isRunning = true
        logger.info("started on \(deviceName, privacy: .public) (\(deviceID)), \(format.channelCount) channels at \(format.sampleRate) Hz")

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }
    }

    /// Restarts only if the engine stopped, or the device or format changed.
    private func handleConfigurationChange() {
        guard wantsRunning, let engine else { return }
        let format = engine.inputNode.outputFormat(forBus: 0)
        let unchanged = engine.isRunning
            && targetDevice()?.id == currentDeviceID
            && format.sampleRate == currentFormat?.sampleRate
            && format.channelCount == currentFormat?.channelCount
        if unchanged {
            logger.debug("ignoring configuration change: device and format unchanged")
            return
        }
        restart(reason: "engine configuration change")
    }

    private func stopEngine() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        guard isRunning, let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        Self.retire(engine)
        self.engine = nil
        currentDeviceID = nil
        currentFormat = nil
        currentDeviceName = nil
        currentDevice = nil
        isRunning = false
    }

    /// Keeps a stopped engine alive for a few seconds before it is freed.
    ///
    /// When an input device disappears, AVAudioEngine queues its own device-change
    /// callback (AVAudioIOUnit::IOUnitPropertyListener). If the engine is freed
    /// before that callback runs, the callback reads freed memory and the app
    /// crashes with EXC_BAD_ACCESS.
    private static func retire(_ engine: AVAudioEngine) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            withExtendedLifetime(engine) {}
        }
    }

    /// Rebuilds the engine. Called after wake from sleep or when audio stops arriving.
    func restart(reason: String) {
        guard wantsRunning else { return }
        logger.info("restarting: \(reason, privacy: .public)")
        stopEngine()
        do {
            try startEngine()
            onConfigurationChange?(nil)
        } catch {
            onConfigurationChange?(error)
        }
    }

    // MARK: - Device tracking

    /// The device to read, and whether it must be set on the engine explicitly.
    private func targetDevice() -> (id: AudioDeviceID, explicit: Bool)? {
        let defaultID = AudioDevices.defaultInputDeviceID()
        if let preferredDeviceUID, let id = AudioDevices.deviceID(forUID: preferredDeviceUID) {
            return (id, id != defaultID)
        }
        return defaultID.map { ($0, false) }
    }

    /// Restarts only if the meter should read a different device, or it should run and is not running.
    private func reconcile(reason: String) {
        guard wantsRunning else { return }
        if isRunning, targetDevice()?.id == currentDeviceID { return }
        restart(reason: reason)
    }

    private static let listenedAddresses: [AudioObjectPropertyAddress] = [
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain),
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain),
    ]

    private func addDeviceListeners() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.reconcile(reason: "input devices changed")
            self?.onDevicesChange?()
        }
        for var address in Self.listenedAddresses {
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                             DispatchQueue.main, listener)
            if status != noErr {
                logger.error("cannot listen for device changes (\(address.mSelector)): \(status)")
            }
        }
        deviceListener = listener
    }

    private func removeDeviceListeners() {
        guard let deviceListener else { return }
        for var address in Self.listenedAddresses {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                   DispatchQueue.main, deviceListener)
        }
    }

    // MARK: - Level calculation

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = vDSP_Length(buffer.frameLength)
        guard frames > 0 else { return }

        var rms: Float = 0
        var peak: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            var channelRMS: Float = 0
            var channelPeak: Float = 0
            vDSP_rmsqv(channels[channel], 1, &channelRMS, frames)
            vDSP_maxmgv(channels[channel], 1, &channelPeak, frames)
            rms = max(rms, channelRMS)
            peak = max(peak, channelPeak)
        }

        let rmsDB = Self.decibels(rms)
        let peakDB = Self.decibels(peak)
        DispatchQueue.main.async { [weak self] in
            self?.onLevels?(rmsDB, peakDB)
        }
    }

    private static func decibels(_ amplitude: Float) -> Float {
        guard amplitude > 0 else { return floorDB }
        return max(floorDB, 20 * log10(amplitude))
    }
}
