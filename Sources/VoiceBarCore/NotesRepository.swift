import Foundation
import SQLite3

public enum NoteArchiveError: LocalizedError {
    case emptyText
    case database(String)

    public var errorDescription: String? {
        switch self {
        case .emptyText: return "There is no text to save."
        case .database(let message): return message
        }
    }
}

/// The actor owns the connection. Each mutation is a single SQLite statement,
/// except the first launch, which imports the legacy archive in one transaction.
public actor NotesRepository {
    private let databaseURL: URL
    private var connection: NotesConnection?

    public init(databaseURL: URL) { self.databaseURL = databaseURL }

    public func load() throws -> [VoiceNote] {
        let db = try database()
        return try db.statement("""
            SELECT id, text, captured_at, time_zone, timestamp FROM notes
            ORDER BY captured_at DESC, rowid DESC
            """) { statement in
            var notes: [VoiceNote] = []
            while try db.hasRow(statement) {
                func text(_ column: Int32) -> String {
                    let bytes = sqlite3_column_text(statement, column)
                    let length = Int(sqlite3_column_bytes(statement, column))
                    return String(decoding: UnsafeBufferPointer(start: bytes, count: length), as: UTF8.self)
                }
                guard let id = UUID(uuidString: text(0)) else {
                    throw NoteArchiveError.database("The database contains an invalid note ID.")
                }
                let capturedAt = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 2))
                notes.append(VoiceNote(id: id, text: text(1), capturedAt: capturedAt,
                                       timeZoneIdentifier: text(3), timestamp: text(4)))
            }
            return notes
        }
    }

    public func save(_ note: VoiceNote) throws {
        try Task.checkCancellation()
        guard !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NoteArchiveError.emptyText
        }
        let db = try database()
        try Task.checkCancellation()
        try db.insert(note, allowRetry: true)
    }

    public func delete(id: UUID) throws {
        let db = try database()
        try db.statement("DELETE FROM notes WHERE id = ?") { statement in
            try db.bind(id.uuidString, to: 1, in: statement)
            try db.check(sqlite3_step(statement), expecting: SQLITE_DONE)
        }
    }

    public func deleteAll() throws {
        try database().execute("DELETE FROM notes")
    }

    public func exportAll(to url: URL) throws {
        guard ["md", "markdown"].contains(url.pathExtension.lowercased()) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let markdown = try load().reversed().map(\.markdown).joined(separator: "\n")
        try Data(markdown.utf8).write(to: url, options: .atomic)
    }

    private func database() throws -> NotesConnection {
        if let connection { return connection }
        let directory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let db = try NotesConnection(url: databaseURL)
        try db.execute("BEGIN IMMEDIATE")
        do {
            let version = try db.statement("PRAGMA user_version") { statement in
                try db.check(sqlite3_step(statement), expecting: SQLITE_ROW)
                return sqlite3_column_int(statement, 0)
            }
            let archive = directory.appendingPathComponent("notes.json")
            var importedArchive = false
            switch version {
            case 0:
                try db.execute("""
                    CREATE TABLE notes (
                        id TEXT NOT NULL PRIMARY KEY, text TEXT NOT NULL, captured_at REAL NOT NULL,
                        time_zone TEXT NOT NULL, timestamp TEXT NOT NULL
                    )
                    """)
                do {
                    let legacy = try JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: archive))
                    // The old archive listed newest first, including notes with equal timestamps.
                    for note in legacy.reversed() { try db.insert(note) }
                    importedArchive = true
                } catch CocoaError.fileReadNoSuchFile {
                    // A fresh installation has no archive.
                }
                try db.execute("PRAGMA user_version = 1")
            case 1: break
            default: throw NoteArchiveError.database("These notes require a newer version of Lisan.")
            }
            try db.execute("COMMIT")
            // Only retire the app-owned archive after committing all its notes. If
            // cleanup fails, the schema version still prevents importing it twice.
            if importedArchive {
                do { try FileManager.default.removeItem(at: archive) }
                catch { NSLog("Lisan kept the migrated notes.json backup: %@", error.localizedDescription) }
            }
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
        connection = db
        return db
    }
}

private final class NotesConnection {
    private let handle: OpaquePointer

    init(url: URL) throws {
        var pointer: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let pointer else {
            let message = String(cString: sqlite3_errmsg(pointer))
            sqlite3_close(pointer)
            throw NoteArchiveError.database(message)
        }
        handle = pointer
        sqlite3_busy_timeout(handle, 5_000)
    }

    deinit { sqlite3_close(handle) }

    func check(_ result: Int32, expecting success: Int32 = SQLITE_OK) throws {
        guard result == success else {
            throw NoteArchiveError.database(String(cString: sqlite3_errmsg(handle)))
        }
    }

    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &pointer, nil))
        guard let pointer else { throw NoteArchiveError.database("Couldn’t prepare the notes query.") }
        defer { sqlite3_finalize(pointer) }
        return try body(pointer)
    }

    func hasRow(_ statement: OpaquePointer) throws -> Bool {
        let result = sqlite3_step(statement)
        if result == SQLITE_ROW { return true }
        try check(result, expecting: SQLITE_DONE)
        return false
    }

    func bind(_ value: String, to column: Int32, in statement: OpaquePointer) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        try check(sqlite3_bind_text64(statement, column, value, UInt64(value.utf8.count), transient, UInt8(SQLITE_UTF8)))
    }

    func insert(_ note: VoiceNote, allowRetry: Bool = false) throws {
        let sql = "INSERT INTO notes (id, text, captured_at, time_zone, timestamp) VALUES (?, ?, ?, ?, ?)"
        try statement(allowRetry ? sql + " ON CONFLICT(id) DO NOTHING" : sql) { statement in
            try bind(note.id.uuidString, to: 1, in: statement)
            try bind(note.text, to: 2, in: statement)
            try check(sqlite3_bind_double(statement, 3, note.capturedAt.timeIntervalSinceReferenceDate))
            try bind(note.timeZoneIdentifier, to: 4, in: statement)
            try bind(note.timestamp, to: 5, in: statement)
            try check(sqlite3_step(statement), expecting: SQLITE_DONE)
        }
    }
}
