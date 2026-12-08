import AppKit
import Combine
import UniformTypeIdentifiers
import VoiceBarCore

@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [VoiceNote] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isExporting = false
    @Published private(set) var error: String?
    @Published private(set) var unsavedNote: VoiceNote?
    private let repository: NotesRepository?
    private var refreshGeneration = 0

    init(previewNotes: [VoiceNote]? = nil, databaseURL: URL? = nil) {
        if let previewNotes {
            notes = previewNotes
            repository = nil
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.lisan.mac", isDirectory: true)
            let repository = NotesRepository(databaseURL: databaseURL ?? support.appendingPathComponent("notes.sqlite"))
            self.repository = repository
            isLoading = true
            Task {
                await refresh(from: repository)
                isLoading = false
            }
        }
    }

    enum Delivery { case inserted(TextInsertion.Result), saved }

    func deliver(_ note: VoiceNote, insert: () async throws -> TextInsertion.Result?,
                 willSave: () -> Void = {}) async throws -> Delivery {
        do {
            if let result = try await insert() { return .inserted(result) }
        } catch TextInsertion.TargetError.focusChanged, TextInsertion.TargetError.pasteLeftTargetUnchanged {
            // Preserve the transcript locally without sending another paste.
        }
        try Task.checkCancellation()
        willSave()
        guard let repository else { throw VoiceBarError("Notes cannot be saved from a design preview.") }
        do {
            try await repository.save(note)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            unsavedNote = note
            self.error = "Couldn’t save this note. Copy its text from Notes before quitting. \(error.localizedDescription)"
            throw error
        }
        if unsavedNote?.id == note.id { unsavedNote = nil }
        error = nil
        await refresh(from: repository)
        return .saved
    }

    func delete(_ note: VoiceNote) async {
        guard let repository else {
            notes.removeAll { $0.id == note.id }
            return
        }
        do {
            try await repository.delete(id: note.id)
            error = nil
            await refresh(from: repository)
        } catch {
            self.error = "Couldn’t delete the note. \(error.localizedDescription)"
        }
    }

    func deleteAll() async {
        guard let repository else {
            notes = []
            return
        }
        do {
            try await repository.deleteAll()
            error = nil
            await refresh(from: repository)
        } catch {
            self.error = "Couldn’t delete your notes. \(error.localizedDescription)"
        }
    }

    func exportAll() async {
        guard let repository, !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        let panel = NSSavePanel()
        panel.title = "Export all notes"
        panel.prompt = "Export"
        panel.nameFieldStringValue = "Lisan Notes.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard await panel.begin() == .OK, let url = panel.url else { return }
        do {
            try await repository.exportAll(to: url)
            error = nil
        } catch {
            self.error = "Couldn’t export your notes. \(error.localizedDescription)"
        }
    }

    private func refresh(from repository: NotesRepository) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            let snapshot = try await repository.load()
            if generation == refreshGeneration { notes = snapshot }
        } catch {
            if generation == refreshGeneration { self.error = "Couldn’t load your notes. \(error.localizedDescription)" }
        }
    }
}
