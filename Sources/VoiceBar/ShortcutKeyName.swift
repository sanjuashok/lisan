import Carbon
import Foundation

enum ShortcutKeyName {
    // The shortcut listener uses physical key codes. Render printable keys with
    // the current keyboard layout so the labels also work on non-US keyboards.
    static func label(for keyCode: UInt16) -> String {
        if let special = specialKeys[keyCode] { return special }
        if let index = functionKeys.firstIndex(of: keyCode) { return "F\(index + 1)" }
        if let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let label = translate(keyCode, using: layout) { return label }
        if let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let label = translate(keyCode, using: layout) { return label }
        return "Key \(keyCode)"
    }

    static let printableKeys: [UInt16] = Array(0...35) + Array(37...47) + [50]
    static let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
                                         103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    static let navigationKeys: [UInt16] = [36, 48, 49, 51, 117, 115, 119, 116, 121, 123, 124, 125, 126]
    static let keypadKeys: [UInt16] = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 65, 67, 69, 75, 76, 78, 81, 71]

    private static let specialKeys: [UInt16: String] = [
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape",
        54: "⌘", 55: "⌘", 56: "⇧", 57: "Caps Lock", 58: "⌥", 59: "⌃", 60: "⇧", 61: "⌥", 62: "⌃", 63: "Fn",
        65: "Keypad .", 67: "Keypad ×", 69: "Keypad +", 71: "Keypad Clear", 75: "Keypad ÷",
        76: "Keypad Enter", 78: "Keypad −", 81: "Keypad =", 82: "Keypad 0", 83: "Keypad 1",
        84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6",
        89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9", 115: "Home", 116: "Page Up", 117: "Forward Delete",
        119: "End", 121: "Page Down", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    private static func translate(_ keyCode: UInt16, using source: TISInputSource) -> String? {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                                    characters.count, &length, &characters)
        guard status == noErr, length > 0 else { return nil }
        let label = String(utf16CodeUnits: characters, count: length)
        guard label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return label.uppercased()
    }
}
