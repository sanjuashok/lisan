import AppKit
import Combine
import UniformTypeIdentifiers
import VoiceBarCore

@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [VoiceNote] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isRetrying = false
    @Published private(set) var error: String?
    @Published private(set) var unsavedNote: VoiceNote?
    @Published private(set) var destinationPath: String
    private let repository: NotesRepository?
    private var refreshGeneration = 0

    static var defaultDestination: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notes", isDirectory: true).appendingPathComponent("Quick Notes.md")
    }
    var destination: URL { URL(fileURLWithPath: destinationPath) }
    var usesDefaultDestination: Bool { destination.standardizedFileURL == Self.defaultDestination.standardizedFileURL }
    var pendingCount: Int { notes.filter { !$0.exported }.count }

    init(previewNotes: [VoiceNote]? = nil, archiveURL: URL? = nil, destinationURL: URL? = nil) {
        destinationPath = destinationURL?.path ?? UserDefaults.standard.string(forKey: "notesDestinationPath") ?? Self.defaultDestination.path
        if let previewNotes {
            notes = previewNotes
            repository = nil
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.lisan.mac", isDirectory: true)
            let repository = NotesRepository(archiveURL: archiveURL ?? support.appendingPathComponent("notes.json"))
            self.repository = repository
            isLoading = true
            Task {
                defer { isLoading = false }
                do { try await refresh(from: repository) }
                catch { self.error = "Couldn’t load your notes: \(error.localizedDescription)" }
            }
        }
    }

    enum Delivery { case inserted(TextInsertion.Result), saved(NoteSaveResult) }

    func deliver(_ note: VoiceNote, insert: () async throws -> TextInsertion.Result?,
                 willSave: () -> Void = {}) async throws -> Delivery {
        do {
            if let result = try await insert() { return .inserted(result) }
        } catch TextInsertion.TargetError.focusChanged, TextInsertion.TargetError.pasteLeftTargetUnchanged {
            // Preserve the transcript locally without sending another paste.
        }
        try Task.checkCancellation()
        willSave()
        return .saved(try await save(note))
    }

    func save(_ note: VoiceNote) async throws -> NoteSaveResult {
        guard let repository else { throw VoiceBarError("Notes cannot be saved from a design preview.") }
        do {
            let result = try await repository.save(note, to: destination)
            try await refresh(from: repository)
            error = result.exportError.map { "Saved in Lisan. Couldn’t append to \(destination.lastPathComponent): \($0)" }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            unsavedNote = note
            self.error = "Couldn’t save this note. Copy its text from Notes before quitting. \(error.localizedDescription)"
            throw error
        }
    }

    func delete(_ note: VoiceNote) async {
        guard let repository else {
            notes.removeAll { $0.id == note.id }
            return
        }
        do {
            try await repository.delete(id: note.id)
            try await refresh(from: repository)
        } catch {
            self.error = "Couldn’t delete the note: \(error.localizedDescription)"
        }
    }

    func retryExports() {
        guard !isRetrying, let repository else { return }
        isRetrying = true
        Task {
            defer { isRetrying = false }
            do {
                let results = try await repository.retryPendingExports()
                try await refresh(from: repository)
                error = results.compactMap(\.exportError).first.map { "Couldn’t append a saved note: \($0)" }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func refresh(from repository: NotesRepository) async throws {
        // A save, delete, or retry can finish while an earlier refresh is suspended.
        refreshGeneration += 1
        let generation = refreshGeneration
        let snapshot = try await repository.load()
        if generation == refreshGeneration { notes = snapshot }
    }

    func chooseExistingFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose a notes file"
        panel.message = "New notes will be appended. Existing content stays intact."
        panel.prompt = "Use file"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.directoryURL = destination.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { setDestination(url) }
    }

    func chooseNewFile() {
        let panel = NSSavePanel()
        panel.title = "Choose where notes go"
        panel.message = "Lisan appends notes to this Markdown file. Existing content is never replaced."
        panel.prompt = "Use file"
        panel.nameFieldStringValue = "Quick Notes.md"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.directoryURL = destination.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { setDestination(url) }
    }

    func restoreDefault() {
        destinationPath = Self.defaultDestination.path
        UserDefaults.standard.removeObject(forKey: "notesDestinationPath")
    }

    private func setDestination(_ url: URL) {
        guard ["md", "markdown"].contains(url.pathExtension.lowercased()) else {
            error = "Choose a Markdown file ending in .md or .markdown."
            return
        }
        destinationPath = url.path
        UserDefaults.standard.set(destinationPath, forKey: "notesDestinationPath")
    }
}
