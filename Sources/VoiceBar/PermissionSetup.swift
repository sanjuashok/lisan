import Foundation

/// Permissions are evaluated for the running app, not for an arbitrary bundle on disk.
enum LisanPermission: String, CaseIterable, Identifiable {
    case microphone
    case accessibility
    case inputMonitoring

    var id: Self { self }

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        }
    }

    var explanation: String {
        switch self {
        case .microphone: "Record while you hold the dictation shortcut."
        case .accessibility: "Insert dictation at the cursor in other apps."
        case .inputMonitoring: "Receive shortcut keys while other apps are focused."
        }
    }

    var settingsURL: URL {
        let pane: String
        switch self {
        case .microphone: pane = "Privacy_Microphone"
        case .accessibility: pane = "Privacy_Accessibility"
        case .inputMonitoring: pane = "Privacy_ListenEvent"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    static func missing(microphoneGranted: Bool, accessibilityGranted: Bool,
                        needsInputMonitoring: Bool) -> [Self] {
        allCases.filter {
            switch $0 {
            case .microphone: !microphoneGranted
            case .accessibility: !accessibilityGranted
            case .inputMonitoring: needsInputMonitoring
            }
        }
    }
}
