import AudioInputTap
import AVFoundation
import Foundation
import OSLog

struct RecordedAudio: Sendable {
    let samples: [Float]
    let sampleRate: Double
    let peak: Float
    var duration: Double { samples.isEmpty ? 0 : Double(samples.count) / sampleRate }
}

/// A hold uses the rate of the buffers actually delivered by the microphone.
final class AudioStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate: Double?
    private var error: VoiceBarError?
    private var peak: Float = 0
    private var meterFrames = 0

    func append(_ buffer: AVAudioPCMBuffer) -> Double? {
        guard buffer.frameLength > 0 else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard error == nil else { return nil }

        let format = buffer.format
        let rate = format.sampleRate
        // RecordedAudio is passed to an AVAudioPCMBuffer with a UInt32 frame capacity.
        guard rate.isFinite, rate > 0, rate * 120 <= Double(AVAudioFrameCount.max),
              format.channelCount > 0, let channels = buffer.floatChannelData else {
            error = VoiceBarError("Unsupported microphone format. Check your sound input device.")
            return nil
        }
        if let sampleRate, rate != sampleRate {
            error = VoiceBarError("The microphone changed. Hold your shortcut again.")
            return nil
        }
        sampleRate = rate
        let count = min(Int(buffer.frameLength), Int(rate * 120) - samples.count)
        guard count > 0 else { return nil }

        let channelCount = Int(format.channelCount)
        let stride = buffer.stride
        var sum: Float = 0
        for frame in 0..<count {
            var value: Float = 0
            for channel in 0..<channelCount { value += channels[channel][frame * stride] }
            value /= Float(channelCount)
            samples.append(value)
            peak = max(peak, abs(value))
            sum += value * value
        }
        meterFrames += count
        // At most 30 UI updates per second; no timer runs while idle.
        guard meterFrames >= Int(rate / 30) else { return nil }
        meterFrames = 0
        let rms = sqrt(Double(sum) / Double(count))
        return min(1, max(0, (20 * log10(max(rms, 0.00001)) + 55) / 45))
    }

    func snapshot() throws -> RecordedAudio {
        lock.lock(); defer { lock.unlock() }
        if let error { throw error }
        return RecordedAudio(samples: samples, sampleRate: sampleRate ?? 0, peak: peak)
    }
}

@MainActor
final class AudioCapture {
    private var engine: AVAudioEngine?
    private var storage: AudioStorage?
    private let logger = Logger(subsystem: "app.lisan.mac", category: "Microphone")
    var onAmplitude: ((Double) -> Void)?

    func isCurrentEngine(_ object: Any?) -> Bool {
        guard let engine, let sender = object as? AVAudioEngine else { return false }
        return engine === sender
    }

    func start() throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw VoiceBarError("Allow microphone access in Settings before dictating.")
        }
        guard engine == nil else { throw VoiceBarError("A recording is already active.") }

        // A stopped engine may retain pre-sleep or previous-device bus formats.
        let engine = AVAudioEngine()
        let storage = AudioStorage()
        do {
            try LisanMicrophone.start(engine) { @Sendable [weak self] buffer, _ in
                if let level = storage.append(buffer) {
                    Task { @MainActor [weak self] in
                        guard let self, self.storage === storage else { return }
                        self.onAmplitude?(level)
                    }
                }
            }
        } catch {
            let failure = error as NSError
            logger.error("Microphone startup failed: \(failure.domain, privacy: .public) \(failure.code)")
            throw VoiceBarError("Couldn’t start the microphone. \(failure.localizedDescription)",
                                barLabel: "Check microphone and try again")
        }
        self.storage = storage
        self.engine = engine
    }

    func stop() throws -> RecordedAudio? {
        let captured = storage
        cancel()
        return try captured?.snapshot()
    }

    func cancel() {
        let active = engine
        engine = nil
        storage = nil
        if let active { LisanMicrophone.stop(active) }
    }
}
