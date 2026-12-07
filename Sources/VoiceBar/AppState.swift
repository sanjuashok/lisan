import AppKit
import Combine
import VoiceBarCore

@MainActor
final class AppState: ObservableObject {
    let notes: NoteStore
    let shortcutActions = ShortcutActionStore()
    @Published var selectedTab: AppTab = .notes
    @Published var savingAsNote = false
    @Published var canChooseNote = false

    init(notes: NoteStore? = nil) { self.notes = notes ?? NoteStore() }

    @Published var phase: BarPhase = .idle
    @Published var liveTranscript = ""
    @Published var amplitude: Double = 0
    @Published var enabled = UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "enabled") }
    }
    @Published var shortcuts = WakeShortcut.load() {
        didSet { WakeShortcut.save(shortcuts) }
    }
    var shortcut: WakeShortcut { shortcuts.first ?? .function }
    @Published var activeShortcut: WakeShortcut?
    @Published var canSuppressGlobalKeys = false
    @Published var lastCleanupNotice: String?
    @Published var smartCleanup = UserDefaults.standard.object(forKey: "smartCleanup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(smartCleanup, forKey: "smartCleanup") }
    }
    @Published var cleanupInstructions = UserDefaults.standard.string(forKey: "cleanupInstructions") ?? "" {
        didSet { UserDefaults.standard.set(cleanupInstructions, forKey: "cleanupInstructions") }
    }
    @Published var modelsReady = false
    @Published var preparing = false
    @Published var modelProgress: Double = 0
    @Published var status = "Set up local dictation in Settings."
    @Published var microphoneGranted = false
    @Published var accessibilityGranted = false
    @Published var inputMonitoringGranted = false
    @Published var permissionFeedback = ""
    @Published var restarting = false
    @Published var shortcutAvailable = false
    @Published var lastShortcutEvent = "No shortcut press detected yet."
    @Published var lastActionEvent = ""
    @Published var recentModifierEvents: [String] = []
    @Published var shortcutTestActive = false
    @Published var earlyCloudCleanup = UserDefaults.standard.bool(forKey: "earlyCloudCleanup") {
        didSet { UserDefaults.standard.set(earlyCloudCleanup, forKey: "earlyCloudCleanup") }
    }
    @Published var editorConfirmed = false
    let timingHistory = TimingHistory()
    @Published var streamDuringSpeech = UserDefaults.standard.object(forKey: "streamDuringSpeech") as? Bool ?? true {
        didSet { UserDefaults.standard.set(streamDuringSpeech, forKey: "streamDuringSpeech") }
    }
    @Published var completionLabel = "Inserted"
    @Published var failureLabel = ""

    var usesRegularShortcutKeys: Bool {
        !shortcutActions.actions.isEmpty || shortcuts.contains { $0.keyCode != nil }
    }

    var needsInputMonitoring: Bool {
        enabled && !inputMonitoringGranted && (!shortcutAvailable || usesRegularShortcutKeys)
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case notes = "Notes", settings = "Settings"
    var id: Self { self }
    var icon: String { self == .notes ? "doc" : "gearshape" }
    var selectedIcon: String { self == .notes ? "doc.fill" : "gearshape.fill" }
}

struct VoiceBarError: LocalizedError {
    let message: String
    let barLabel: String?
    init(_ message: String, barLabel: String? = nil) {
        self.message = message
        self.barLabel = barLabel
    }
    var errorDescription: String? { message }
}
