import AppKit
import SwiftUI
import VoiceBarCore

struct LisanWindowView: View {
    @ObservedObject var state: AppState
    let controller: DictationController
    private var colors = MaterialPalette()

    init(state: AppState, controller: DictationController) {
        self.state = state
        self.controller = controller
    }

    var body: some View {
        HStack(spacing: 0) {
            LisanSidebar(selection: $state.selectedTab)
            Group {
                if state.selectedTab == .notes {
                    NotesView(store: state.notes, shortcut: state.shortcut)
                } else {
                    SettingsView(state: state, controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 580)
        .background(colors.surface)
        .foregroundStyle(colors.text)
        .tint(colors.primary)
    }
}

struct LisanSidebar: View {
    @Binding var selection: AppTab
    private var colors = MaterialPalette()

    init(selection: Binding<AppTab>) {
        _selection = selection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 10) {
                MaterialBrandMark(size: 36)
                Text("lisan").font(.system(size: 23, weight: .semibold)).tracking(-0.6)
            }
            .foregroundStyle(colors.text)
            .padding(.horizontal, 8).padding(.top, 8)

            VStack(spacing: 6) {
                ForEach(AppTab.allCases) { tab in
                    Button { selection = tab } label: { tabLabel(tab) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == tab ? .isSelected : [])
                }
            }
            Spacer()
        }
        .padding(16).frame(width: 180)
        .frame(maxHeight: .infinity)
        .background(colors.navigation)
    }

    private func tabLabel(_ tab: AppTab) -> some View {
        let selected = selection == tab
        return HStack(spacing: 10) {
            Image(systemName: selected ? tab.selectedIcon : tab.icon)
                .font(.system(size: 16)).frame(width: 22)
                .accessibilityHidden(true)
            Text(tab.rawValue).font(.system(size: 14, weight: .medium))
            Spacer()
        }
        .foregroundStyle(selected ? colors.onContainer : colors.secondary)
        .padding(.horizontal, 14).frame(height: 44)
        .background(selected ? colors.container : .clear, in: Capsule())
        .contentShape(Capsule())
    }
}

struct NotesView: View {
    @ObservedObject var store: NoteStore
    let shortcut: WakeShortcut
    @State private var noteToDelete: VoiceNote?
    private var colors = MaterialPalette()

    init(store: NoteStore, shortcut: WakeShortcut) {
        self.store = store
        self.shortcut = shortcut
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text("Notes").font(.system(size: 34, weight: .medium)).tracking(-0.6)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !store.notes.isEmpty {
                    Text("\(store.notes.count) \(store.notes.count == 1 ? "note" : "notes")")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(colors.secondary)
                }
            }
            .padding(.horizontal, 32).padding(.top, 32).padding(.bottom, 24)

            if store.isLoading {
                Spacer()
                ProgressView("Opening your notes…").frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let error = store.error {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(.system(size: 13)).foregroundStyle(colors.error)
                                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                                .background(colors.error.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }
                        if let unsaved = store.unsavedNote {
                            Text("Unsaved note").font(.system(size: 13, weight: .semibold)).foregroundStyle(colors.error)
                            NoteCard(note: unsaved)
                        }
                        if store.notes.isEmpty && store.unsavedNote == nil {
                            emptyState
                        } else {
                            LazyVStack(spacing: 14) {
                                ForEach(store.notes) { note in
                                    NoteCard(note: note, onDelete: { noteToDelete = note })
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 740).frame(maxWidth: .infinity)
                    .padding(.horizontal, 32).padding(.bottom, 26)
                }
            }
            HStack(spacing: 7) {
                Image(systemName: "waveform").foregroundStyle(colors.primary)
                Text("Hold \(shortcut.badge) when no text field is focused to capture a note.")
            }
            .font(.system(size: 12)).foregroundStyle(colors.secondary)
            .padding(.horizontal, 32).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(colors.divider).frame(height: 1) }
        }
        .foregroundStyle(colors.text)
        .background(colors.surface)
        .alert("Delete note?", isPresented: Binding(
            get: { noteToDelete != nil },
            set: { if !$0 { noteToDelete = nil } }
        ), presenting: noteToDelete) { note in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { await store.delete(note) }
            }
        } message: { _ in
            Text("This removes the note from Lisan. Any copy in your Markdown file is kept.")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "note.text")
                .font(.system(size: 28)).foregroundStyle(colors.onContainer)
                .frame(width: 64, height: 64)
                .background(colors.container, in: RoundedRectangle(cornerRadius: 20))
                .accessibilityHidden(true)
            Text("No notes yet")
                .font(.system(size: 25, weight: .medium)).tracking(-0.6).multilineTextAlignment(.center)
            Text("Select Note in the recording bar to save a dictation as a note.")
                .font(.system(size: 13)).foregroundStyle(colors.secondary)
                .lineSpacing(5).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 65)
    }
}

struct NoteCard: View {
    let note: VoiceNote
    var onDelete: (() -> Void)?
    @State private var copied = false
    private var colors = MaterialPalette()

    init(note: VoiceNote, onDelete: (() -> Void)? = nil) {
        self.note = note
        self.onDelete = onDelete
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Text(note.timestamp).font(.system(size: 12, weight: .medium)).tracking(0.2)
                    .foregroundStyle(colors.secondary).textSelection(.enabled)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(note.text, forType: .string)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? colors.primary : colors.secondary)
                }
                .buttonStyle(MaterialIconButtonStyle()).help(copied ? "Copied" : "Copy note")
                .accessibilityLabel(copied ? "Note copied" : "Copy note")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    if !Task.isCancelled { copied = false }
                }
                if let onDelete {
                    Button(action: onDelete) { Image(systemName: "trash").foregroundStyle(colors.secondary) }
                        .buttonStyle(MaterialIconButtonStyle())
                        .help("Delete note")
                        .accessibilityLabel("Delete note")
                }
            }
            Text(note.text).font(.system(size: 15)).lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 20)
        .background(colors.card, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct NoteDestinationSettings: View {
    @ObservedObject var store: NoteStore
    private var colors = MaterialPalette()

    init(store: NoteStore) {
        self.store = store
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.text").font(.system(size: 20)).foregroundStyle(colors.primary)
                VStack(alignment: .leading, spacing: 5) {
                    Text(store.destination.lastPathComponent).fontWeight(.medium)
                    Text((store.destinationPath as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Each note is appended with its local date, time, and time zone. A copy stays in Notes, even if you change files.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Menu {
                    Button("Use an existing Markdown file…") { store.chooseExistingFile() }
                    Button("Create a new Markdown file…") { store.chooseNewFile() }
                } label: {
                    Text("Choose file…").font(.system(size: 13, weight: .medium))
                        .foregroundStyle(colors.primary)
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(colors.surface, in: Capsule())
                .overlay { Capsule().strokeBorder(colors.outline).allowsHitTesting(false) }
                .fixedSize()
                if !store.usesDefaultDestination {
                    Button("Use default") { store.restoreDefault() }
                }
            }
            if let error = store.error {
                Text(error).font(.system(size: 12)).foregroundStyle(colors.error)
            }
            if store.pendingCount > 0 {
                Divider()
                Text("\(store.pendingCount) saved \(store.pendingCount == 1 ? "note is" : "notes are") waiting to be appended. Retry uses each note’s original file.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Button(store.isRetrying ? "Retrying…" : "Retry file writes") { store.retryExports() }
                    .disabled(store.isRetrying)
            }
        }
    }
}
