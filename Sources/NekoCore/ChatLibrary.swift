import Foundation

@MainActor
public final class ChatLibrary {
    public private(set) var current: ChatSession?
    public private(set) var loadFailed = false
    public var hasActiveTurns: Bool { cached.values.contains(where: \.busy) }
    public var hasTemporaryThread: Bool {
        cached.values.contains { $0.context.savedScope == nil && $0.threadID != nil }
    }

    public func checkServerChange() throws {
        guard !hasActiveTurns, !hasTemporaryThread else { throw ChatFailure.busy }
    }

    private let store: HistoryStore?
    private var selected: [ChatContext: UUID] = [:]
    private var cached: [UUID: ChatSession] = [:]
    private var recentlyVisited: [UUID] = []
    private var localOrder: [UUID] = []
    private var revision = 0

    public init(store: HistoryStore?) {
        self.store = store
    }

    @discardableResult
    public func open(_ context: ChatContext, id: UUID? = nil) async -> ChatSession? {
        revision &+= 1
        let ticket = revision
        let target = id ?? selected[context]
        loadFailed = false
        if let target, let hit = cached[target], hit.context == context { return select(hit) }
        if let scope = context.savedScope, let store {
            do {
                let item = try await store.item(in: scope, id: target)
                guard ticket == revision else { return nil }
                if id != nil, item == nil { return nil }
                if let item {
                    if let hit = cached[item.id], hit.context == context { return select(hit) }
                    let turns = try await store.exchanges(in: item.id, scope: scope)
                    guard ticket == revision else { return nil }
                    return select(ChatSession(context: context, store: store, item: item, exchanges: turns))
                }
            } catch {
                guard ticket == revision else { return nil }
                loadFailed = true
            }
        }
        return select(ChatSession(context: context, store: store))
    }

    @discardableResult
    public func newChat(in context: ChatContext) -> ChatSession {
        revision &+= 1
        loadFailed = false
        return select(ChatSession(context: context, store: store))
    }

    public func history() async throws -> [HistoryItem] {
        guard let current, let scope = current.context.savedScope, let store else { return [] }
        let saved = try await store.items(in: scope)
        guard self.current === current else { return [] }
        let ids = Set(saved.map(\.id))
        let drafts = localOrder.reversed().compactMap { id -> HistoryItem? in
            guard !ids.contains(id), let chat = cached[id], chat.context == current.context,
                  chat === current || !chat.draft.isEmpty || chat.selection != nil || !chat.exchanges.isEmpty
            else { return nil }
            let text = chat.exchanges.first?.question.text ?? chat.draft
            return HistoryItem(id: id, threadID: chat.threadID, title: String(text.prefix(100)))
        }
        return drafts + saved
    }

    @discardableResult
    public func navigate(older: Bool) async throws -> ChatSession? {
        guard let current else { return nil }
        let ticket = revision
        let items = try await history()
        guard ticket == revision, let index = items.firstIndex(where: { $0.id == current.id }) else { return nil }
        let next = index + (older ? 1 : -1)
        guard items.indices.contains(next) else { return nil }
        return await open(current.context, id: items[next].id)
    }

    public func deleteCurrent(ifMatching session: ChatSession, via provider: any AnswerProvider) async throws {
        guard current === session, !session.busy else { return }
        revision &+= 1
        if try await session.delete(via: provider) { remove(session) }
    }

    public func selectedChat(in context: ChatContext) -> ChatSession? {
        selected[context].flatMap { cached[$0] }
    }

    public func discardTemporary(via provider: any AnswerProvider, in context: ChatContext? = nil) {
        for session in Array(cached.values)
        where session.context.savedScope == nil && (context == nil || session.context == context) {
            session.end(via: provider)
            remove(session)
        }
    }

    private func remove(_ session: ChatSession) {
        if session === current { current = nil }
        if selected[session.context] == session.id { selected.removeValue(forKey: session.context) }
        cached.removeValue(forKey: session.id)
        recentlyVisited.removeAll { $0 == session.id }
        localOrder.removeAll { $0 == session.id }
    }

    public func trim(via provider: any AnswerProvider) {
        for id in recentlyVisited.dropLast(6) {
            guard let session = cached[id], session !== current, !session.busy, !session.saveFailed,
                  session.context.savedScope != nil, session.selection == nil, session.draft.isEmpty else { continue }
            session.end(via: provider)
            cached.removeValue(forKey: id)
            recentlyVisited.removeAll { $0 == id }
            localOrder.removeAll { $0 == id }
        }
    }

    public func newComparison(in context: ChatContext) -> ChatSession {
        let primary = current
        let second = newChat(in: context)
        current = primary
        return second
    }

    private func select(_ session: ChatSession) -> ChatSession {
        selected[session.context] = session.id
        if cached[session.id] == nil { localOrder.append(session.id) }
        cached[session.id] = session
        recentlyVisited.removeAll { $0 == session.id }
        recentlyVisited.append(session.id)
        current = session
        return session
    }
}
