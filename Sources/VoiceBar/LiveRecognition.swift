import AVFoundation
import Foundation
#if !VOICEBAR_PREVIEW
import FluidAudio
#endif

/// A fresh, bounded channel for each hold. The sealed recording remains the source
/// of truth when a route changes, a chunk is dropped, or an inference window fails.
final class LiveRecognition: @unchecked Sendable {
    let chunks: AsyncStream<[Float]>
    private let sender: AsyncStream<[Float]>.Continuation
    private let lock = NSLock()
    private var completedWindows = 0
    private var provisional = ""
    private let collectProvisional: Bool
    let preview: PartialTranscription?
    static let windowSeconds = 10
    static let windowSamples = windowSeconds * 16_000

    init(collectProvisional: Bool = false, onPreview: PartialTranscription.Sink? = nil) {
        self.collectProvisional = collectProvisional
        preview = onPreview.map(PartialTranscription.init(sink:))
        (chunks, sender) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(32))
    }

    // A single full Parakeet window was faster for the 11-second replay.
    // Start overlapping work once the recording exceeds the model's 15-second input.
    static let minimumSamples = 15 * 16_000

    func send(_ chunk: [Float]) { if !chunk.isEmpty { sender.yield(chunk) } }
    func finishInput() {
        preview?.stop()
        sender.finish()
    }
    var recognizedSeconds: Double { lock.withLock { Double(completedWindows * Self.windowSeconds) } }

    func provisionalText(covering voiceEnd: Double) -> String? {
        lock.withLock {
            guard Double(completedWindows * Self.windowSeconds) >= voiceEnd, !provisional.isEmpty else { return nil }
            return provisional
        }
    }

    struct Result {
        let text: String
        let samples: Int
        let windows: Int

        func covers(_ audio: RecordedAudio) -> Bool {
            !text.isEmpty && !audio.reconnected && !audio.discontinuous && samples > 0 &&
                audio.segments.allSatisfy { $0.sampleRate == 16_000 } &&
                samples == audio.segments.reduce(0) { $0 + $1.samples.count } &&
                windows == (samples + LiveRecognition.windowSamples - 1) / LiveRecognition.windowSamples
        }
    }

    #if !VOICEBAR_PREVIEW
    func recognize(models: AsrModels) async throws -> Result {
        var iterator = chunks.makeAsyncIterator()
        var chunk: [Float] = []
        while chunk.count < Self.minimumSamples {
            guard let next = await iterator.next() else { throw LiveError.incomplete }
            try Task.checkCancellation()
            chunk.append(contentsOf: next)
        }
        try Task.checkCancellation()
        let config = SlidingWindowAsrConfig(chunkSeconds: Double(Self.windowSeconds), leftContextSeconds: 2,
                                            rightContextSeconds: 0.5)
        let manager = SlidingWindowAsrManager(config: config)
        try await manager.loadModels(models)
        try Task.checkCancellation()
        try await manager.startStreaming()
        let updates = await manager.transcriptionUpdates
        let counter = Task {
            for await _ in updates {
                var text = ""
                if collectProvisional {
                    let confirmed = await manager.confirmedTranscript
                    let tail = await manager.volatileTranscript
                    text = [confirmed, tail].filter { !$0.isEmpty }.joined(separator: " ")
                }
                lock.withLock {
                    completedWindows += 1
                    provisional = text
                }
            }
        }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            var count = 0
            while true {
                try Task.checkCancellation()
                // The SDK's own input channel is unbounded. Stop feeding if its
                // decoder falls more than two windows behind.
                guard Double(count) / 16_000 - recognizedSeconds <= Double(2 * Self.windowSeconds + 2),
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count)),
                      let destination = buffer.floatChannelData?[0] else { throw LiveError.incomplete }
                buffer.frameLength = buffer.frameCapacity
                chunk.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: chunk.count) }
                await manager.streamAudio(buffer)
                count += chunk.count
                guard let next = await iterator.next() else { break }
                chunk = next
            }
            try Task.checkCancellation()
            let text = try await manager.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            await manager.cancel() // Closes the update stream after its buffered updates.
            await counter.value
            return Result(text: text, samples: count, windows: lock.withLock { completedWindows })
        } catch {
            await manager.cancel()
            await counter.value
            throw error
        }
    }
    #endif
    enum LiveError: Error { case incomplete }
}
