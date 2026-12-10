import AppKit
import Combine
import VoiceBarCore

@MainActor
final class AppState: ObservableObject {
    let notes: NoteStore
    let shortcutActions: ShortcutActionStore
    private let defaults: UserDefaults
    @Published var selectedTab: AppTab = .notes
    @Published var savingAsNote = false
    @Published var canChooseNote = false

    init(notes: NoteStore? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.notes = notes ?? NoteStore()
        shortcutActions = ShortcutActionStore(defaults: defaults)
        timingHistory = TimingHistory(defaults: defaults)
        enabled = defaults.object(forKey: "enabled") as? Bool ?? true
        shortcuts = WakeShortcut.load(from: defaults)
        smartCleanup = defaults.object(forKey: "smartCleanup") as? Bool ?? true
        cleanupInstructions = defaults.string(forKey: "cleanupInstructions") ?? ""
        earlyCloudCleanup = defaults.bool(forKey: "earlyCloudCleanup")
    }

    @Published var phase: BarPhase = .idle
    @Published var liveTranscript = ""
    @Published var amplitude: Double = 0
    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "enabled") }
    }
    @Published var shortcuts: [WakeShortcut] {
        didSet { WakeShortcut.save(shortcuts, to: defaults) }
    }
    var shortcut: WakeShortcut { shortcuts.first ?? .function }
    @Published var activeShortcut: WakeShortcut?
    @Published var canSuppressGlobalKeys = false
    @Published var lastCleanupNotice: String?
    @Published var smartCleanup: Bool {
        didSet { defaults.set(smartCleanup, forKey: "smartCleanup") }
    }
    @Published var cleanupInstructions: String {
        didSet { defaults.set(cleanupInstructions, forKey: "cleanupInstructions") }
    }
    @Published var modelsReady = false
    @Published var preparing = false
    @Published var modelProgress: Double = 0
    @Published var modelSetupError: String?
    @Published var microphoneGranted = false
    @Published var accessibilityGranted = false
    @Published var inputMonitoringGranted = false
    @Published var permissionFeedback = ""
    @Published var restarting = false
    @Published var shortcutAvailable = false
    @Published var shortcutTestActive = false
    @Published var earlyCloudCleanup: Bool {
        didSet { defaults.set(earlyCloudCleanup, forKey: "earlyCloudCleanup") }
    }
    @Published var editorConfirmed = false
    let timingHistory: TimingHistory
    @Published var completionLabel = "Inserted"
    @Published var failureLabel = ""

    var usesRegularShortcutKeys: Bool {
        !shortcutActions.actions.isEmpty || shortcuts.contains { $0.keyCode != nil }
    }

    var missingPermissions: [LisanPermission] {
        LisanPermission.missing(microphoneGranted: microphoneGranted,
                                accessibilityGranted: accessibilityGranted,
                                needsInputMonitoring: needsInputMonitoring)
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
