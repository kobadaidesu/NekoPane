import Foundation

struct OllamaStream {
    private(set) var done = false

    mutating func receive(_ data: Data) throws -> String {
        struct Packet: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message?
            let error: String?
            let done: Bool?
        }
        guard let packet = try? JSONDecoder().decode(Packet.self, from: data) else {
            throw ChatFailure.protocolError
        }
        guard packet.error == nil else { throw ChatFailure.unavailable }
        guard let finished = packet.done, finished || packet.message != nil else { throw ChatFailure.protocolError }
        done = finished
        return packet.message?.content ?? ""
    }
}

#if os(macOS)
private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public actor OllamaClient: AnswerProvider {
    public static let defaultModel = "qwen3:4b"
    private var tasks: [UUID: Task<Void, Error>] = [:]
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 600
        session = URLSession(configuration: configuration, delegate: LocalOnly(), delegateQueue: nil)
    }

    init(session: URLSession) { self.session = session }

    static func makeRequest(_ request: ChatRequest) throws -> URLRequest {
        struct Body: Encodable {
            let model: String
            let messages: [ChatRequest.Message]
            let stream = true
        }
        let model = (request.model ?? defaultModel).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, !model.lowercased().hasSuffix("-cloud"), !model.lowercased().hasSuffix(":cloud")
        else { throw ChatFailure.unavailable }
        var post = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONEncoder().encode(Body(model: model, messages: request.messages))
        return post
    }

    public func models() async throws -> [String] {
        struct Tags: Decodable {
            struct Model: Decodable { let name: String }
            let models: [Model]
        }
        let (data, response) = try await session.data(from: URL(string: "http://127.0.0.1:11434/api/tags")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ChatFailure.unavailable }
        return try JSONDecoder().decode(Tags.self, from: data).models.map(\.name).filter {
            !$0.lowercased().hasSuffix(":cloud") && !$0.lowercased().hasSuffix("-cloud")
        }
    }

    public func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        let post = try Self.makeRequest(request)
        let task = Task { [session] in
            let (bytes, response) = try await session.bytes(for: post)
            guard let http = response as? HTTPURLResponse else { throw ChatFailure.protocolError }
            guard http.statusCode == 200 else { throw ChatFailure.unavailable }
            var stream = OllamaStream()
            for try await line in bytes.lines {
                try Task.checkCancellation()
                if line.isEmpty { continue }
                let text = try stream.receive(Data(line.utf8))
                if !text.isEmpty { await emit(.delta(text)) }
                if stream.done { return }
            }
            throw ChatFailure.protocolError
        }
        tasks[request.id] = task
        defer { tasks[request.id] = nil }
        do {
            try await task.value
        } catch {
            if task.isCancelled { throw ChatFailure.cancelled }
            if let failure = error as? ChatFailure { throw failure }
            if (error as? URLError)?.code == .timedOut { throw ChatFailure.timeout }
            throw ChatFailure.network
        }
    }

    public func interrupt(_ id: UUID) { tasks[id]?.cancel() }
    public func forget(threadID: String) {}
    public func shutdown() {
        for task in tasks.values { task.cancel() }
        session.invalidateAndCancel()
    }
}
#endif
