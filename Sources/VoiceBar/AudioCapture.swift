import AudioInputTap
import AVFoundation
import Foundation
import OSLog

struct AudioSegment: Sendable {
    let samples: [Float]
    let sampleRate: Double
    let peak: Float
    var lastVoiceTime: Double? = nil
    var discontinuous = false
    var clearEndpoint = false
    var duration: Double { Double(samples.count) / sampleRate }
}

struct RecordedAudio: Sendable {
    let segments: [AudioSegment]
    var reconnected = false
    var discontinuous: Bool { segments.contains(where: \.discontinuous) }
    var lastVoiceTime: Double? {
        guard !reconnected, !discontinuous else { return nil }
        return segments.last?.lastVoiceTime
    }
    var duration: Double { segments.reduce(0) { $0 + $1.duration } }
    var peak: Float { segments.map(\.peak).max() ?? 0 }
}

/// Each engine writes to its own storage so that a retired tap can't modify the next attempt.
final class AudioStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var segments: [AudioSegment] = []
    private var remainingDuration: Double
    private var samples: [Float] = []
    private var sampleRate: Double = 0
    private var peak: Float = 0
    private var meterFrames = 0
    private var sealed = false

    private let live: LiveRecognition?
    private var emitted = 0
    private var endpoint = AcousticEndpoint()
    private var expectedStart: Double?
    private var discontinuous = false
    private var lastPreviewFrame = 0
    private var lastPreviewActivity = 0

    init(maxDuration: Double = 120, live: LiveRecognition? = nil) {
        self.live = live
        remainingDuration = maxDuration
    }

    struct Update: Sendable {
        let amplitude: Double?
    }

    func append(_ buffer: AVAudioPCMBuffer, startTime: Double? = nil) throws -> Update? {
        guard buffer.frameLength > 0 else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard !sealed else { return nil }

        let format = buffer.format
        let rate = format.sampleRate
        guard rate.isFinite, rate > 0, rate * 120 <= Double(AVAudioFrameCount.max),
              format.channelCount > 0, let channels = buffer.floatChannelData else {
            throw VoiceBarError("Unsupported microphone format. Check your sound input device.")
        }
        let firstBuffer = samples.isEmpty && segments.isEmpty
        if rate != sampleRate {
            if sampleRate > 0 { live?.preview?.stop(clear: true) }
            completeSegment()
            sampleRate = rate
        }

        let count = min(Int(buffer.frameLength), Int(rate * remainingDuration) - samples.count)
        guard count > 0 else { return nil }

        if let expectedStart, let startTime, abs(startTime - expectedStart) > 0.05 {
            discontinuous = true
            live?.preview?.stop(clear: true)
        }
        expectedStart = startTime.map { $0 + Double(count) / rate }
        let channelCount = Int(format.channelCount)
        let stride = buffer.stride
        var sum: Float = 0
        for frame in 0..<count {
            var value: Float = 0
            for channel in 0..<channelCount { value += channels[channel][frame * stride] }
            value /= Float(channelCount)
            samples.append(value)
            endpoint.add(value, frame: frame, rate: rate, startTime: startTime)
            peak = max(peak, abs(value))
            sum += value * value
        }
        if let live, rate == 16_000 {
            while samples.count - emitted >= 4_000 {
                live.send(Array(samples[emitted..<(emitted + 4_000)]))
                emitted += 4_000
            }
        }
        if let preview = live?.preview, !discontinuous, segments.isEmpty, endpoint.sustainedActivity,
           endpoint.voicedWindows > lastPreviewActivity,
           samples.count - lastPreviewFrame >= Int(rate * (lastPreviewFrame == 0 ? 0.65 : 0.8)) {
            lastPreviewFrame = samples.count
            lastPreviewActivity = endpoint.voicedWindows
            preview.request(from: self)
        }
        meterFrames += count
        // At most 30 meter updates per second. The first buffer also signals readiness.
        guard meterFrames >= max(1, Int(rate / 30)) else {
            return firstBuffer ? Update(amplitude: nil) : nil
        }
        meterFrames = 0
        let rms = sqrt(Double(sum) / Double(count))
        return Update(amplitude: min(1, max(0, (20 * log10(max(rms, 0.00001)) + 55) / 45)))
    }

    func pausedVoiceOffset() -> Double? {
        lock.withLock {
            guard !sealed, !discontinuous, segments.isEmpty, sampleRate == 16_000,
                  let end = expectedStart, let voice = endpoint.lastVoiceTime,
                  end - voice >= 0.4, HostClock.now - end < 0.35 else { return nil }
            return max(0, Double(samples.count) / sampleRate - (end - voice))
        }
    }

    /// Only the decoder worker reads this snapshot. A delayed preview always
    /// catches up to the current words without queuing stale audio buffers.
    func previewSegment() -> AudioSegment? {
        lock.withLock {
            guard !sealed, !discontinuous, segments.isEmpty, endpoint.sustainedActivity else { return nil }
            return AudioSegment(samples: Array(samples.suffix(Int(8 * sampleRate))), sampleRate: sampleRate, peak: peak)
        }
    }

    func seal() -> [AudioSegment] {
        lock.lock(); defer { lock.unlock() }
        sealed = true
        completeSegment()
        return segments
    }

    private func completeSegment() {
        guard !samples.isEmpty else { return }
        if let live, sampleRate == 16_000, emitted < samples.count {
            live.send(Array(samples[emitted...]))
        }
        emitted = 0
        let segment = AudioSegment(samples: samples, sampleRate: sampleRate, peak: peak,
                                   lastVoiceTime: endpoint.lastVoiceTime, discontinuous: discontinuous,
                                   clearEndpoint: endpoint.clearSignal)
        expectedStart = nil
        discontinuous = false
        endpoint = AcousticEndpoint()
        segments.append(segment)
        remainingDuration = max(0, remainingDuration - segment.duration)
        samples = []
        peak = 0
        meterFrames = 0
    }
}

