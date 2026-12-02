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

/// Reads the system default input device with AVAudioEngine and reports
/// RMS and peak levels in dBFS on the main queue.
///
/// AVAudioEngine does not reliably follow changes to the default input device,
/// so the meter listens for those changes with Core Audio and builds a new
/// engine bound to the new device.
final class LevelMeter {
    static let floorDB: Float = -120

    private let logger = Logger(subsystem: "dev.davidboon.MicLevel", category: "LevelMeter")
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private(set) var isRunning = false
    /// True between start() and stop(), even if the engine failed to start,
    /// so a later device change can retry.
    private var wantsRunning = false
    private var currentDeviceID: AudioDeviceID?
    private var currentFormat: AVAudioFormat?

    /// Name of the device the meter is reading, or nil when not running.
    private(set) var currentDeviceName: String?

    /// Called on the main queue with (rmsDB, peakDB) for each audio buffer.
    var onLevels: ((Float, Float) -> Void)?
    /// Called on the main queue after the meter restarts on a different device or format.
    var onConfigurationChange: ((Error?) -> Void)?

    init() {
        addDefaultDeviceListener()
    }

    deinit {
        removeDefaultDeviceListener()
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

        guard let deviceID = Self.defaultInputDeviceID() else {
            logger.error("start failed: no default input device")
            throw MeterError.noInputDevice
        }

        // A new engine for each start binds to the current default input device.
        // Do not set the device explicitly: that posts a configuration change
        // after every start, which caused a restart loop.
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // The engine reads through a private aggregate device, so name the
        // default device it wraps instead.
        let deviceName = Self.deviceName(deviceID) ?? "Unknown device"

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

        self.engine = engine
        currentDeviceID = deviceID
        currentFormat = format
        currentDeviceName = deviceName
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
            && Self.defaultInputDeviceID() == currentDeviceID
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
        self.engine = nil
        currentDeviceID = nil
        currentFormat = nil
        currentDeviceName = nil
        isRunning = false
    }

    private func restart(reason: String) {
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

    // MARK: - Default device tracking

    private static var defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private func addDefaultDeviceListener() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.restart(reason: "default input device changed")
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &Self.defaultInputAddress,
            DispatchQueue.main,
            listener
        )
        if status == noErr {
            defaultDeviceListener = listener
        } else {
            logger.error("cannot listen for default input device changes: \(status)")
        }
    }

    private func removeDefaultDeviceListener() {
        guard let defaultDeviceListener else { return }
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &Self.defaultInputAddress,
            DispatchQueue.main,
            defaultDeviceListener
        )
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultInputAddress,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private static func deviceName(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name)
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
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
