/// An in-memory snapshot of the last dictation attempt. All fields are closed
/// enums so an error, transcript, device name, or application cannot leak into it.
struct DictationDiagnostic {
    static let noAttempt = """
    Lisan dictation diagnostic
    Shortcut: no attempt received since Lisan started
    """

    enum Microphone: String {
        case notReached = "not reached"
        case connecting
        case ready
        case reconnecting
        case recovered = "ready after reconnecting"
        case unavailable = "unavailable or interrupted"
    }

    enum Transcription: String {
        case notReached = "not reached"
        case running
        case finished
    }

    enum Destination: String {
        case notReached = "not reached"
        case editor = "editable field"
        case noEditableField = "no editable field → Notes"
        case noteChosen = "save as note → Notes"
        case noteFallback = "editor no longer accepted text → Notes"
    }

    enum Stage: String {
        case speechModel = "speech model setup"
        case microphone = "microphone capture"
        case transcription = "transcription"
        case cleanup = "text cleanup"
        case destinationCheck = "checking the destination"
        case editor = "inserting into the editable field"
        case noteWrite = "saving to SQLite"
    }

    enum Outcome: Equatable {
        case inProgress
        case shortcutTest
        case cancelled
        case noSpeech
        case failed(Stage)
        case inserted
        case pasteSent
        case noteSaved

        var description: String {
            switch self {
            case .inProgress: return "in progress"
            case .shortcutTest: return "shortcut test only; no recording"
            case .cancelled: return "cancelled"
            case .noSpeech: return "no speech captured"
            case .failed(let stage): return "failed during " + stage.rawValue
            case .inserted: return "text appeared in the editor"
            case .pasteSent: return "paste sent; editor result unconfirmed"
            case .noteSaved: return "SQLite note saved"
            }
        }
    }

    var microphone = Microphone.notReached
    var transcription = Transcription.notReached
    var destination = Destination.notReached
    var outcome = Outcome.inProgress

    mutating func cancelIfInProgress() {
        if outcome == .inProgress { outcome = .cancelled }
    }

    var report: String {
        """
        Lisan dictation diagnostic
        Shortcut: received
        Microphone: \(microphone.rawValue)
        Transcription: \(transcription.rawValue)
        Destination: \(destination.rawValue)
        Outcome: \(outcome.description)
        """
    }
}
