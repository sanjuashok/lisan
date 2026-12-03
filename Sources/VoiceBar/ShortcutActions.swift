import AppKit
import Combine

struct ShortcutAction: Codable, Equatable, Identifiable {
    enum Destination: Codable, Equatable {
        case application(URL)
        case workflow(String)

        var title: String {
            switch self {
            case let .application(url): return "Open \(url.deletingPathExtension().lastPathComponent)"
            case let .workflow(name): return "Run \(name)"
            }
        }
    }

    let keyCode: UInt16
    let destination: Destination
    var id: UInt16 { keyCode }
}

@MainActor
final class ShortcutActionStore: ObservableObject {
    @Published private(set) var actions: [ShortcutAction]
    private let defaults: UserDefaults
    private static let storageKey = "shortcutActions.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([ShortcutAction].self, from: data) {
            actions = saved
        } else {
            actions = []
        }
    }

    func save(_ action: ShortcutAction, replacing oldKey: UInt16?) throws {
        guard !actions.contains(where: { $0.keyCode == action.keyCode && $0.keyCode != oldKey }) else {
            throw VoiceBarError("That key already has an action. Choose another key.")
        }
        switch action.destination {
        case let .application(url):
            guard url.isFileURL, url.pathExtension.lowercased() == "app" else {
                throw VoiceBarError("Choose a Mac application.")
            }
        case let .workflow(name):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw VoiceBarError("Enter the name of a shortcut from the Shortcuts app.")
            }
        }
        var updated = actions
        if let oldKey, let index = updated.firstIndex(where: { $0.keyCode == oldKey }) {
            updated[index] = action
        } else {
            updated.append(action)
        }
        try persist(updated)
    }

    func remove(keyCode: UInt16) throws {
        try persist(actions.filter { $0.keyCode != keyCode })
    }

    private func persist(_ updated: [ShortcutAction]) throws {
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.storageKey)
        actions = updated
    }

    static func workflowURL(name: String) -> URL? {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        return components.url
    }

    func run(keyCode: UInt16) async throws {
        guard let action = actions.first(where: { $0.keyCode == keyCode }) else { return }
        switch action.destination {
        case let .application(url):
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw VoiceBarError("Couldn’t find \(url.lastPathComponent). Choose its current location in Shortcut Actions.")
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        case let .workflow(name):
            guard let url = Self.workflowURL(name: name), NSWorkspace.shared.open(url) else {
                throw VoiceBarError("Couldn’t open Shortcuts to run ‘\(name)’.")
            }
        }
    }
}
