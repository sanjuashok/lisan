import Foundation
import VoiceBarCore

enum NotesTests {
    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lisan-notes-tests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("notes.sqlite")
        let archive = directory.appendingPathComponent("notes.json")
        let repository = NotesRepository(databaseURL: database)
        let winter = ISO8601DateFormatter().date(from: "2026-11-24T16:42:00Z")!
        let eastern = TimeZone(identifier: "America/New_York")!
        let first = VoiceNote(text: "Remember the idea.\nதமிழ் 👋", capturedAt: winter, timeZone: eastern)
        precondition(first.timestamp == "NOV 24, 2026 · 11:42 AM · EST", first.timestamp)
        let summer = VoiceNote(text: "Summer", capturedAt: ISO8601DateFormatter().date(from: "2026-07-24T16:42:00Z")!, timeZone: eastern)
        precondition(summer.timestamp == "JUL 24, 2026 · 12:42 PM · EDT")
        print("PASS: capture timestamps, DST, and Unicode")

        let oldFile = directory.appendingPathComponent("Quick Notes.md")
        let originalMarkdown = "# Old notebook\n\nPreviously deleted text and handwritten entries.\n"
        try originalMarkdown.write(to: oldFile, atomically: true, encoding: .utf8)
        func legacyRecord(_ note: VoiceNote, exported: Bool) -> [String: Any] {
            ["id": note.id.uuidString, "text": note.text, "capturedAt": note.capturedAt.timeIntervalSinceReferenceDate,
             "timeZoneIdentifier": note.timeZoneIdentifier, "timestamp": note.timestamp,
             "destinationPath": oldFile.path, "exported": exported]
        }
        let legacy = try JSONSerialization.data(withJSONObject: [legacyRecord(first, exported: false), legacyRecord(summer, exported: true)])
        try legacy.write(to: archive)
        let migrated = try await repository.load()
        precondition(migrated == [first, summer])
        precondition(!FileManager.default.fileExists(atPath: archive.path))
        let bytes = try Data(contentsOf: database)
        precondition(bytes.starts(with: Data("SQLite format 3\0".utf8)))
        print("PASS: pending and previously exported notes migrate with exact IDs and capture metadata")

        let second = VoiceNote(text: "Two 'quotes'\0and a newline\n", capturedAt: winter.addingTimeInterval(30))
        try await repository.save(second)
        try await repository.save(first)
        let reopened = NotesRepository(databaseURL: database)
        let loaded = try await reopened.load()
        precondition(loaded == [second, first, summer])
        let oldContents = try String(contentsOf: oldFile, encoding: .utf8)
        precondition(oldContents == originalMarkdown)
        print("PASS: database-only capture, restart, and retry without duplicates")

