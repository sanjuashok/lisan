import AppKit
import SwiftUI
import VoiceBarCore

struct WakeShortcutsView: View {
    @Binding var shortcuts: [WakeShortcut]
    let onRecordingChanged: (Bool) -> Void
    @State private var recording: Slot?
    private var colors = MaterialPalette()

    private struct Slot: Identifiable { let id: Int }

    init(shortcuts: Binding<[WakeShortcut]>, onRecordingChanged: @escaping (Bool) -> Void) {
        _shortcuts = shortcuts
        self.onRecordingChanged = onRecordingChanged
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(shortcuts.enumerated()), id: \.element) { index, shortcut in
                HStack {
                    Image(systemName: "keyboard").foregroundStyle(colors.primary)
                    Text(shortcut.title).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(colors.onContainer)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(colors.container, in: RoundedRectangle(cornerRadius: 6))
                    Spacer()
                    Button("Change…") { start(index) }
                        .accessibilityLabel("Change \(shortcut.title) shortcut")
                    if shortcuts.count > 1 {
                        Button(role: .destructive) { shortcuts.remove(at: index) } label: {
                            Image(systemName: "minus.circle").foregroundStyle(colors.secondary)
                        }
                        .buttonStyle(MaterialIconButtonStyle())
                        .accessibilityLabel("Remove \(shortcut.title) shortcut")
                    }
                }
            }
            if shortcuts.count < 2 { Button("Add shortcut…") { start(shortcuts.count) } }
            if let singleKey = shortcuts.first(where: { $0.keyCode != nil && $0.modifiers.isEmpty }) {
                Text("Holding \(singleKey.title) starts dictation anywhere while Lisan is enabled. Change it to a combination to type that key normally.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $recording, onDismiss: { onRecordingChanged(false) }) { slot in
            RecordingSheet(existing: shortcuts, index: slot.id, cancel: { recording = nil }) { chord in
                if slot.id < shortcuts.count { shortcuts[slot.id] = chord }
                else if shortcuts.count < 2 { shortcuts.append(chord) }
                recording = nil
            }
        }
        .onDisappear {
            if recording != nil { recording = nil; onRecordingChanged(false) }
        }
    }

    private func start(_ index: Int) {
        onRecordingChanged(true)
        recording = Slot(id: index)
    }
}

private struct RecordingSheet: View {
    let existing: [WakeShortcut]
    let index: Int
    let cancel: () -> Void
    let save: (WakeShortcut) -> Void
    @State private var preview = ""
    @State private var error = ""
    private var colors = MaterialPalette()

    init(existing: [WakeShortcut], index: Int, cancel: @escaping () -> Void, save: @escaping (WakeShortcut) -> Void) {
        self.existing = existing
        self.index = index
        self.cancel = cancel
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Record shortcut").font(.headline)
            Text("Press and release the keys you want to hold for dictation. Escape cancels.")
                .foregroundStyle(.secondary)
            Text(preview.isEmpty ? "Waiting for keys…" : preview)
                .font(.title3.monospaced()).frame(maxWidth: .infinity).padding(12)
                .background(colors.container, in: RoundedRectangle(cornerRadius: 8))
            if !error.isEmpty { Text(error).foregroundStyle(colors.error) }
            HStack { Spacer(); Button("Cancel", action: cancel) }
        }
        .padding(22).frame(width: 350)
        .foregroundStyle(colors.text)
        .buttonStyle(MaterialButtonStyle())
        .background(colors.surface)
        .background(KeyCaptureView(preview: { preview = $0; error = "" }, cancel: cancel) { chord in
            if let other = existing.indices.first(where: { $0 != index && existing[$0].conflicts(with: chord) }) {
                let previous = existing[other]
                error = previous == chord ? "That shortcut is already in use. Try another combination."
                    : "This overlaps with \(previous.title). One shortcut would start before the other. Try another combination."
                preview = ""
            } else { save(chord) }
        })
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in cancel() }
    }
}

struct KeyCaptureView: NSViewRepresentable {
    let preview: (String) -> Void
    let cancel: () -> Void
    let finish: (WakeShortcut) -> Void

    func makeNSView(context: Context) -> CaptureView { CaptureView() }
    func updateNSView(_ view: CaptureView, context: Context) { view.callbacks = self }
    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.stop() }

    final class CaptureView: NSView {
        var callbacks: KeyCaptureView?
        private var monitor: Any?
        private var candidate: WakeShortcut?
        private var keyReleased = false
        private var physicalFnDown = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow else { return event }
                self.record(event)
                return nil
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func record(_ event: NSEvent) {
            if event.type == .keyDown && event.keyCode == 53 { callbacks?.cancel(); return }
            var modifiers = ShortcutModifiers(event.modifierFlags)
            if event.type == .flagsChanged && event.keyCode == 63 { physicalFnDown = modifiers.contains(.function) }
            if !physicalFnDown { modifiers.remove(.function) }

            switch event.type {
            case .keyDown where !event.isARepeat && candidate?.keyCode == nil:
                candidate = WakeShortcut(modifiers: modifiers, keyCode: event.keyCode,
                                         keyLabel: ShortcutKeyName.label(for: event.keyCode))
                keyReleased = false
            case .keyUp where candidate?.keyCode == event.keyCode:
                keyReleased = true
            case .flagsChanged where candidate?.keyCode == nil:
                // Capture all modifiers before release, including a lone Fn / Globe press.
                if let modifier = ShortcutModifiers.modifier(for: event.keyCode), modifiers.contains(modifier),
                   !modifiers.isEmpty {
                    candidate = WakeShortcut(modifiers: modifiers)
                }
            default: break
            }
            guard let chord = candidate else { return }
            if modifiers.isEmpty && (chord.keyCode == nil || keyReleased) {
                candidate = nil
                keyReleased = false
                callbacks?.finish(chord)
            } else { callbacks?.preview(chord.title) }
        }
    }
}
