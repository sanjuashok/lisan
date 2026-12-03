import AudioInputTap
import AVFAudio
import XCTest
@testable import VoiceBar

final class AudioCaptureTests: XCTestCase {
    private func makeBuffer(rate: Double, interleaved: Bool = false) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                                 channels: 2, interleaved: interleaved))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        buffer.frameLength = 2
        let channels = try XCTUnwrap(buffer.floatChannelData)
        channels[0][0] = 1
        channels[1][0] = 0
        channels[0][buffer.stride] = 0
        channels[1][buffer.stride] = -0.5
        return buffer
    }

    func testMicrophoneBuffersDetermineRateAndChannelLayout() throws {
        for (rate, interleaved) in [(16_000.0, false), (48_000.0, true)] {
            let storage = AudioStorage()
            _ = storage.append(try makeBuffer(rate: rate, interleaved: interleaved))
            let captured = try storage.snapshot()
            XCTAssertEqual(captured.sampleRate, rate)
            XCTAssertEqual(captured.samples, [0.5, -0.25])
            XCTAssertEqual(captured.duration, 2 / rate)
        }
    }

    func testMidRecordingRateChangeDiscardsUtterance() throws {
        let storage = AudioStorage()
        _ = storage.append(try makeBuffer(rate: 16_000))
        _ = storage.append(try makeBuffer(rate: 48_000))
        XCTAssertThrowsError(try storage.snapshot())
    }

    func testAudioFrameworkExceptionBecomesRecoverableError() {
        // Inject the same NSException mechanism as AVFAudio without opening a device.
        final class DisconnectedEngine: AVAudioEngine, @unchecked Sendable {
            override var inputNode: AVAudioInputNode {
                NSException(name: NSExceptionName("com.apple.coreaudio.avfaudio"),
                            reason: "Microphone disappeared during startup").raise()
                fatalError("NSException.raise() returned")
            }
        }
        XCTAssertThrowsError(try LisanMicrophone.start(DisconnectedEngine()) { _, _ in }) { error in
            XCTAssertEqual((error as NSError).domain, "app.lisan.mac.microphone")
        }
    }
}
