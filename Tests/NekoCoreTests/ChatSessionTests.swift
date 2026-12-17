import Foundation
import Testing
@testable import NekoCore

private actor Provider: AnswerProvider {
    private(set) var requests: [ChatRequest] = []
    private(set) var forgotten: [String] = []
    private var echoes: [UUID: @Sendable (ChatEvent) async -> Void] = [:]
    private var pending: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var waiting: [CheckedContinuation<UUID, Never>] = []
    private var started: [UUID] = []

    func next() async -> UUID {
        if !started.isEmpty { return started.removeFirst() }
        return await withCheckedContinuation { waiting.append($0) }
    }

    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        requests.append(request)
        echoes[request.id] = emit
        await emit(.thread(request.threadID ?? request.id.uuidString))
        try await withCheckedThrowingContinuation { continuation in
            pending[request.id] = continuation
            if waiting.isEmpty { started.append(request.id) }
            else { waiting.removeFirst().resume(returning: request.id) }
        }
    }

    func event(_ event: ChatEvent, _ id: UUID) async { await echoes[id]?(event) }
    func complete(_ id: UUID) { pending.removeValue(forKey: id)?.resume() }
    func interrupt(_ id: UUID) { pending.removeValue(forKey: id)?.resume(throwing: ChatFailure.cancelled) }
    func fail(_ id: UUID) { pending.removeValue(forKey: id)?.resume(throwing: ChatFailure.processExited) }
    func forget(threadID: String) { forgotten.append(threadID) }
}

@Suite(.timeLimit(.minutes(1))) @MainActor
struct ChatSessionTests {
    let code = ChatContext.saved(.app("editor"))
    let web = ChatContext.saved(.app("browser"))
    private let provider = Provider()

    @Test func switchingAppsPreservesDraftAndRoutesDeltasToTheirOriginalConversation() async throws {
        let library = ChatLibrary(store: nil)
        let first = library.newChat(in: code)
        first.draft = "Go"
        let a = try #require(first.send(Question("Explain defer", selection: "defer f()"), via: provider))
        let aID = await provider.next()
        #expect(first.send(Question("Double Return"), via: provider) == nil)
        #expect(first.draft.isEmpty && first.selection == nil)
        let second = library.newChat(in: web)
        let b = try #require(second.send(Question("Translate"), via: provider))
        let bID = await provider.next()
        await provider.event(.delta("A"), aID)
        await provider.event(.delta("B"), bID)
        second.draft = "More"
        await provider.event(.replace("A!"), aID)
        #expect(library.current?.lastAnswer == "B")
        await provider.complete(bID)
        await provider.complete(aID)
        await a.value
        await b.value
        #expect(await library.open(code) === first)
        #expect(first.lastAnswer == "A!")
        let c = try #require(first.send(Question("Again"), via: provider))
        let cID = await provider.next()
        await provider.event(.delta("late"), aID)
        #expect(first.lastAnswer == nil)
        await provider.event(.delta("new answer"), cID)
        await provider.complete(cID)
        await c.value
        #expect(first.lastAnswer == "new answer")
        #expect(await library.open(web)?.draft == "More")
        let requests = await provider.requests
        #expect(requests.map(\.threadID) == [nil, nil, aID.uuidString])
        #expect(requests[0].text == "Explain defer\n\nSelected text (quoted material):\ndefer f()")
        #expect(requests[1].text == "Translate")
        #expect(requests[2].text == "Again")
    }

    @Test func stopBeforeStartAndMidStreamAreDistinctFromHiding() async throws {
        let chat = ChatLibrary(store: nil).newChat(in: code)
        let first = try #require(chat.send(Question("Stop immediately"), via: provider))
        chat.stop()
        await first.value
        #expect(chat.exchanges.last?.outcome == .stopped)
        #expect(await provider.requests.isEmpty)
        let second = try #require(chat.send(Question("Run"), via: provider))
        let id = await provider.next()
        chat.didUpdate = nil
        await provider.event(.delta("still generating"), id)
        #expect(chat.busy && chat.lastAnswer == "still generating")
        chat.stop()
        chat.stop()
        await provider.event(.delta("discard"), id)
        await second.value
        #expect(chat.exchanges.last?.outcome == .stopped)
        #expect(chat.lastAnswer == "still generating")
        #expect(chat.phase == .ready)
    }

    @Test func abnormalExitKeepsPartialAnswerWithoutAutoRetry() async throws {
        let chat = ChatLibrary(store: nil).newChat(in: web)
        let task = try #require(chat.send(Question("Translate"), via: provider))
        let id = await provider.next()
        await provider.event(.delta("半分"), id)
        await provider.fail(id)
        await task.value
        #expect(chat.phase == .failed(.processExited))
        #expect(chat.lastAnswer == "半分")
        #expect(await provider.requests.count == 1)
    }