enum AudioEngineEvent: Sendable {
    case input(AudioStorage.Update)
    case configurationChanged
    case failed(VoiceBarError)
}

@MainActor
final class AudioCapture {
    typealias StartEngine = (AudioStorage, @escaping @Sendable (AudioEngineEvent) -> Void) -> (() -> Void)

    private struct Attempt {
        let id: UUID
        let storage: AudioStorage
        let stop: () -> Void
    }

    private let startEngine: StartEngine
    private let authorization: () -> AVAuthorizationStatus
    private let requestAccess: () async -> Bool
    private let logger = Logger(subsystem: "app.lisan.mac", category: "Microphone")
    private let clock = ContinuousClock()
    private var segments: [AudioSegment]?
    private var live: LiveRecognition?
    private var reconnected = false
    private var remainingDuration: Double = 120
    private var attempt: Attempt?
    private var pendingTask: Task<Void, Never>?
    private var recoveryDeadline: ContinuousClock.Instant?
    var onConnecting: (() -> Void)?
    var onReady: (() -> Void)?
    var onAmplitude: ((Double) -> Void)?
    var onUnavailable: ((VoiceBarError) -> Void)?

    init(startEngine: @escaping StartEngine = MicrophoneEngine.start,
         authorization: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) },
         requestAccess: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }) {
        self.startEngine = startEngine
        self.authorization = authorization
        self.requestAccess = requestAccess
    }

    func start(live: LiveRecognition? = nil) throws {
        guard segments == nil else { throw VoiceBarError("A recording is already active.") }
        let permissionError = VoiceBarError("Enable Lisan under System Settings → Privacy & Security → Microphone.",
                                            barLabel: "Allow microphone access")
        let access = authorization()
        guard access == .authorized || access == .notDetermined else { throw permissionError }
        segments = []
        self.live = live
        reconnected = false
        remainingDuration = 120
        if access == .notDetermined {
            pendingTask = Task {
                let granted = await requestAccess()
                guard !Task.isCancelled else { return }
                if granted { startConnection() } else { onUnavailable?(permissionError) }
            }
        } else { startConnection() }
    }

    private func startConnection() {
        recoveryDeadline = clock.now.advanced(by: .seconds(12))
        connect()
    }

    func pausedVoiceOffset() -> Double? {
        guard !reconnected else { return nil }
        return attempt?.storage.pausedVoiceOffset()
    }

    func stop() -> RecordedAudio? {
        retireAttempt()
        live?.finishInput()
        live = nil
        defer { segments = nil }
        return segments.map { RecordedAudio(segments: $0, reconnected: reconnected) }
    }

    func cancel() {
        segments = nil
        retireAttempt()
        live?.finishInput()
        live = nil
    }

    private func connect() {
        guard let recoveryDeadline else { return }
        let id = UUID()
        let storage = AudioStorage(maxDuration: remainingDuration, live: live)
        let stop = startEngine(storage) { [weak self] event in
            Task { @MainActor in
                guard let self, self.attempt?.id == id else { return }
                self.receive(event)
            }
        }
        attempt = Attempt(id: id, storage: storage, stop: stop)
        let firstBufferDeadline = min(recoveryDeadline, clock.now.advanced(by: .seconds(6)))
        pendingTask = Task { [weak self] in
            try? await ContinuousClock().sleep(until: firstBufferDeadline)
            guard !Task.isCancelled, let self, self.attempt?.id == id else { return }
            self.retry(after: VoiceBarError("The microphone opened without sending audio.",
                                            barLabel: "Check your microphone"))
        }
    }

    private func receive(_ event: AudioEngineEvent) {
        switch event {
        case .input(let update):
            if recoveryDeadline != nil {
                recoveryDeadline = nil
                pendingTask?.cancel()
                pendingTask = nil
                logger.notice("Microphone delivered its first audio buffer")
                onReady?()
            }
            if let amplitude = update.amplitude { onAmplitude?(amplitude) }
        case .configurationChanged:
            logger.notice("Audio engine configuration changed during dictation")
            retry(after: VoiceBarError("The audio connection changed and the microphone couldn’t reconnect.",
                                       barLabel: "Check your microphone"))
        case .failed(let error):
            retry(after: error)
        }
    }

    private func retry(after error: VoiceBarError) {
        reconnected = true
        live?.preview?.stop(clear: true)
        let reconnecting = recoveryDeadline == nil
        let deadline = recoveryDeadline ?? clock.now.advanced(by: .seconds(12))
        retireAttempt()
        recoveryDeadline = deadline
        if reconnecting { onConnecting?() }
        guard recoveryDeadline == deadline else { return }

        // Give Core Audio time to finish switching the route before rebuilding the graph.
        let retryAt = clock.now.advanced(by: .milliseconds(180))
        guard retryAt < deadline else {
            recoveryDeadline = nil
            logger.error("Microphone did not reconnect within the recovery window")
            onUnavailable?(error)
            return
        }
        pendingTask = Task { [weak self] in
            try? await ContinuousClock().sleep(until: retryAt)
            guard !Task.isCancelled, let self, self.recoveryDeadline == deadline else { return }
            if self.clock.now < deadline {
                self.connect()
            } else {
                self.recoveryDeadline = nil
                self.onUnavailable?(error)
            }
        }
    }

    private func retireAttempt() {
        pendingTask?.cancel()
        pendingTask = nil
        recoveryDeadline = nil
        guard let active = attempt else { return }
        attempt = nil
        let captured = active.storage.seal()
        active.stop()
        segments?.append(contentsOf: captured)
        remainingDuration = max(0, remainingDuration - captured.reduce(0) { $0 + $1.duration })
    }
}

