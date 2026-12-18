import CSQLite
import Foundation

public enum HistoryError: Error, Equatable {
    case database(Int32)
    case scopeMismatch
    case corrupt
}

public actor HistoryStore {
    private let db: Database

    public init(url: URL) throws {
        db = try Database(url: url)
    }

    func item(in scope: SavedScope, id: UUID?) throws -> HistoryItem? {
        if let id {
            return try db.prepare("""
                SELECT id, thread_id, title FROM conversations WHERE id = ? AND scope = ?
                """, [id.uuidString, scope.key]).nextItem()
        }
        return try db.prepare("""
            SELECT id, thread_id, title FROM conversations
            WHERE scope = ? ORDER BY last_turn DESC LIMIT 1
            """, [scope.key]).nextItem()
    }

    public func items(in scope: SavedScope) throws -> [HistoryItem] {
        let statement = try db.prepare("""
            SELECT id, thread_id, title FROM conversations
            WHERE scope = ? ORDER BY last_turn DESC
            """, [scope.key])
        var items: [HistoryItem] = []
        while let item = try statement.nextItem() { items.append(item) }
        return items
    }

    public func exchanges(in id: UUID, scope: SavedScope) throws -> [Exchange] {
        let statement = try db.prepare("""
            SELECT t.id, question, selection, answer, outcome
            FROM turns AS t JOIN conversations AS c ON t.conversation = c.id
            WHERE c.id = ? AND c.scope = ? ORDER BY t.sequence
            """, [id.uuidString, scope.key])
        var records: [Exchange] = []
        while try statement.next() {
            guard let outcome = Outcome(rawValue: sqlite3_column_int(statement.handle, 4)) else {
                throw HistoryError.corrupt
            }
            records.append(try Exchange(
                id: statement.uuid(0),
                question: Question(statement.requiredText(1), selection: statement.text(2)),
                answer: statement.requiredText(3),
                outcome: outcome == .generating ? .interrupted : outcome
            ))
        }
        return records
    }

    public func save(_ turn: Exchange, in id: UUID, scope: SavedScope, threadID: String?) throws {
        try db.transaction {
            try db.execute("""
                INSERT INTO conversations (id, scope, thread_id, title) VALUES (?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET thread_id = COALESCE(excluded.thread_id, thread_id)
                WHERE scope = excluded.scope
                """, [id.uuidString, scope.key, threadID, String(turn.question.text.prefix(100))])
            guard db.didChange else { throw HistoryError.scopeMismatch }

            try db.execute("""
                INSERT INTO turns (id, conversation, question, selection, answer, outcome)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET answer = excluded.answer, outcome = excluded.outcome
                WHERE conversation = excluded.conversation
                """, [
                    turn.id.uuidString, id.uuidString, turn.question.text, turn.question.selection,
                    turn.answer, String(turn.outcome.rawValue)
                ])
            guard db.didChange else { throw HistoryError.scopeMismatch }
        }
    }

    public func delete(_ id: UUID, scope: SavedScope) throws {
        try db.execute("DELETE FROM conversations WHERE id = ? AND scope = ?", [id.uuidString, scope.key])
    }
}

private extension SavedScope {
    var key: String {
        // Preserve the original Codex keys so upgrades can reopen existing chats.
        let scope = bundleID.map { "app:" + $0 } ?? "global"
        return service == .chatGPT ? scope : service.rawValue + ":" + scope
    }
}

private final class Database {
    private let handle: OpaquePointer

    init(url: URL) throws {
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close_v2(connection)
            throw HistoryError.database(status)
        }
        handle = connection
        sqlite3_busy_timeout(connection, 2_000)
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA secure_delete = ON")
        try transaction {
            try execute("""
                CREATE TABLE IF NOT EXISTS conversations (
                    id TEXT PRIMARY KEY, scope TEXT NOT NULL, thread_id TEXT,
                    title TEXT NOT NULL, last_turn INTEGER NOT NULL DEFAULT 0
                )
                """)
            try execute("""
                CREATE INDEX IF NOT EXISTS history_by_scope ON conversations(scope, last_turn DESC)
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS turns (
                    sequence INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, conversation TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    question TEXT NOT NULL, selection TEXT, answer TEXT NOT NULL, outcome INTEGER NOT NULL
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS transcript ON turns(conversation)")
            try execute("""
                CREATE TRIGGER IF NOT EXISTS record_question AFTER INSERT ON turns BEGIN
                    UPDATE conversations SET last_turn = NEW.sequence WHERE id = NEW.conversation;
                END
                """)
        }
    }

    deinit { sqlite3_close_v2(handle) }

    var didChange: Bool { sqlite3_changes(handle) > 0 }

    func prepare(_ sql: String, _ values: [String?]) throws -> Statement {
        try Statement(db: handle, sql: sql, values: values)
    }

    func execute(_ sql: String, _ values: [String?] = []) throws {
        let statement = try prepare(sql, values)
        while try statement.next() {}
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

private final class Statement {
    let handle: OpaquePointer

    init(db: OpaquePointer, sql: String, values: [String?]) throws {
        var prepared: OpaquePointer?
        let status = sqlite3_prepare_v2(db, sql, -1, &prepared, nil)
        guard status == SQLITE_OK, let prepared else { throw HistoryError.database(status) }
        handle = prepared
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            let result: Int32
            if let value {
                let count = UInt64(value.utf8.count)
                result = value.withCString {
                    sqlite3_bind_text64(prepared, i, $0, count, copy, UInt8(SQLITE_UTF8))
                }
            } else {
                result = sqlite3_bind_null(prepared, i)
            }
            guard result == SQLITE_OK else { throw HistoryError.database(result) }
        }
    }

    deinit { sqlite3_finalize(handle) }

    func next() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_DONE: return false
        case SQLITE_ROW: return true
        case let code: throw HistoryError.database(code)
        }
    }

    func nextItem() throws -> HistoryItem? {
        guard try next() else { return nil }
        return try HistoryItem(id: uuid(0), threadID: text(1), title: requiredText(2))
    }

    func text(_ index: Int32) -> String? {
        guard let start = sqlite3_column_text(handle, index) else { return nil }
        let bytes = UnsafeBufferPointer(start: start, count: Int(sqlite3_column_bytes(handle, index)))
        return String(decoding: bytes, as: UTF8.self)
    }

    func requiredText(_ index: Int32) throws -> String {
        guard let value = text(index) else { throw HistoryError.corrupt }
        return value
    }

    func uuid(_ index: Int32) throws -> UUID {
        guard let id = UUID(uuidString: try requiredText(index)) else { throw HistoryError.corrupt }
        return id
    }
}
