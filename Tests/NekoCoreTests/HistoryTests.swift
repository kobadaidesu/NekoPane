import CSQLite
import Foundation
import Testing
@testable import NekoCore

private let editor = SavedScope.app("com.microsoft.VSCode")
private let browser = SavedScope.app("com.apple.Safari")

private func withStore(_ run: (HistoryStore, URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("history.sqlite")
    try await run(HistoryStore(url: url), url)
}

@Test func roundTripAFullExchangeAndRestoreConversationsByApp() async throws {
    try await withStore { store, path in
        let id = UUID()
        let answer = String(repeating: "次の🌸\n", count: 25_000)
        var first = Exchange(question: Question("Go's defer とは？", selection: "a\u{0}b\n' OR 1 = 1"))
        try await store.save(first, in: id, scope: editor, threadID: nil)
        first.answer = answer
        first.outcome = .complete
        try await store.save(first, in: id, scope: editor, threadID: "codex-A")
        let next = Exchange(question: Question("もっと詳しく"), answer: "OK", outcome: .complete)
        try await store.save(next, in: id, scope: editor, threadID: "codex-A")
        try await store.save(Exchange(question: Question("Translate")), in: UUID(), scope: browser, threadID: nil)
        let reopened = try HistoryStore(url: path)
        #expect(try await reopened.items(in: .global).isEmpty)
        #expect(try await reopened.items(in: editor) == [
            HistoryItem(id: id, threadID: "codex-A", title: "Go's defer とは？")
        ])
        #expect(try await reopened.exchanges(in: id, scope: editor) == [first, next])
        #expect(try await reopened.exchanges(in: id, scope: browser).isEmpty)
    }
}

@Test func aDamagedHistoryEntryDoesNotBlockOpeningOtherConversations() async throws {
    try await withStore { store, path in
        let first = UUID(), recent = UUID(), other = UUID()
        let turn = Exchange(question: Question("Go"), answer: "defer", outcome: .complete)
        try await store.save(turn, in: first, scope: editor, threadID: "original")
        try await store.save(Exchange(question: Question("Read")), in: recent, scope: editor, threadID: "recent")
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open_v2(path.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let sql = """
            INSERT INTO conversations (id, scope, title)
            SELECT 'invalid', scope, title FROM conversations LIMIT 1
            """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        try await store.save(Exchange(question: Question("Translate")), in: other, scope: browser, threadID: nil)
        await #expect(throws: HistoryError.corrupt) { try await store.items(in: editor) }

        let library = await ChatLibrary(store: store)
        let latest = try #require(await library.open(.saved(editor)))
        #expect(await latest.id == recent)
        #expect(await latest.threadID == "recent")
        let earlier = try #require(await library.open(.saved(editor), id: first))
        #expect(await earlier.exchanges == [turn])
        #expect(await earlier.threadID == "original")
        #expect(await library.open(.saved(editor), id: other) == nil)
        #expect(await library.current === earlier)
        #expect(await !library.loadFailed)
    }
}

@Test func interruptedWriteIsNeverAnActiveTurnAfterRestart() async throws {
    try await withStore { store, path in
        let id = UUID()
        let turn = Exchange(question: Question("What happened?"), answer: "partial")
        try await store.save(turn, in: id, scope: .global, threadID: "thread")
        let recovered = try HistoryStore(url: path)
        let records = try await recovered.exchanges(in: id, scope: .global)
        #expect(records.count == 1)
        #expect(records.first?.outcome == .interrupted)
        #expect(records.first?.answer == "partial")
    }
}

@Test func savingTwiceDoesNotDuplicateOrMoveAnExchange() async throws {
    try await withStore { store, _ in
        let id = UUID(), other = UUID()
        let turn = Exchange(question: Question("Private code"), answer: "x", outcome: .complete)
        try await store.save(turn, in: id, scope: editor, threadID: "tid")
        try await store.save(turn, in: id, scope: editor, threadID: "tid")
        await #expect(throws: HistoryError.scopeMismatch) {
            try await store.save(turn, in: id, scope: browser, threadID: "foreign")
        }
        await #expect(throws: HistoryError.scopeMismatch) {
            try await store.save(turn, in: other, scope: editor, threadID: nil)
        }
        #expect(try await store.items(in: browser).isEmpty)
        #expect(try await store.items(in: editor).count == 1)
        #expect(try await store.exchanges(in: id, scope: editor) == [turn])
        try await store.delete(id, scope: browser)
        #expect(try await store.items(in: editor).first?.threadID == "tid")
        try await store.delete(id, scope: editor)
        #expect(try await store.items(in: editor).isEmpty)
        #expect(try await store.exchanges(in: id, scope: editor).isEmpty)
    }
}

@Test func newestQuestionDeterminesNavigationOrder() async throws {
    try await withStore { store, _ in
        let old = UUID(), new = UUID()
        var turn = Exchange(question: Question("old"))
        try await store.save(turn, in: old, scope: editor, threadID: nil)
        try await store.save(Exchange(question: Question("new")), in: new, scope: editor, threadID: nil)
        turn.outcome = .complete
        try await store.save(turn, in: old, scope: editor, threadID: "late")
        #expect(try await store.items(in: editor).map(\.id) == [new, old])
        try await store.save(Exchange(question: Question("Follow up")), in: old, scope: editor, threadID: "late")
        #expect(try await store.items(in: editor).map(\.id) == [old, new])
    }
}
