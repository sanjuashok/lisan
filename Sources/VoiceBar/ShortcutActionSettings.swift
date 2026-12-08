import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceBarCore

struct ShortcutActionSettings: View {
    @ObservedObject var store: ShortcutActionStore
    let shortcuts: [WakeShortcut]
    private var heldKey: UInt16? {
        guard let key = shortcuts.first?.keyCode,
              shortcuts.allSatisfy({ $0.keyCode == key }) else { return nil }
        return key
    }
    @State private var editor: ActionEditorItem?
    @State private var errorMessage: String?
    private var colors = MaterialPalette()

    init(store: ShortcutActionStore, shortcuts: [WakeShortcut]) {
        self.store = store
        self.shortcuts = shortcuts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hold either dictation shortcut and press an action key to launch an app or run a shortcut from Apple Shortcuts. This discards the current dictation.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if store.actions.isEmpty {
                Text("No actions configured. Choose Add action, select a key and a destination, then click Save.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(store.actions) { action in
                HStack {
                    Text(ShortcutKeyName.label(for: action.keyCode))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(colors.onContainer)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(colors.container, in: RoundedRectangle(cornerRadius: 6))
                    Text(action.destination.title).lineLimit(1).help(action.destination.title)
                    Spacer()
                    Button("Edit") { editor = ActionEditorItem(action: action) }
                        .accessibilityLabel("Edit \(action.destination.title)")
                    Button {
                        do { try store.remove(keyCode: action.keyCode) }
                        catch { errorMessage = error.localizedDescription }
                    } label: { Image(systemName: "trash").foregroundStyle(colors.secondary) }
                        .buttonStyle(MaterialIconButtonStyle())
                        .help("Remove action").accessibilityLabel("Remove \(action.destination.title)")
                }
                if action.keyCode == heldKey {
                    Text("Choose another action key. This key is already held by your dictation shortcut.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { editor = ActionEditorItem(action: nil) } label: { Label("Add action", systemImage: "plus") }
            if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(colors.error) }
        }
        .sheet(item: $editor) { item in
            ShortcutActionEditor(store: store, action: item.action, heldKey: heldKey)
        }
    }
}

private struct ActionEditorItem: Identifiable {
    let id = UUID()
    let action: ShortcutAction?
}

private struct ShortcutActionEditor: View {
    enum Kind { case application, workflow }

    @ObservedObject var store: ShortcutActionStore
    @Environment(\.dismiss) private var dismiss
    let originalKey: UInt16?
    let heldKey: UInt16?
    @State private var keyCode: UInt16
    @State private var kind: Kind
    @State private var application: URL?
    @State private var workflowName: String
    @State private var saveError: String?
    @FocusState private var workflowFocused: Bool
    private var colors = MaterialPalette()

    init(store: ShortcutActionStore, action: ShortcutAction?, heldKey: UInt16?) {
        self.store = store
        self.heldKey = heldKey
        originalKey = action?.keyCode
        let inUse = Set(store.actions.map(\.keyCode))
        let firstFree = ([UInt16(1)] + ShortcutKeyName.printableKeys + ShortcutKeyName.navigationKeys +
                         ShortcutKeyName.functionKeys + ShortcutKeyName.keypadKeys).first { !inUse.contains($0) && $0 != heldKey }
        _keyCode = State(initialValue: action?.keyCode ?? firstFree ?? 1)
        switch action?.destination {
        case let .workflow(name):
            _kind = State(initialValue: .workflow)
            _workflowName = State(initialValue: name)
            _application = State(initialValue: nil)
        case let .application(url):
            _kind = State(initialValue: .application)
            _application = State(initialValue: url)
            _workflowName = State(initialValue: "")
        case nil:
            _kind = State(initialValue: .application)
            _application = State(initialValue: nil)
            _workflowName = State(initialValue: "")
        }
    }

    private var keyInUse: Bool { store.actions.contains { $0.keyCode == keyCode && $0.keyCode != originalKey } }
    private var trimmedName: String { workflowName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !keyInUse && keyCode != heldKey && (kind == .workflow ? !trimmedName.isEmpty : application != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(originalKey == nil ? "Add shortcut action" : "Edit shortcut action").font(.title2.bold())
            Picker("Action key", selection: $keyCode) {
                keyMenu("Typing keys", codes: ShortcutKeyName.printableKeys, sorted: true)
                keyMenu("Navigation", codes: ShortcutKeyName.navigationKeys)
                keyMenu("Function keys", codes: ShortcutKeyName.functionKeys)
                keyMenu("Keypad", codes: ShortcutKeyName.keypadKeys)
            }
            if keyInUse { Text("This key already has an action.").foregroundStyle(colors.error).font(.callout) }
            if keyCode == heldKey {
                Text("Choose an additional key you can press while holding your dictation shortcut.").font(.callout)
            }
            Picker("Action", selection: $kind) {
                Text("Open application").tag(Kind.application)
                Text("Run Apple Shortcut").tag(Kind.workflow)
            }
            if kind == .application {
                HStack {
                    if let application { Text(application.deletingPathExtension().lastPathComponent).lineLimit(1) }
                    Button(application == nil ? "Choose application…" : "Change application…") { chooseApplication() }
                }
            } else {
                TextField("Name in Apple Shortcuts", text: $workflowName)
                    .focused($workflowFocused)
                    .modifier(MaterialField(focused: workflowFocused))
            }
            if let saveError { Text(saveError).font(.callout).foregroundStyle(colors.error) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(MaterialButtonStyle(filled: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(22).frame(width: 400)
        .foregroundStyle(colors.text)
        .buttonStyle(MaterialButtonStyle())
        .background(colors.surface)
    }

    private func keyMenu(_ title: String, codes: [UInt16], sorted: Bool = false) -> some View {
        let keys = codes.map { (code: $0, label: ShortcutKeyName.label(for: $0)) }
        let ordered = sorted ? keys.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending } : keys
        return Section(title) {
            ForEach(ordered, id: \.code) { key in Text(key.label).tag(key.code) }
        }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = application?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        if panel.runModal() == .OK { application = panel.url }
    }

    private func save() {
        let destination: ShortcutAction.Destination
        switch kind {
        case .application:
            guard let application else { return }
            destination = .application(application)
        case .workflow: destination = .workflow(trimmedName)
        }
        do {
            try store.save(ShortcutAction(keyCode: keyCode, destination: destination), replacing: originalKey)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
