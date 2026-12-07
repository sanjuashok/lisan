import AVFoundation
import Foundation
import VoiceBarCore
#if !VOICEBAR_PREVIEW
import FluidAudio
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

actor SpeechService {
    private let openRouter: OpenRouterClient

    init(openRouter: OpenRouterClient = OpenRouterClient()) {
        self.openRouter = openRouter
        #if !VOICEBAR_PREVIEW
        // The SDK's sliding-window debug messages can include provisional words.
        AppLogger.minimumLevel = .warning
        #endif
    }

    #if !VOICEBAR_PREVIEW
    private var manager: AsrManager?
    private var loadedModels: AsrModels?
    #endif

    func prepare(allowDownload: Bool, progress: @escaping @Sendable (Double) -> Void) async throws {
        #if VOICEBAR_PREVIEW
        throw VoiceBarError("UI preview build. Build with Xcode 26 or later to enable local transcription.")
        #else
        if manager != nil { return }
        ModelHub.offlineMode = !allowDownload
        defer { ModelHub.offlineMode = true }
        let directory = AsrModels.defaultCacheDirectory(for: .v3)
        let models: AsrModels
        if allowDownload {
            models = try await AsrModels.downloadAndLoad(version: .v3, progressHandler: { progress($0.fractionCompleted) })
        } else {
            // This API reads only local assets; startup never initiates a model download.
            models = try AsrModels.loadLocal(from: directory, version: .v3)
        }
        try Task.checkCancellation()
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
        loadedModels = models
        progress(1)
        #endif
    }

    func stream(_ live: LiveRecognition) async throws -> LiveRecognition.Result {
        #if VOICEBAR_PREVIEW
        throw LiveRecognition.LiveError.incomplete
        #else
        guard let loadedModels else { throw LiveRecognition.LiveError.incomplete }
        let previewTask = live.preview.map { preview in
            Task(priority: .utility) { await preview.recognize(models: loadedModels) }
        }
        defer { previewTask?.cancel() }
        return try await live.recognize(models: loadedModels)
        #endif
    }

    struct BatchResult {
        let text: String
        let conversion: Double
        let setup: Double
        let inference: Double
    }

    func transcribe(_ audio: RecordedAudio) async throws -> BatchResult {
        #if VOICEBAR_PREVIEW
        throw VoiceBarError("Transcription is unavailable in the UI preview build.")
        #else
        guard let manager else { throw VoiceBarError("Download the speech model in Settings first.") }
        let start = HostClock.now
        let converter = AudioConverter()
        var samples: [Float] = []
        for segment in audio.segments {
            try Task.checkCancellation()
            samples.append(contentsOf: try converter.resample(segment.samples, from: segment.sampleRate))
        }
        let converted = HostClock.now
        var decoderState = try TdtDecoderState()
        let ready = HostClock.now
        let result = try await manager.transcribe(samples, decoderState: &decoderState)
        return BatchResult(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                           conversion: converted - start, setup: ready - converted, inference: HostClock.now - ready)
        #endif
    }

    struct CleanupResult {
        let text: String
        let notice: String?
        let route: DictationTiming.Cleanup
        let remoteSeconds: Double?
        let firstByte: Double?
        let localSeconds: Double?
        let timedOut: Bool
        let reportedCost: Double?
    }

    func postProcess(_ transcript: String, intelligent: Bool, instructions: String,
                     remoteInstructions: String? = OpenRouterPreferences.activeInstructions(),
                     early: EarlyCleanup? = nil) async throws -> CleanupResult {
        try Task.checkCancellation()
        var notice: String?
        var remoteSeconds: Double?
        var timedOut = false
        let reusable = early.flatMap { $0.matches(transcript, remoteInstructions) ? $0 : nil }
        if reusable == nil { early?.task.cancel() }
        let networkTiming = reusable?.timing ?? OpenRouterNetworkTiming()
        if let remoteInstructions, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let start = HostClock.now
            do {
                let text: String
                if let reusable {
                    text = try await withTaskCancellationHandler { try await reusable.task.value }
                        onCancel: { reusable.task.cancel() }
                } else {
                    text = try await openRouter.edit(transcript, instructions: remoteInstructions, timing: networkTiming)
                }
                return CleanupResult(text: text, notice: nil, route: .openRouter, remoteSeconds: HostClock.now - start,
                                     firstByte: networkTiming.firstByte, localSeconds: nil, timedOut: false,
                                     reportedCost: networkTiming.reportedCost)
            } catch {
                remoteSeconds = HostClock.now - start
                timedOut = (error as? URLError)?.code == .timedOut
                try Task.checkCancellation()
                let detail = (error as? OpenRouterError)?.localizedDescription ?? "Couldn’t reach OpenRouter."
                notice = "Used local cleanup. " + detail
            }
        }
        let start = HostClock.now
        let (text, route) = await clean(transcript, intelligent: intelligent, instructions: instructions)
        try Task.checkCancellation()
        return CleanupResult(text: text, notice: notice, route: route, remoteSeconds: remoteSeconds,
                             firstByte: networkTiming.firstByte, localSeconds: HostClock.now - start, timedOut: timedOut,
                             reportedCost: networkTiming.reportedCost)
    }

    private func clean(_ transcript: String, intelligent: Bool, instructions: String) async -> (String, DictationTiming.Cleanup) {
        let fallback = BasicCleanup.clean(transcript)
        guard intelligent, !fallback.isEmpty else { return (fallback, .basic) }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.availability == .available {
            do {
                // A fresh session prevents previous dictation from affecting this text.
                let session = LanguageModelSession(instructions: CleanupPrompt.instructions(custom: instructions))
                let response = try await session.respond(to: "Edit this dictated text:\n<dictation>\n\(transcript)\n</dictation>",
                                                         options: GenerationOptions(sampling: nil, temperature: 0))
                let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                // Reject empty or wildly expanded output; keep the usable local transcript.
                if !cleaned.isEmpty && cleaned.count <= max(80, transcript.count * 2) { return (cleaned, .apple) }
            } catch { /* Unavailable / refused / context exceeded: use conservative local cleanup. */ }
        }
        #endif
        return (fallback, .basic)
    }

}
