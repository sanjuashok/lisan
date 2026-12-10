import XCTest
@testable import VoiceBar

final class DictationDiagnosticTests: XCTestCase {
    func testNoAttemptDoesNotClaimTheMicrophoneFailed() {
        XCTAssertTrue(DictationDiagnostic.noAttempt.contains("no attempt received"))
        XCTAssertFalse(DictationDiagnostic.noAttempt.contains("failed"))
    }

    func testReportsARecoveredMicrophoneAndOneSQLiteOutcome() {
        var snapshot = DictationDiagnostic()
        snapshot.microphone = .recovered
        snapshot.transcription = .finished
        snapshot.destination = .noEditableField
        snapshot.outcome = .noteSaved
        snapshot.cancelIfInProgress()
        XCTAssertEqual(snapshot.report, """
        Lisan dictation diagnostic
        Shortcut: received
        Microphone: ready after reconnecting
        Transcription: finished
        Destination: no editable field → Notes
        Outcome: SQLite note saved
        """)
    }

    func testNamesTheFailureStageAndKeepsTheFallbackRoute() {
        var snapshot = DictationDiagnostic()
        snapshot.microphone = .ready
        snapshot.transcription = .finished
        snapshot.destination = .noteFallback
        snapshot.outcome = .failed(.noteWrite)
        snapshot.cancelIfInProgress()
        XCTAssertTrue(snapshot.report.contains("editor no longer accepted text → Notes"))
        XCTAssertTrue(snapshot.report.contains("failed during saving to SQLite"))
    }

    func testCancellingAnActiveAttemptKeepsTheLastCompletedStage() {
        var snapshot = DictationDiagnostic()
        snapshot.microphone = .connecting
        snapshot.cancelIfInProgress()
        XCTAssertTrue(snapshot.report.contains("Microphone: connecting"))
        XCTAssertTrue(snapshot.report.contains("Transcription: not reached"))
        XCTAssertTrue(snapshot.report.contains("Outcome: cancelled"))
    }
}
