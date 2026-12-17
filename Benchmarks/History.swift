import CSQLite
import Foundation

@main
enum HistoryBenchmark {
    private static let scope = SavedScope.app("editor")

    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HistoryStore(url: directory.appendingPathComponent("history.sqlite"))
        print("SQLite", String(cString: sqlite3_libversion()))
        print("chats_per_app\tlookup\tpair\tfirst\tlist_ms\tsingle_ms")
        let oldest = UUID()
        for index in 1...5_000 {
            let id = index == 1 ? oldest : UUID()
            let question = Question("Go の defer はいつ実行される？ 🐈 \(index)")
            try await store.save(Exchange(question: question, answer: "At return.", outcome: .complete),
                                 in: id, scope: scope, threadID: "thread-\(index)")
            try await store.save(Exchange(question: Question("Translate \(index)"), answer: "翻訳", outcome: .complete),
                                 in: UUID(), scope: .app("browser"), threadID: nil)
            if [1, 100, 5_000].contains(index) {
                try await compare(store, count: index, id: nil, expected: id)
                try await compare(store, count: index, id: oldest, expected: oldest)
            }
        }
    }

    private static func compare(_ store: HistoryStore, count: Int, id: UUID?, expected: UUID) async throws {
        let lookup = id == nil ? "latest" : "oldest"
        func open(single: Bool) async throws -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            let item: HistoryItem?
            if single {
                item = try await store.item(in: scope, id: id)
            } else {
                let items = try await store.items(in: scope)
                item = if let id { items.first { $0.id == id } } else { items.first }
            }
            guard let item else { fatalError("Conversation not found") }
            let turns = try await store.exchanges(in: item.id, scope: scope)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            precondition(item.id == expected && item.threadID == "thread-\(id == nil ? count : 1)")
            precondition(turns.count == 1 && turns[0].question.text == item.title && turns[0].answer == "At return.")
            return elapsed
        }

        let warmups = 4
        for round in 1...(warmups + 32) {
            let singleFirst = round.isMultiple(of: 2)
            let first = try await open(single: singleFirst)
            let second = try await open(single: !singleFirst)
            guard round > warmups else { continue }
            let (list, single) = singleFirst ? (second, first) : (first, second)
            print(count, lookup, round - warmups, singleFirst ? "single" : "list", list, single, separator: "\t")
        }
    }
}
