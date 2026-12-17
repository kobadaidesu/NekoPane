import Foundation

final class LiveTurn {
    enum Phase {
        case preparing
        case starting
        case acknowledged(String)
        case active(String)
        case interrupting(String)
        case finished(Result<Void, ChatFailure>)
    }

    let id: UUID
    var threadID: String?
    var phase = Phase.preparing
    private var early = [(method: String, params: RPCObject)]()
    var cancelled = false
    var releaseWhenDone = false
    var output = AnswerBuffer()
    var terminal: Result<Void, ChatFailure>? {
        guard case .finished(let result) = phase else { return nil }
        return result
    }
    var waiter: CheckedContinuation<Void, Never>?
    var lastActivity = ContinuousClock.now
    var watchdog: Task<Void, Never>?

    init(_ request: ChatRequest) {
        id = request.id
        threadID = request.threadID
    }

    func checkActive() throws {
        if let terminal { try terminal.get() }
        if cancelled || Task.isCancelled { throw ChatFailure.cancelled }
    }

    func wake() {
        waiter?.resume()
        waiter = nil
    }

    func finish(_ result: Result<Void, ChatFailure>) {
        guard terminal == nil else { return }
        phase = .finished(result)
        watchdog?.cancel()
        wake()
    }

    func acknowledge(_ id: String) throws {
        guard case .starting = phase else { return }
        phase = .acknowledged(id)
        for event in early { try receive(event.method, params: event.params) }
        early.removeAll()
    }

    func receive(_ method: String, params: RPCObject) throws {
        let turnID: String
        switch phase {
        case .preparing, .finished: return
        case .starting:
            guard early.count < 128 else { throw ChatFailure.protocolError }
            early.append((method, params))
            return
        case .acknowledged(let id), .active(let id), .interrupting(let id): turnID = id
        }
        let turn = params["turn"] as? RPCObject
        guard (turn?["id"] as? String ?? params["turnId"] as? String) == turnID else { return }
        if !cancelled { lastActivity = .now }
        // turn/start can acknowledge before the server accepts turn/interrupt.
        if case .acknowledged = phase, method == "turn/started" || method == "item/agentMessage/delta" {
            phase = .active(turnID)
        }
        switch method {
        case "item/agentMessage/delta":
            guard let id = params["itemId"] as? String, let delta = params["delta"] as? String else {
                throw ChatFailure.protocolError
            }
            output.append(delta, item: id)
            wake()
        case "item/completed":
            if let item = params["item"] as? RPCObject { complete(item) }
        case "error":
            if params["willRetry"] as? Bool == false, let error = params["error"] as? RPCObject {
                finish(.failure(ChatFailure(server: error)))
            }
        case "turn/completed":
            for item in turn?["items"] as? [RPCObject] ?? [] { complete(item) }
            switch turn?["status"] as? String {
            case "interrupted": finish(.failure(.cancelled))
            case "failed": finish(.failure(ChatFailure(server: turn?["error"] as? RPCObject ?? [:])))
            case "completed": finish(output.isEmpty ? .failure(.protocolError) : .success(()))
            default: finish(.failure(.protocolError))
            }
        default: break
        }
    }

    private func complete(_ item: RPCObject) {
        guard item["type"] as? String == "agentMessage",
              let id = item["id"] as? String, let text = item["text"] as? String else { return }
        output.complete(text, item: id)
        wake()
    }
}
