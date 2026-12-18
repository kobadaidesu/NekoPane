import Foundation

public protocol AnswerProvider: Sendable {
    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws
    func interrupt(_ id: UUID) async
    func forget(threadID: String) async
}

@MainActor
public final class ChatSession: Identifiable {
    public enum Phase: Equatable, Sendable {
        case ready, waiting, streaming, stopping, failed(ChatFailure)
    }

    public enum Update {
        case began(Question)
        case delta(String)
        case replace(String)
        case state
        case finished
    }

    public let id: UUID
    public let context: ChatContext
    public var draft = ""
    public var selection: String?
    public var didUpdate: ((Update) -> Void)?
    public private(set) var phase = Phase.ready
    public private(set) var exchanges: [Exchange]
    public private(set) var threadID: String?
    public private(set) var saveFailed = false

    private let store: HistoryStore?
    private var active: (id: UUID, provider: any AnswerProvider)?
    private var ended = false
    private var deleting = false

    public var busy: Bool { active != nil }
    public var lastAnswer: String? {
        guard let answer = exchanges.last?.answer, !answer.isEmpty else { return nil }
        return answer
    }

    init(context: ChatContext, store: HistoryStore?, item: HistoryItem? = nil, exchanges: [Exchange] = []) {
        id = item?.id ?? UUID()
        self.context = context
        self.store = store
        self.threadID = context.service == .chatGPT ? item?.threadID : nil
        self.exchanges = exchanges
    }

    @discardableResult
    public func send(_ question: Question, via provider: any AnswerProvider, model: String? = nil) -> Task<Void, Never>? {
        guard !busy, !ended, !deleting, !question.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let turn = Exchange(question: question)
        active = (turn.id, provider)
        phase = .waiting
        exchanges.append(turn)
        draft = ""
        selection = nil
        didUpdate?(.began(question))

        let request = ChatRequest(
            id: turn.id, threadID: threadID, temporary: context.savedScope == nil,
            text: question.message, model: model,
            history: context.service == .chatGPT ? [] : exchanges.dropLast().filter { $0.outcome == .complete }
        )
        return Task { [self] in
            await saveLast()
            var failure: ChatFailure?
            do {
                guard !ended, phase != .stopping else { throw ChatFailure.cancelled }
                try await provider.send(request) { [weak self] event in
                    await self?.receive(event, for: request.id)
                }
                if lastAnswer == nil { failure = .protocolError }
            } catch {
                failure = error as? ChatFailure ?? .unknown
            }
            if ended {
                if let threadID { await provider.forget(threadID: threadID) }
                active = nil
                return
            }
            let stopped = failure == .cancelled || phase == .stopping
            exchanges[exchanges.count - 1].outcome = stopped ? .stopped : failure == nil ? .complete : .failed
            await saveLast()
            active = nil
            if let failure, !stopped {
                phase = .failed(failure)
            } else {
                phase = .ready
            }
            didUpdate?(.finished)
        }
    }

    public func stop() {
        guard let active, phase != .stopping, exchanges.last?.outcome == .generating else { return }
        phase = .stopping
        didUpdate?(.state)
        Task { await active.provider.interrupt(active.id) }
    }

    func delete(via provider: any AnswerProvider) async throws -> Bool {
        guard !deleting, !ended, !busy else { return false }
        deleting = true
        defer { deleting = false }
        if let scope = context.savedScope {
            guard let store else { throw HistoryError.corrupt }
            try await store.delete(id, scope: scope)
        }
        end(via: provider)
        return true
    }

    func end(via provider: any AnswerProvider) {
        ended = true
        didUpdate = nil
        draft = ""
        selection = nil
        if busy {
            stop()
        } else if let threadID {
            Task { await provider.forget(threadID: threadID) }
        }
        exchanges.removeAll()
    }

    private func receive(_ event: ChatEvent, for id: UUID) async {
        guard active?.id == id else { return }
        switch event {
        case .thread(let thread):
            guard context.service == .chatGPT else { return }
            threadID = thread
            if !ended { await saveLast() }
        case .delta(let chunk):
            guard !chunk.isEmpty, acceptingText else { return }
            phase = .streaming
            exchanges[exchanges.count - 1].answer.append(chunk)
            didUpdate?(.delta(chunk))
        case .replace(let full):
            guard acceptingText else { return }
            phase = .streaming
            exchanges[exchanges.count - 1].answer = full
            didUpdate?(.replace(full))
        }
    }

    private var acceptingText: Bool {
        !ended && phase != .stopping && exchanges.last?.outcome == .generating
    }

    private func saveLast() async {
        guard let scope = context.savedScope, let turn = exchanges.last else { return }
        guard let store else {
            saveFailed = true
            return
        }
        do {
            try await store.save(turn, in: id, scope: scope, threadID: threadID)
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }
}
