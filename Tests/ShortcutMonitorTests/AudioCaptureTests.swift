import AudioInputTap
import AVFoundation
import VoiceBarCore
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

    func testCaptureSessionPCMIsDeliveredToNoteRecording() throws {
        let pcm = try makeBuffer(rate: 16_000, interleaved: true)
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 16_000),
                                        presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        let status = CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false,
                                          makeDataReadyCallback: nil, refcon: nil,
                                          formatDescription: pcm.format.formatDescription, sampleCount: 2,
                                          sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                          sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        XCTAssertEqual(status, noErr)
        let buffer = try XCTUnwrap(sample)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil,
                        blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList), noErr)
        XCTAssertEqual(CMSampleBufferSetDataReady(buffer), noErr)
        let storage = AudioStorage()
        let receiver = MicrophoneSampleReceiver(storage: storage) { event in
            if case .failed(let error) = event { XCTFail(error.localizedDescription) }
        }
        receiver.receive(buffer)
        XCTAssertEqual(storage.seal().first?.samples, [0.5, -0.25])
    }

    @MainActor
    func testChangedCursorRoutesDictationToNotesAndMarkdown() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("archive/notes.json")
        let markdown = directory.appendingPathComponent("Documents/Notes/Quick Notes.md")
        let store = NoteStore(archiveURL: archive, destinationURL: markdown)
        let note = VoiceNote(text: "A local regression check.")
        let delivery = try await store.deliver(note, insert: { throw TextInsertion.TargetError.focusChanged })
        guard case .saved(let saved) = delivery else { return XCTFail("A stale cursor must route to Notes") }
        XCTAssertNil(saved.exportError)
        XCTAssertEqual(store.notes.map(\.id), [note.id])
        let reopened = try await NotesRepository(archiveURL: archive).load()
        XCTAssertEqual(reopened.map(\.text), [note.text])
        XCTAssertTrue(try String(contentsOf: markdown, encoding: .utf8).contains(note.text))
    }

    @MainActor
    func testSelectablePageAndUnchangedPasteEachSaveExactlyOneNote() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let markdown = directory.appendingPathComponent("Notes.md")
        let store = NoteStore(archiveURL: directory.appendingPathComponent("notes.json"), destinationURL: markdown)
        for role in ["AXGroup", "AXWebArea", "AXScrollArea", "AXWindow"] {
            XCTAssertFalse(TextInputFocus.isEditable(role: role, canReplaceSelectedText: false,
                                                     editable: nil, canSetValue: false))
        }
        var pasteAttempts = 0
        for (index, editable) in [false, true].enumerated() {
            let note = VoiceNote(text: "Fixture message \(index)")
            let delivery = try await store.deliver(note, insert: {
                guard TextInputFocus.isEditable(role: "AXGroup", canReplaceSelectedText: editable,
                                                editable: nil, canSetValue: false) else { return nil }
                pasteAttempts += 1
                throw TextInsertion.TargetError.pasteLeftTargetUnchanged
            })
            guard case .saved(let saved) = delivery else { return XCTFail("Missing note") }
            XCTAssertNil(saved.exportError)
            XCTAssertEqual(store.notes.filter { $0.id == note.id }.count, 1)
            let exported = try String(contentsOf: markdown, encoding: .utf8)
            XCTAssertEqual(exported.components(separatedBy: note.text).count, 2)
            XCTAssertEqual(pasteAttempts, index)
        }
    }

    @MainActor
    func testSuccessfulPasteAndSecureFieldErrorsDoNotFallBackToNotes() async throws {
        let store = NoteStore(previewNotes: [])
        let note = VoiceNote(text: "Fixture")
        let success = try await store.deliver(note, insert: { .pasteSent })
        guard case .inserted(.pasteSent) = success else { return XCTFail("An issued paste must not duplicate the note") }
        do {
            _ = try await store.deliver(note, insert: { throw VoiceBarError("Secure input") })
            XCTFail("Secure input must stop dictation")
        } catch let error as VoiceBarError { XCTAssertEqual(error.message, "Secure input") }
    }

    func testOpeningNotesKeepsCaptureAndPendingSaveAliveAndBarExpanded() {
        for phase: BarPhase in [.connecting, .listening, .microphoneInterrupted, .processing] {
            XCTAssertTrue(phase.expanded)
            XCTAssertTrue(phase.preservesNoteOnWindowOpen(savingAsNote: true))
            XCTAssertFalse(phase.preservesNoteOnWindowOpen(savingAsNote: false))
        }
        XCTAssertFalse(BarPhase.idle.expanded)
        XCTAssertFalse(BarPhase.idle.preservesNoteOnWindowOpen(savingAsNote: true))
    }

    func testMicrophoneBuffersDetermineRateAndChannelLayout() throws {
        for (rate, interleaved) in [(16_000.0, false), (48_000.0, true)] {
            let storage = AudioStorage()
            XCTAssertNotNil(try storage.append(makeBuffer(rate: rate, interleaved: interleaved)))
            let captured = try XCTUnwrap(storage.seal().first)
            XCTAssertEqual(captured.sampleRate, rate)
            XCTAssertEqual(captured.samples, [0.5, -0.25])
            XCTAssertEqual(captured.duration, 2 / rate)
        }
    }

    func testMidRecordingRateChangePreservesBothSegments() throws {
        let storage = AudioStorage()
        _ = try storage.append(makeBuffer(rate: 16_000))
        _ = try storage.append(makeBuffer(rate: 48_000))
        let audio = RecordedAudio(segments: storage.seal())
        XCTAssertEqual(audio.segments.map(\.sampleRate), [16_000, 48_000])
        XCTAssertEqual(audio.segments.map(\.samples), [[0.5, -0.25], [0.5, -0.25]])
        XCTAssertEqual(audio.duration, 2.0 / 16_000 + 2.0 / 48_000, accuracy: 0.000_001)
        XCTAssertNil(try storage.append(makeBuffer(rate: 48_000)))
    }

    @MainActor
    func testConfigurationChangeRecoversWithinSameHold() async throws {
        let backend = FakeMicrophone()
        let capture = AudioCapture(startEngine: backend.start, authorization: { .authorized })
        let firstBuffer = expectation(description: "first engine delivers audio")
        capture.onReady = { firstBuffer.fulfill() }
        try capture.start()
        try backend.attempts[0].send(makeBuffer(rate: 44_100))
        await fulfillment(of: [firstBuffer], timeout: 2)

        let reconnecting = expectation(description: "same hold reconnects")
        let restarted = expectation(description: "replacement engine starts")
        capture.onConnecting = { reconnecting.fulfill() }
        backend.onStart = { restarted.fulfill() }
        backend.attempts[0].report(.configurationChanged)
        await fulfillment(of: [reconnecting, restarted], timeout: 2, enforceOrder: true)
        XCTAssertEqual(backend.stopped, 1)

        let resumed = expectation(description: "replacement engine delivers audio")
        capture.onReady = { resumed.fulfill() }
        backend.attempts[0].report(.configurationChanged) // A late notification from the retired engine.
        try backend.attempts[1].send(makeBuffer(rate: 16_000))
        await fulfillment(of: [resumed], timeout: 2)
        let audio = try XCTUnwrap(capture.stop())
        XCTAssertEqual(audio.segments.map(\.sampleRate), [44_100, 16_000])
        XCTAssertEqual(backend.stopped, 2)
    }

    @MainActor
    func testStartupFailureRetriesAndWaitsForFirstBuffer() async throws {
        let backend = FakeMicrophone()
        let capture = AudioCapture(startEngine: backend.start, authorization: { .authorized })
        try capture.start()

        var ready = false
        capture.onReady = { ready = true }
        let restarted = expectation(description: "startup retried")
        backend.onStart = { restarted.fulfill() }
        backend.attempts[0].report(.failed(VoiceBarError("Audio connection changed")))
        await fulfillment(of: [restarted], timeout: 2)
        XCTAssertFalse(ready)

        let firstBuffer = expectation(description: "mic is ready when it sends audio")
        capture.onReady = { firstBuffer.fulfill() }
        try backend.attempts[1].send(makeBuffer(rate: 16_000))
        await fulfillment(of: [firstBuffer], timeout: 2)
        XCTAssertEqual(capture.stop()?.segments.first?.sampleRate, 16_000)
    }

    @MainActor
    func testReleaseDuringReconnectKeepsAudioAndCancelsPendingRetry() async throws {
        let backend = FakeMicrophone()
        let capture = AudioCapture(startEngine: backend.start, authorization: { .authorized })
        let firstBuffer = expectation(description: "engine delivers audio")
        capture.onReady = { firstBuffer.fulfill() }
        try capture.start()
        try backend.attempts[0].send(makeBuffer(rate: 16_000))
        await fulfillment(of: [firstBuffer], timeout: 2)

        // Release as soon as the reconnect state is presented, before opening a new engine.
        let released = expectation(description: "shortcut released")
        capture.onConnecting = {
            XCTAssertEqual(capture.stop()?.segments.first?.samples, [0.5, -0.25])
            released.fulfill()
        }
        backend.attempts[0].report(.configurationChanged)
        await fulfillment(of: [released], timeout: 2)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(backend.attempts.count, 1)
        XCTAssertNil(capture.stop())
    }

    @MainActor
    func testSlowBluetoothStartupKeepsTheSameEngine() async throws {
        let backend = FakeMicrophone()
        let capture = AudioCapture(startEngine: backend.start, authorization: { .authorized })
        try capture.start()
        defer { capture.cancel() }
        try await Task.sleep(for: .milliseconds(1350))
        XCTAssertEqual(backend.stopped, 0)
        let ready = expectation(description: "first buffer after slow startup")
        capture.onReady = { ready.fulfill() }
        try backend.attempts[0].send(makeBuffer(rate: 16_000))
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertEqual(backend.attempts.count, 1)
    }

    @MainActor
    func testPermissionGrantStartsOnlyTheHoldThatRequestedIt() async throws {
        let backend = FakeMicrophone()
        var answer: CheckedContinuation<Bool, Never>?
        let capture = AudioCapture(startEngine: backend.start, authorization: { .notDetermined }, requestAccess: {
            await withCheckedContinuation { answer = $0 }
        })
        for released in [true, false] {
            let prompted = expectation(description: "permission prompt")
            try capture.start()
            Task { @MainActor in prompted.fulfill() }
            await fulfillment(of: [prompted], timeout: 2)
            if released { _ = capture.stop() }
            try XCTUnwrap(answer).resume(returning: true)
            answer = nil
            let handled = expectation(description: "permission response")
            Task { @MainActor in handled.fulfill() }
            await fulfillment(of: [handled], timeout: 2)
            XCTAssertEqual(backend.attempts.count, released ? 0 : 1)
        }
        capture.cancel()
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

@MainActor
private final class FakeMicrophone {
    struct Attempt {
        let storage: AudioStorage
        let report: @Sendable (AudioEngineEvent) -> Void

        func send(_ buffer: AVAudioPCMBuffer) throws {
            if let update = try storage.append(buffer) { report(.input(update)) }
        }
    }

    private(set) var attempts: [Attempt] = []
    private(set) var stopped = 0
    var onStart: (() -> Void)?

    func start(_ storage: AudioStorage, _ report: @escaping @Sendable (AudioEngineEvent) -> Void) -> (() -> Void) {
        attempts.append(Attempt(storage: storage, report: report))
        onStart?()
        return { [weak self] in self?.stopped += 1 }
    }
}
