import AVFoundation
import Accelerate

enum MeterError: LocalizedError {
    case noInputDevice

    var errorDescription: String? {
        switch self {
        case .noInputDevice: return "No input device"
        }
    }
}

/// Reads the default input device with AVAudioEngine and reports
/// RMS and peak levels in dBFS on the main queue.
final class LevelMeter {
    static let floorDB: Float = -120

    private let engine = AVAudioEngine()
    private var configObserver: NSObjectProtocol?
    private(set) var isRunning = false

    /// Called on the main queue with (rmsDB, peakDB) for each audio buffer.
    var onLevels: ((Float, Float) -> Void)?
    /// Called on the main queue after the input configuration changes (device switch, format change).
    var onConfigurationChange: ((Error?) -> Void)?

    func start() throws {
        guard !isRunning else { return }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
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
            throw error
        }
        isRunning = true

        if configObserver == nil {
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: .main
            ) { [weak self] _ in
                self?.handleConfigurationChange()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }

    private func handleConfigurationChange() {
        guard isRunning else { return }
        stop()
        do {
            try start()
            onConfigurationChange?(nil)
        } catch {
            onConfigurationChange?(error)
        }
    }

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
