import AVFoundation
import XCTest
@testable import VoiceBar

final class LivePreviewTests: XCTestCase {
    private func buffer(_ samples: [Float], rate: Double = 16_000) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }

    @MainActor
    func testPreviewRequiresSustainedActivityAndSupportsDeviceSampleRate() async throws {
        let published = expectation(description: "Voice preview")
        let live = LiveRecognition(onPreview: { text in
            XCTAssertEqual(text, "Hello")
            published.fulfill()
        })
        let storage = AudioStorage(live: live)
        let rate = 48_000.0
        _ = try storage.append(buffer(Array(repeating: 0, count: 48_000), rate: rate))
        XCTAssertNil(storage.previewSegment())
        let click = Array(repeating: Float(0.2), count: 480) + Array(repeating: Float.zero, count: 4_320)
        _ = try storage.append(buffer(click, rate: rate))
        XCTAssertNil(storage.previewSegment())

        let worker = Task {
            await live.preview?.run { clip in
                XCTAssertEqual(clip.sampleRate, rate)
                XCTAssertLessThanOrEqual(clip.duration, 8)
                return "Hello"
            }
        }
        _ = try storage.append(buffer(Array(repeating: 0.1, count: 38_400), rate: rate))
        await fulfillment(of: [published], timeout: 3)
        live.finishInput()
        await worker.value
    }

    @MainActor
    func testStoppedPreviewDiscardsInFlightText() async throws {
        let started = expectation(description: "Preview decoding")
        let live = LiveRecognition(onPreview: { _ in XCTFail("Published preview after the hold stopped") })
        let storage = AudioStorage(live: live)
        let (signal, finish) = AsyncStream<Void>.makeStream()
        let worker = Task {
            await live.preview?.run { _ in
                started.fulfill()
                for await _ in signal { break }
                return "Stale words"
            }
        }
        _ = try storage.append(buffer(Array(repeating: 0.1, count: 16_000)))
        await fulfillment(of: [started], timeout: 3)
        live.finishInput()
        finish.finish()
        await worker.value
    }
}
