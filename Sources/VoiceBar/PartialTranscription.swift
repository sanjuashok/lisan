import Foundation
#if !VOICEBAR_PREVIEW
import FluidAudio
#endif

/// A display-only decoder for the recent words in a hold. Capture queues a
/// lightweight snapshot request; sample copying and inference happen off the tap.
final class PartialTranscription: @unchecked Sendable {
    typealias Sink = @MainActor @Sendable (String) -> Void
    typealias Snapshot = @Sendable () -> AudioSegment?

    private let requests: AsyncStream<Snapshot>
    private let sender: AsyncStream<Snapshot>.Continuation
    private let sink: Sink
    private let lock = NSLock()
    private var active = true

    init(sink: @escaping Sink) {
        self.sink = sink
        (requests, sender) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func request(from source: AudioStorage) {
        sender.yield { [weak source] in source?.previewSegment() }
    }

    func stop(clear: Bool = false) {
        let wasActive = lock.withLock {
            let wasActive = active
            active = false
            return wasActive
        }
        sender.finish()
        if wasActive && clear { Task { @MainActor in sink("") } }
    }

    // One in-flight decode and at most one pending snapshot. Stopping the hold
    // invalidates any pending publication without waiting for Core ML to return.
    func run(decode: (AudioSegment) async throws -> String) async {
        var previous = ""
        for await snapshot in requests {
            guard !Task.isCancelled, lock.withLock({ active }) else { return }
            guard let segment = snapshot(), let result = try? await decode(segment) else { continue }
            let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text != previous, text.rangeOfCharacter(from: .alphanumerics) != nil else { continue }
            previous = text
            await MainActor.run {
                if !Task.isCancelled && lock.withLock({ active }) { sink(text) }
            }
        }
    }

    #if !VOICEBAR_PREVIEW
    func recognize(models: AsrModels) async {
        // Decoder state is private to the preview. The same loaded MLModel
        // instances back the final recognizer and are never loaded again here.
        var previewManager: AsrManager?
        let converter = AudioConverter()
        await run { segment in
            let manager = previewManager ?? AsrManager(models: models)
            previewManager = manager
            let samples = try converter.resample(segment.samples, from: segment.sampleRate)
            var state = try TdtDecoderState()
            return try await manager.transcribe(samples, decoderState: &state).text
        }
    }
    #endif
}
