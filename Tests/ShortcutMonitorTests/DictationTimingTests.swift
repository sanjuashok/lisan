import AVFoundation
import XCTest
@testable import VoiceBar

final class DictationTimingTests: XCTestCase {
    private func buffer(_ samples: [Float]) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        return buffer
    }

    func testEndpointUsesSampleClockAndExcludesTrailingSilence() throws {
        let input = AudioStorage()
        let samples = Array(repeating: Float(0.2), count: 3_200) + Array(repeating: 0, count: 4_800)
        _ = try input.append(buffer(samples), startTime: 100)
        XCTAssertEqual(try XCTUnwrap(input.seal().first?.lastVoiceTime), 100.2, accuracy: 0.011)
        let noClock = AudioStorage()
        _ = try noClock.append(buffer(samples))
        XCTAssertNil(noClock.seal().first?.lastVoiceTime)
    }

    func testOnlyCompleteStreamIncludingRemainderCanReplaceBatch() async throws {
        let live = LiveRecognition()
        let input = AudioStorage(live: live)
        _ = try input.append(buffer(Array(repeating: 0.1, count: 4_310)))
        let audio = RecordedAudio(segments: input.seal())
        live.finishInput()
        var sizes = [Int]()
        for await chunk in live.chunks { sizes.append(chunk.count) }
        XCTAssertEqual(sizes, [4_000, 310])
        let ok = LiveRecognition.Result(text: "test", samples: 4_310, windows: 1)
        XCTAssertTrue(ok.covers(audio))
        XCTAssertFalse(ok.covers(RecordedAudio(segments: audio.segments, reconnected: true)))
        XCTAssertFalse(LiveRecognition.Result(text: "test", samples: 4_000, windows: 1).covers(audio))
        XCTAssertFalse(LiveRecognition.Result(text: "test", samples: 4_310, windows: 0).covers(audio))
    }

    func testTimestampGapExcludesEndpointAndForcesBatchFallback() throws {
        let input = AudioStorage()
        let pcm = try buffer(Array(repeating: 0.2, count: 4_000))
        _ = try input.append(pcm, startTime: 120)
        _ = try input.append(pcm, startTime: 121)
        let audio = RecordedAudio(segments: input.seal())
        XCTAssertTrue(audio.discontinuous)
        XCTAssertNil(audio.lastVoiceTime)
        XCTAssertFalse(LiveRecognition.Result(text: "words", samples: 8_000, windows: 1).covers(audio))
    }

    @MainActor
    func testVerifiedPercentilesExcludeOtherEndpointsAndPersistLocally() throws {
        let suite = "lisan.timing.tests." + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let history = TimingHistory(defaults: settings)
        var timing = DictationTiming()
        timing.speechToRelease = 0.1
        timing.releaseToEditor = 0.5
        for outcome in [DictationTiming.Outcome.verified, .cancelled, .note, .dispatched] {
            timing.outcome = outcome
            history.append(timing)
        }
        let measured = TimingHistory(defaults: settings).records.compactMap(\.speechToEditor)
        XCTAssertEqual(measured, [0.6])
        XCTAssertNil(DictationTiming.interval(2, 1))
        XCTAssertEqual(TimingHistory.percentile([0.2, 0.4], 0.5) ?? 0, 0.3, accuracy: 1e-9)
        XCTAssertEqual(TimingHistory.percentile(Array(1...100).map(Double.init), 0.95), 95)
    }

    private func processCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    /// Runs only when explicitly supplied with a local mono, 16 kHz speech fixture.
    /// The release tail includes the last partial buffer and transcription finalization.
    func testOfflineRecognitionBenchmark() async throws {
        guard let path = ProcessInfo.processInfo.environment["LISAN_TIMING_FIXTURE"] else {
            throw XCTSkip("Set LISAN_TIMING_FIXTURE to run the real-time local benchmark.")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        guard file.length > 0, file.length <= 16_000 * 40 else {
            throw VoiceBarError("Use a speech fixture between one frame and 40 seconds.")
        }
        let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: source)
        XCTAssertEqual(source.format.sampleRate, 16_000)
        let fixture = Array(UnsafeBufferPointer(start: source.floatChannelData![0], count: Int(source.frameLength)))
        let service = SpeechService()
        try await service.prepare(allowDownload: false) { _ in }
        let runs = max(1, Int(ProcessInfo.processInfo.environment["LISAN_TIMING_RUNS"] ?? "") ?? 5)
        for repeats in [1, 3] {
            let samples = Array(Array(repeating: fixture, count: repeats).joined())
            for run in 0...runs {
                // Give both modes their own real-time capture. An immediate batch decode after
                // streaming would benefit from a just-used model and omit capture CPU.
                let firstIsLive = run.isMultiple(of: 2)
                let first = try await replay(samples, service: service, streaming: firstIsLive)
                let second = try await replay(samples, service: service, streaming: !firstIsLive)
                let batch = firstIsLive ? second : first
                let live = firstIsLive ? first : second
                let duration = Double(samples.count) / 16_000
                print("LISAN_BENCH repeats=\(repeats) run=\(run) audio=\(duration) batch=\(batch.tail) stream=\(live.tail) exact=\(batch.text == live.text)")
                print("LISAN_CPU candidate=\(live.cpu) batch=\(batch.cpu)")
                let reference = words(batch.text)
                let candidate = words(live.text)
                print("LISAN_QUALITY wordsMatch=\(reference == candidate) finalWordMatch=\(reference.last == candidate.last) referenceWords=\(reference.count) candidateWords=\(candidate.count)")
            }
        }
    }

    private func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private func replay(_ samples: [Float], service: SpeechService, streaming: Bool) async throws
        -> (text: String, tail: Double, cpu: Double) {
        let cpuStart = processCPUSeconds()
        let live = streaming ? LiveRecognition() : nil
        let storage = AudioStorage(live: live)
        let task = live.map { channel in Task { try await service.stream(channel) } }
        defer { live?.finishInput(); task?.cancel() }
        let start = HostClock.now
        for offset in stride(from: 0, to: samples.count, by: 4_000) {
            let end = min(offset + 4_000, samples.count)
            let due = start + Double(end) / 16_000
            try await Task.sleep(for: .seconds(max(0, due - HostClock.now)))
            _ = try storage.append(buffer(Array(samples[offset..<end])), startTime: start + Double(offset) / 16_000)
        }
        let release = HostClock.now
        let audio = RecordedAudio(segments: storage.seal())
        live?.finishInput()
        let result = try? await task?.value
        let text: String
        if let result {
            XCTAssertTrue(result.covers(audio))
            text = result.text
        } else {
            XCTAssertTrue(!streaming || samples.count < LiveRecognition.minimumSamples)
            text = try await service.transcribe(audio).text
        }
        return (text, HostClock.now - release, processCPUSeconds() - cpuStart)
    }
}
