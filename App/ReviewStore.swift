import Foundation
import SQLite3

enum StoreError: LocalizedError {
    case sqlite(String)
    case invalidRecord

    var errorDescription: String? {
        switch self {
        case .sqlite(let message): "SQLite: \(message)"
        case .invalidRecord: "学习记录格式有误，未覆盖现有进度。"
        }
    }
}

final class ReviewStore {
    private let db: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
                == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw StoreError.sqlite("无法打开进度数据库")
        }
        db = connection
        try execute("""
            CREATE TABLE IF NOT EXISTS review (
                id TEXT PRIMARY KEY NOT NULL,
                sentence_id TEXT NOT NULL,
                reviewed_ms INTEGER NOT NULL,
                rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 4)
            );
            """)
    }

    deinit { sqlite3_close(db) }

    static func local() throws -> ReviewStore {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
        let path = base.appendingPathComponent("SentenceIsle", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let name = ProcessInfo.processInfo.environment["SENTENCE_ISLE_TEST_DATABASE"] ?? "study"
        return try ReviewStore(url: path.appendingPathComponent("\(name).sqlite"))
    }

    func all() throws -> [ReviewEvent] {
        let query = try statement("SELECT id, sentence_id, reviewed_ms, rating FROM review ORDER BY reviewed_ms, id")
        defer { sqlite3_finalize(query) }
        var rows: [ReviewEvent] = []
        while true {
            switch sqlite3_step(query) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append(try read(query))
            default: throw lastError()
            }
        }
    }

    @discardableResult
    func merge(_ events: [ReviewEvent]) throws -> [ReviewEvent] {
        guard !events.isEmpty else { return [] }
        try execute("BEGIN IMMEDIATE")
        do {
            let command = try statement("INSERT INTO review VALUES (?, ?, ?, ?) ON CONFLICT(id) DO NOTHING")
            defer { sqlite3_finalize(command) }
            let lookup = try statement("SELECT id, sentence_id, reviewed_ms, rating FROM review WHERE id = ?")
            defer { sqlite3_finalize(lookup) }
            var inserted: [ReviewEvent] = []
            for event in events {
                guard event.isValid else { throw StoreError.invalidRecord }
                guard sqlite3_bind_text(command, 1, event.id, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(command, 2, event.sentenceID, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(command, 3, event.timestamp) == SQLITE_OK,
                      sqlite3_bind_int(command, 4, Int32(event.rating.rawValue)) == SQLITE_OK,
                      sqlite3_step(command) == SQLITE_DONE else { throw lastError() }
                let didInsert = sqlite3_changes(db) == 1
                guard sqlite3_reset(command) == SQLITE_OK else { throw lastError() }
                if didInsert {
                    inserted.append(event)
                } else {
                    guard sqlite3_bind_text(lookup, 1, event.id, -1, transient) == SQLITE_OK else {
                        throw lastError()
                    }
                    switch sqlite3_step(lookup) {
                    case SQLITE_ROW:
                        guard try read(lookup) == event else { throw StoreError.invalidRecord }
                    case SQLITE_DONE:
                        throw StoreError.invalidRecord
                    default:
                        throw lastError()
                    }
                    guard sqlite3_reset(lookup) == SQLITE_OK else { throw lastError() }
                }
            }
            try execute("COMMIT")
            return inserted
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func read(_ query: OpaquePointer) throws -> ReviewEvent {
        guard let id = sqlite3_column_text(query, 0), let sentence = sqlite3_column_text(query, 1),
              let rating = RecallRating(rawValue: Int(sqlite3_column_int(query, 3))) else {
            throw StoreError.invalidRecord
        }
        return ReviewEvent(id: String(cString: id), sentenceID: String(cString: sentence),
                           timestamp: sqlite3_column_int64(query, 2), rating: rating)
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { throw lastError() }
        return query
    }

    private func lastError() -> StoreError { .sqlite(String(cString: sqlite3_errmsg(db))) }
}
