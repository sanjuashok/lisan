import Foundation

public struct ShortcutModifiers: OptionSet, Codable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let function = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let shift = Self(rawValue: 1 << 3)
    public static let command = Self(rawValue: 1 << 4)

    public static func modifier(for keyCode: UInt16) -> Self? {
        switch keyCode {
        case 63: return .function
        case 59, 62: return .control
        case 58, 61: return .option
        case 56, 60: return .shift
        case 54, 55: return .command
        default: return nil
        }
    }

    fileprivate var labels: [(name: String, badge: String)] {
        let labels: [(Self, String, String)] = [
            (.function, "Fn", "Fn"), (.control, "Control", "⌃"), (.option, "Option", "⌥"),
            (.shift, "Shift", "⇧"), (.command, "Command", "⌘")
        ]
        return labels.compactMap { contains($0.0) ? ($0.1, $0.2) : nil }
    }
}

public struct WakeShortcut: Codable, Hashable {
    public let modifiers: ShortcutModifiers
    public let keyCode: UInt16?
    public let keyLabel: String

    public init(modifiers: ShortcutModifiers, keyCode: UInt16? = nil, keyLabel: String = "") {
        self.modifiers = modifiers
        self.keyCode = keyCode
        self.keyLabel = keyLabel
    }

    public static let function = Self(modifiers: .function)
    public static let controlOptionSpace = Self(modifiers: [.control, .option], keyCode: 49, keyLabel: "Space")
    public var title: String {
        if self == .function { return "Fn / Globe" }
        return (modifiers.labels.map(\.name) + (keyCode == nil ? [] : [keyLabel])).joined(separator: "–")
    }
    public var badge: String {
        modifiers.labels.map(\.badge).joined() + (keyCode == nil ? "" : keyCode == 49 ? "␣" : keyLabel)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.modifiers == rhs.modifiers && lhs.keyCode == rhs.keyCode
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(modifiers)
        hasher.combine(keyCode)
    }

    public func conflicts(with other: Self) -> Bool {
        self == other ||
            (keyCode == nil && other.modifiers.isSuperset(of: modifiers)) ||
            (other.keyCode == nil && modifiers.isSuperset(of: other.modifiers))
    }

    private static func normalized(_ shortcuts: [Self]) -> [Self] {
        var result: [Self] = []
        for shortcut in shortcuts where !result.contains(where: { $0.conflicts(with: shortcut) }) {
            guard shortcut.modifiers.subtracting([.function, .control, .option, .shift, .command]).isEmpty,
                  shortcut.keyCode != 53, shortcut.keyCode != nil || !shortcut.modifiers.isEmpty else { continue }
            result.append(shortcut)
            if result.count == 2 { break }
        }
        return result.isEmpty ? [.function] : result
    }

    private static let storageKey = "wakeShortcuts"
    public static func load(from defaults: UserDefaults = .standard) -> [Self] {
        if let data = defaults.data(forKey: storageKey),
           let values = try? JSONDecoder().decode([Self].self, from: data) {
            return normalized(values)
        }
        return defaults.string(forKey: "shortcut") == "controlOptionSpace" ? [.controlOptionSpace] : [.function]
    }

    public static func save(_ shortcuts: [Self], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(normalized(shortcuts)) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

public enum WakeKeyEvent { case flagsChanged, keyDown, keyUp }

public struct ShortcutRecognizer {
    public private(set) var active: WakeShortcut?
    private var physicalFnDown = false
    public init() {}
    public mutating func reset() { self = Self() }

    public func physicalModifiers(_ modifiers: ShortcutModifiers) -> ShortcutModifiers {
        physicalFnDown ? modifiers.union(.function) : modifiers.subtracting(.function)
    }

    public mutating func receive(_ event: WakeKeyEvent, keyCode: UInt16, modifiers: ShortcutModifiers,
                                 isRepeat: Bool, shortcuts: [WakeShortcut], isActionKey: Bool = false) -> Bool? {
        // Navigation and function-row keys can report Fn without a physical Globe press.
        if event == .flagsChanged {
            if keyCode == 63 { physicalFnDown = modifiers.contains(.function) }
            if !modifiers.contains(.function) { physicalFnDown = false }
        }
        let flags = physicalModifiers(modifiers)
        if let active {
            if (event == .flagsChanged && !flags.isSuperset(of: active.modifiers)) ||
                (event == .keyUp && keyCode == active.keyCode) {
                self.active = nil
                return false
            }
            return nil
        }
        guard !isRepeat, let match = shortcuts.first(where: { shortcut in
            guard flags == shortcut.modifiers else { return false }
            if let key = shortcut.keyCode { return event == .keyDown && keyCode == key }
            // After a listener reconnect the action key can be the first delivered
            // event. Its flags still identify an exact modifier-only wake chord.
            if event == .keyDown && isActionKey { return true }
            guard event == .flagsChanged, let modifier = ShortcutModifiers.modifier(for: keyCode) else { return false }
            return flags.contains(modifier)
        }) else { return nil }
        active = match
        return true
    }
}
