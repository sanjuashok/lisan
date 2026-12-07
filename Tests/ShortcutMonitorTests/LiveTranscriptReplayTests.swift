import AVFoundation
import XCTest
@testable import VoiceBar

final class LiveTranscriptReplayTests: XCTestCase {
    /// Exercises the microphone accumulator and cached model without using an editor,
    /// a microphone, or remote cleanup. Supply a spoken, mono 16 kHz CAF fixture.
    @MainActor
    func testLocalDraftAppearsDuringSpeech() async throws {
        guard let path = ProcessInfo.processInfo.environment["LISAN_LIVE_PREVIEW_FIXTURE"] else {
            throw XCTSkip("Set LISAN_LIVE_PREVIEW_FIXTURE to replay local speech.")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let format = file.processingFormat
        XCTAssertEqual(format.sampleRate, 16_000)
        XCTAssertEqual(format.channelCount, 1)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: pcm)
        let source = try XCTUnwrap(pcm.floatChannelData?[0])
        let speech = Array(UnsafeBufferPointer(start: source, count: Int(pcm.frameLength)))
        try XCTSkipUnless((8 * 16_000...20 * 16_000).contains(speech.count), "Use an 8–20 second speech fixture.")
        let service = SpeechService()
        try await service.prepare(allowDownload: false) { _ in }
        let quietSamples = 2 * 16_000
        let input = [Float](repeating: 0, count: quietSamples) + speech + speech
        var firstDraft: Double?
        var changes = 0
        var lastDraft = ""
        var released = false
        let start = HostClock.now
        let channel = LiveRecognition { text in
            guard !text.isEmpty, text != lastDraft else { return }
            XCTAssertFalse(released, "A retired preview reached the UI")
            if firstDraft == nil { firstDraft = HostClock.now - start }
            changes += 1
            lastDraft = text
        }
        let storage = AudioStorage(live: channel)
        let recognition = Task { try await service.stream(channel) }
        defer { channel.finishInput(); recognition.cancel() }
        for index in stride(from: 0, to: input.count, by: 4_000) {
            let end = min(input.count, index + 4_000)
            let deadline = start + Double(end) / 16_000
            try await Task.sleep(for: .seconds(max(0, deadline - HostClock.now)))
            if index < quietSamples { XCTAssertNil(firstDraft) }
            let count = end - index
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = buffer.frameCapacity
            input.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + index, count: count) }
            _ = try storage.append(buffer, startTime: start + Double(index) / 16_000)
        }
        let audio = RecordedAudio(segments: storage.seal())
        channel.finishInput()
        released = true
        let result = try await recognition.value
        XCTAssertTrue(result.covers(audio))
        XCTAssertGreaterThan(changes, 1)
        let delay = try XCTUnwrap(firstDraft) - Double(quietSamples) / 16_000
        XCTAssertGreaterThanOrEqual(delay, 0)
        XCTAssertLessThan(delay, 8, "Short dictations need a preview before release")
        print(String(format: "LIVE_PREVIEW firstDraftAfterSpeechStart=%.2fs distinctUpdates=%d finalWords=%d",
                     delay, changes, result.text.split(whereSeparator: { $0.isWhitespace }).count))
    }
}