/// Opening or stopping the audio graph can block while Bluetooth switches modes.
private final class MicrophoneEngine: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "app.lisan.mac.microphone-engine", qos: .userInitiated)
    private static let logger = Logger(subsystem: "app.lisan.mac", category: "Microphone")
    private let stopLock = NSLock()
    private var stopRequested = false
    // Accessed only on the shared serial queue, including when replacing an engine.
    private var engine: AVAudioEngine?
    private var session: AVCaptureSession?
    private var receiver: MicrophoneSampleReceiver?
    private var observers: [NSObjectProtocol] = []

    static func start(storage: AudioStorage,
                      report: @escaping @Sendable (AudioEngineEvent) -> Void) -> (() -> Void) {
        let attempt = MicrophoneEngine()
        queue.async { attempt.open(storage: storage, report: report) }
        return { attempt.requestStop() }
    }

    private func open(storage: AudioStorage, report: @escaping @Sendable (AudioEngineEvent) -> Void) {
        guard !stopLock.withLock({ stopRequested }) else { return }
        if let device = AVCaptureDevice.default(for: .audio) {
            do {
                try openInput(device, storage: storage, report: report)
            } catch {
                close()
                report(.failed(VoiceBarError(error.localizedDescription, barLabel: "Couldn’t open microphone")))
            }
            return
        }
        // Some Core Audio virtual inputs are unavailable through AVCaptureDevice.
        let engine = AVAudioEngine()
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                           queue: nil) { _ in
            report(.configurationChanged)
        })
        do {
            try LisanMicrophone.start(engine) { @Sendable buffer, time in
                do {
                    let start = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : nil
                    if let update = try storage.append(buffer, startTime: start) { report(.input(update)) }
                } catch {
                    report(.failed(VoiceBarError(error.localizedDescription, barLabel: "Check your microphone")))
                }
            }
            self.engine = engine
        } catch {
            close()
            let failure = error as NSError
            Self.logger.error("Microphone startup failed: \(failure.domain, privacy: .public) \(failure.code)")
            report(.failed(VoiceBarError("Couldn’t start the microphone. \(failure.localizedDescription)",
                                         barLabel: "Check your microphone")))
        }
    }

    private func openInput(_ device: AVCaptureDevice, storage: AudioStorage,
                           report: @escaping @Sendable (AudioEngineEvent) -> Void) throws {
        let input = try AVCaptureDeviceInput(device: device)
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
                                AVLinearPCMBitDepthKey: 32, AVNumberOfChannelsKey: 1,
                                AVSampleRateKey: 16_000, AVLinearPCMIsBigEndianKey: false,
                                AVLinearPCMIsNonInterleaved: false]
        guard session.canAddInput(input) else { throw VoiceBarError("macOS could not connect the selected microphone.") }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw VoiceBarError("macOS could not deliver microphone samples.") }
        session.addOutput(output)
        let receiver = MicrophoneSampleReceiver(storage: storage, clock: { [weak session] in session?.synchronizationClock }, report: report)
        output.setSampleBufferDelegate(receiver, queue: receiver.queue)
        self.receiver = receiver
        self.session = session
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session,
                                             queue: nil) { notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            report(.failed(VoiceBarError(error?.localizedDescription ?? "Microphone capture stopped.")))
        })
        observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device,
                                             queue: nil) { _ in report(.configurationChanged) })
        guard !stopLock.withLock({ stopRequested }) else { return }
        session.startRunning()
        guard session.isRunning else { throw VoiceBarError("macOS couldn’t start the selected microphone.") }
    }

    private func requestStop() {
        stopLock.withLock { stopRequested = true }
        Self.queue.async { self.close() }
    }

    private func close() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        session?.stopRunning()
        session = nil
        receiver = nil
        if let engine { LisanMicrophone.stop(engine) }
        engine = nil
    }
}