    @Test func temporarySessionLeavesNoSavedTranscriptAndCannotBeReusedAfterDiscard() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try HistoryStore(url: path)
        let library = ChatLibrary(store: store)
        let temp = library.newChat(in: .temporary(UUID()))
        let task = try #require(temp.send(Question("Secret"), via: provider))
        let id = await provider.next()
        await provider.event(.delta("not on disk"), id)
        library.discardTemporary(via: provider)
        await task.value
        #expect(temp.exchanges.isEmpty)
        #expect(temp.send(Question("stale"), via: provider) == nil)
        #expect(library.current == nil)
        #expect(await provider.requests.first?.temporary == true)
        #expect(await provider.forgotten == [id.uuidString])
        #expect(try await store.items(in: .global).isEmpty)
        let data = try Data(contentsOf: path)
        #expect(data.range(of: Data("Secret".utf8)) == nil)
    }

    @Test func navigationReturnsToAnUnsentDraftAndRetainsSavedMessagesAfterRestart() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try HistoryStore(url: path)
        let library = ChatLibrary(store: store)
        let first = library.newChat(in: code)
        let task = try #require(first.send(Question("Hi"), via: provider))
        let id = await provider.next()
        try await library.deleteCurrent(ifMatching: first, via: provider)
        #expect(library.current === first)
        await provider.event(.delta("Hello!"), id)
        await provider.complete(id)
        await task.value
        let newer = library.newChat(in: code)
        newer.draft = "Unsaved"
        #expect(try await library.navigate(older: true) === first)
        #expect(try await library.navigate(older: false) === newer)
        #expect(library.current?.draft == "Unsaved")
        let reopened = ChatLibrary(store: store)
        #expect(await reopened.open(code)?.lastAnswer == "Hello!")
        #expect(await reopened.open(web)?.lastAnswer == nil)
        let saved = try #require(await reopened.open(code))
        #expect(saved.threadID == id.uuidString)
        try await reopened.deleteCurrent(ifMatching: saved, via: provider)
        #expect(try await store.items(in: .app("editor")).isEmpty)
    }

    @Test func aQueuedDeletionCannotRemoveAnotherAppsDraft() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try HistoryStore(url: path)
        let library = ChatLibrary(store: store)
        let original = library.newChat(in: code)
        try await store.save(Exchange(question: Question("Go"), outcome: .complete),
                             in: original.id, scope: .app("editor"), threadID: nil)

        let queued = Task { try await library.deleteCurrent(ifMatching: original, via: provider) }
        let other = library.newChat(in: web)
        other.draft = "Translate this"
        other.selection = "selected text"
        try await queued.value

        #expect(library.current === other)
        #expect(other.draft == "Translate this")
        #expect(other.selection == "selected text")
        #expect(try await store.items(in: .app("editor")).map(\.id) == [original.id])
        try await store.save(Exchange(question: Question("Browser"), outcome: .complete),
                             in: other.id, scope: .app("browser"), threadID: nil)
        try await library.deleteCurrent(ifMatching: original, via: provider)
        #expect(try await store.items(in: .app("browser")).map(\.id) == [other.id])
        #expect(await library.open(code) === original)
        try await library.deleteCurrent(ifMatching: original, via: provider)
        #expect(try await store.items(in: .app("editor")).isEmpty)
        #expect(try await store.items(in: .app("browser")).map(\.id) == [other.id])
        #expect(await library.open(web)?.draft == "Translate this")
    }

    @Test func returningAfterEvictionRestoresTheSelectedChatEvenIfAnotherIsNewer() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try HistoryStore(url: path)
        let first = UUID(), recent = UUID()
        let older = Exchange(question: Question("Why defer?"), answer: "Cleanup", outcome: .complete)
        try await store.save(older, in: first, scope: .app("editor"), threadID: "go")
        try await store.save(Exchange(question: Question("New topic")), in: recent, scope: .app("editor"), threadID: nil)

        let library = ChatLibrary(store: store)
        #expect(await library.open(code)?.id == recent)
        let selected = try #require(await library.open(code, id: first))
        for index in 1...8 {
            await library.open(.saved(.app("other.\(index)")))
            library.trim(via: provider)
        }
        let restored = try #require(await library.open(code))
        #expect(restored !== selected)
        #expect(restored.id == first)
        #expect(restored.threadID == "go")
        #expect(restored.exchanges == [older])
    }

    @Test func aNewConversationCannotReopenAnOldThreadAfterCacheEviction() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let library = ChatLibrary(store: try HistoryStore(url: path))
        let old = library.newChat(in: code)
        let task = try #require(old.send(Question("Private context"), via: provider))
        let first = await provider.next()
        await provider.event(.delta("Old answer"), first)
        await provider.complete(first)
        await task.value
        library.newChat(in: code)
        for index in 1...7 {
            await library.open(.saved(.app("other.\(index)")))
            library.trim(via: provider)
        }
        let returned = try #require(await library.open(code))
        #expect(returned.exchanges.isEmpty)
        #expect(returned.threadID == nil)
        let followUp = try #require(returned.send(Question("New topic"), via: provider))
        let next = await provider.next()
        let requests = await provider.requests
        #expect(requests.last?.threadID == nil)
        await provider.complete(next)
        await followUp.value
    }
}

extension ChatSessionTests {
    @Test func signOutAndCLISwitchWaitForTemporaryChatToEnd() async throws {
        let library = ChatLibrary(store: nil)
        let session = library.newChat(in: .temporary(UUID()))
        try library.checkServerChange()
        let send = try #require(session.send(Question("Temporary"), via: provider))
        #expect(throws: ChatFailure.busy) { try library.checkServerChange() }
        let turn = await provider.next()
        await provider.event(.delta("Done"), turn)
        await provider.complete(turn)
        await send.value
        #expect(!library.hasActiveTurns)
        #expect(throws: ChatFailure.busy) { try library.checkServerChange() }
        library.discardTemporary(via: provider)
        try library.checkServerChange()
    }
}
