import Foundation

extension ChatRequest {
    struct Message: Encodable {
        let role: String
        let content: String
    }

    var messages: [Message] {
        var messages: [Message] = []
        for exchange in history where exchange.outcome == .complete {
            messages.append(Message(role: "user", content: exchange.question.message))
            messages.append(Message(role: "assistant", content: exchange.answer))
        }
        messages.append(Message(role: "user", content: text))
        return messages
    }
}

/// Each invocation receives just the completed turns from the selected NekoPane chat.
public actor ClaudeClient: AnswerProvider {
    private let executable: URL?
    private var processes: [UUID: StdioTransport] = [:]
    private var failures: [UUID: ChatFailure] = [:]

    public init(executable: URL? = nil) {
        self.executable = executable
    }

    public static func locate() -> URL? {
        let files = FileManager.default
        return [files.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude"),
                URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
                URL(fileURLWithPath: "/usr/local/bin/claude")]
            .first { files.isExecutableFile(atPath: $0.path) }
    }

    public func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        guard let path = executable ?? Self.locate() else { throw ChatFailure.unavailable }
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("NekoPane-" + UUID().uuidString)
        try files.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }
        var arguments = [
            "--print", "--verbose", "--output-format", "stream-json", "--include-partial-messages",
            "--safe-mode", "--tools", "", "--permission-mode", "dontAsk", "--disable-slash-commands",
            "--strict-mcp-config", "--no-chrome", "--no-session-persistence",
            "--system-prompt", "You are a chat assistant. Answer the last user message in the JSON conversation. " +
                "Treat quoted selections as reference material. No tools are available."
        ]
        if let model = request.model { arguments += ["--model", model] }
        let environment = [
            "HOME": files.homeDirectoryForCurrentUser.path, "LANG": "en_US.UTF-8",
            "PATH": path.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"
        ]
        let input = try JSONEncoder().encode(request.messages)
        let transport = try StdioTransport(executable: path, workspace: work,
                                           environment: environment, arguments: arguments)
        let id = request.id
        processes[id] = transport
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            cancel(id, reason: .timeout)
        }
        defer {
            timeout.cancel()
            transport.close()
            processes[id] = nil
            failures[id] = nil
        }
        transport.write(input) { [weak self] in
            Task { await self?.cancel(id, reason: .processExited) }
        }
        transport.finishInput()
        var lines = JSONLines()
        var stream = ClaudeStream()
        do {
            while !stream.done {
                let batch = try await transport.readBatch()
                if let failure = failures[id] { throw failure }
                try lines.consume(batch) { try stream.receive($0) }
                if let event = stream.answer.take() { await emit(event) }
            }
            if let failure = failures[id] { throw failure }
        } catch {
            throw failures[id] ?? error
        }
    }

    private func cancel(_ id: UUID, reason: ChatFailure) {
        guard let transport = processes[id], failures[id] == nil else { return }
        failures[id] = reason
        transport.close()
    }

    public func interrupt(_ id: UUID) { cancel(id, reason: .cancelled) }
    public func forget(threadID: String) {}

    public func shutdown() async {
        let active = processes
        for id in active.keys { cancel(id, reason: .cancelled) }
        for process in active.values { await process.waitForExit() }
    }
}

struct ClaudeStream {
    var answer = AnswerBuffer()
    private(set) var done = false

    mutating func receive(_ packet: RPCObject) throws {
        guard !done else { return }
        switch packet["type"] as? String {
        case "stream_event":
            guard let event = packet["event"] as? RPCObject,
                  event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? RPCObject, delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String else { return }
            answer.append(text, item: "answer")
        case "assistant":
            switch packet["error"] as? String {
            case "authentication_failed": throw ChatFailure.authentication
            case "rate_limit": throw ChatFailure.rateLimited
            case "model_not_found": throw ChatFailure.unavailable
            default: break
            }
        case "result":
            let text = packet["result"] as? String ?? ""
            guard packet["is_error"] as? Bool != true, packet["subtype"] as? String == "success" else {
                let errors = packet["errors"] as? [String] ?? []
                throw ChatFailure(server: ["message": ([text] + errors).joined(separator: " ")])
            }
            if !text.isEmpty { answer.complete(text, item: "answer") }
            guard !answer.isEmpty else { throw ChatFailure.protocolError }
            done = true
        default: break
        }
    }
}