final class MicrophoneSampleReceiver: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "app.lisan.mac.microphone-samples", qos: .userInitiated)
    private let storage: AudioStorage
    private let report: @Sendable (AudioEngineEvent) -> Void

    private let clock: () -> CMClock?
    init(storage: AudioStorage, clock: @escaping () -> CMClock? = { nil },
         report: @escaping @Sendable (AudioEngineEvent) -> Void) {
        self.clock = clock
        self.storage = storage
        self.report = report
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        receive(sampleBuffer)
    }

    func receive(_ sampleBuffer: CMSampleBuffer) {
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard count <= Int(Int32.max), let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: description),
                                            frameCapacity: AVAudioFrameCount(count)) else {
            report(.failed(VoiceBarError("Couldn’t read the microphone’s audio format.")))
            return
        }
        buffer.frameLength = AVAudioFrameCount(count)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(count),
                                                                  into: buffer.mutableAudioBufferList)
        guard status == noErr else {
            report(.failed(VoiceBarError("Couldn’t read microphone samples (error \(status)).")))
            return
        }
        do {
            let start = clock().map {
                CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), from: $0,
                                  to: CMClockGetHostTimeClock()).seconds
            }
            if let update = try storage.append(buffer, startTime: start) { report(.input(update)) }
        } catch {
            report(.failed(VoiceBarError(error.localizedDescription)))
        }
    }
}
