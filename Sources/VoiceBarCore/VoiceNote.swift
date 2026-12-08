import Foundation

public struct VoiceNote: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let capturedAt: Date
    public let timeZoneIdentifier: String
    public let timestamp: String

    public init(id: UUID = UUID(), text: String, capturedAt: Date = Date(), timeZone: TimeZone = .current) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d, yyyy '·' h:mm a '·' z"
        self.init(id: id, text: text, capturedAt: capturedAt, timeZoneIdentifier: timeZone.identifier,
                  timestamp: formatter.string(from: capturedAt).uppercased())
    }

    init(id: UUID, text: String, capturedAt: Date, timeZoneIdentifier: String, timestamp: String) {
        self.id = id
        self.text = text
        self.capturedAt = capturedAt
        self.timeZoneIdentifier = timeZoneIdentifier
        self.timestamp = timestamp
    }

    public var markdown: String { "## \(timestamp)\n\n\(text)\n" }
}

/// A missing AX tree is not evidence of a text field. Accept partial editor
/// data when it still identifies an editor, without requiring a readable value.
public enum TextInputFocus {
    public static func isEditable(role: String?, canReplaceSelectedText: Bool, editable: Bool?, canSetValue: Bool) -> Bool {
        if editable == false { return false }
        if ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuItem", "AXStaticText"].contains(role ?? "") { return false }
        return editable == true || canSetValue || canReplaceSelectedText ||
            ["AXTextField", "AXTextArea", "AXComboBox"].contains(role ?? "")
    }
}