        let export = directory.appendingPathComponent("Export.md")
        try await repository.exportAll(to: export)
        try await repository.exportAll(to: export)
        let exported = try String(contentsOf: export, encoding: .utf8)
        precondition(exported == [summer, first, second].map(\.markdown).joined(separator: "\n"))
        let blocked = directory.appendingPathComponent("blocked.md")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        do {
            try await repository.exportAll(to: blocked)
            preconditionFailure("Writing over a directory must fail")
        } catch { /* Expected. */ }
        let afterFailure = try await reopened.load()
        precondition(afterFailure == loaded)
        print("PASS: chronological Markdown snapshot and export failure preserve all notes")

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                let writer = index.isMultiple(of: 2) ? repository : reopened
                group.addTask { try await writer.save(VoiceNote(text: "Concurrent \(index)")) }
            }
            try await group.waitForAll()
        }
        let concurrent = try await reopened.load()
        precondition(concurrent.count == 11)
        try await repository.delete(id: first.id)
        try await repository.delete(id: first.id)
        let deleted = try await reopened.load()
        precondition(deleted.count == 10 && !deleted.contains(first))
        print("PASS: concurrent saves and individual deletion")

        try await repository.deleteAll()
        // Even if a backup is restored, a completed upgrade must never revive deleted notes.
        try legacy.write(to: archive)
        let afterDelete = NotesRepository(databaseURL: database)
        let remaining = try await afterDelete.load()
        precondition(remaining.isEmpty)
        let snapshot = try String(contentsOf: export, encoding: .utf8)
        precondition(snapshot == exported)
        try await afterDelete.save(first)
        let newNotes = try await reopened.load()
        precondition(newNotes == [first])
        print("PASS: delete all survives restart, preserves exports, and allows fresh capture")

        let brokenDirectory = directory.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: brokenDirectory, withIntermediateDirectories: true)
        let badArchive = brokenDirectory.appendingPathComponent("notes.json")
        let corrupt = Data("invalid archive".utf8)
        try corrupt.write(to: badArchive)
        let broken = NotesRepository(databaseURL: brokenDirectory.appendingPathComponent("notes.sqlite"))
        do {
            try await broken.save(first)
            preconditionFailure("A corrupt archive must not be silently overwritten")
        } catch { /* Expected. */ }
        let untouched = try Data(contentsOf: badArchive)
        precondition(untouched == corrupt)
        // Force a failure after one row was inserted, then retry the entire import.
        let duplicateIDs = try JSONSerialization.data(withJSONObject: [legacyRecord(first, exported: true), legacyRecord(first, exported: false)])
        try duplicateIDs.write(to: badArchive)
        do {
            _ = try await broken.load()
            preconditionFailure("An ambiguous archive must be preserved")
        } catch NoteArchiveError.database { /* Expected. */ }
        let afterRollback = try Data(contentsOf: badArchive)
        precondition(afterRollback == duplicateIDs)
        try legacy.write(to: badArchive)
        let recovered = try await broken.load()
        precondition(recovered == migrated)
        print("PASS: failed migration rolls back and can be retried")

        let cancelledDatabase = directory.appendingPathComponent("cancelled/notes.sqlite")
        let cancelledRepository = NotesRepository(databaseURL: cancelledDatabase)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await cancelledRepository.save(first)
        }
        do {
            try await cancelled.value
            preconditionFailure("A cancelled capture must not create a note")
        } catch is CancellationError { /* Expected. */ }
        do {
            try await cancelledRepository.save(VoiceNote(text: " \n\t "))
            preconditionFailure("Empty transcripts must not create notes")
        } catch NoteArchiveError.emptyText { /* Expected. */ }
        precondition(!FileManager.default.fileExists(atPath: cancelledDatabase.path))
        print("PASS: cancelled captures and empty transcripts leave no notes or files")

        precondition(!TextInputFocus.isEditable(role: nil, canReplaceSelectedText: false, editable: nil, canSetValue: false))
        precondition(!TextInputFocus.isEditable(role: "AXWindow", canReplaceSelectedText: false, editable: nil, canSetValue: false))
        precondition(!TextInputFocus.isEditable(role: "AXButton", canReplaceSelectedText: false, editable: nil, canSetValue: true))
        precondition(!TextInputFocus.isEditable(role: "AXStaticText", canReplaceSelectedText: true, editable: nil, canSetValue: false))
        precondition(!TextInputFocus.isEditable(role: "AXTextArea", canReplaceSelectedText: true, editable: false, canSetValue: false))
        precondition(TextInputFocus.isEditable(role: "AXTextArea", canReplaceSelectedText: false, editable: nil, canSetValue: false))
        precondition(TextInputFocus.isEditable(role: "AXTextField", canReplaceSelectedText: false, editable: nil, canSetValue: false))
        precondition(TextInputFocus.isEditable(role: "AXGroup", canReplaceSelectedText: false, editable: true, canSetValue: false))
        precondition(TextInputFocus.isEditable(role: "AXGroup", canReplaceSelectedText: true, editable: nil, canSetValue: false))
        print("PASS: no-field note routing and partially exposed editor recognition")
        print("9 notes regression groups passed.")
    }
}
