import Foundation
import Testing
@testable import NekoCore

private actor Events {
    private(set) var values: [ChatEvent] = []
    func add(_ value: ChatEvent) { values.append(value) }
}

@Suite(.timeLimit(.minutes(1)))
struct ProviderTests {
    private func fixture(_ script: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("claude-" + UUID().uuidString)
        try ("#!/bin/sh\nset -eu\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @Test func claudeReadsOnlyStdinAndStreamsFinalTextOnce() async throws {
        let url = try fixture(#"""
        case "$*" in *"質問"*|*"earlier"*) exit 1;; esac
        case "$*" in *"--no-session-persistence"*"--model sonnet"*) ;; *) exit 2;; esac
        case "$*" in *"--safe-mode --tools  --permission-mode dontAsk"*"--strict-mcp-config"*) ;; *) exit 3;; esac
        input=$(cat)
        case "$input" in *"earlier"*"quoted material"*"previous reply"*"質問"*) ;; *) exit 4;; esac
        echo '{"type":"system","session_id":"private"}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"private"}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"こ"}}}'
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"こ"}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"こんにちは"}'
        """#)
        defer { try? FileManager.default.removeItem(at: url) }
        let client = ClaudeClient(executable: url)
        let events = Events()
        let earlier = Exchange(question: Question("earlier", selection: "code"), answer: "previous reply", outcome: .complete)
        let request = ChatRequest(id: UUID(), threadID: nil, temporary: true, text: "質問", model: "sonnet", history: [earlier])
        try await client.send(request) { await events.add($0) }
        let text = await events.values.compactMap { event -> String? in
            guard case .delta(let text) = event else { Issue.record("Unexpected event"); return nil }
            return text
        }
        #expect(text.joined() == "こんにちは")
    }

    @Test func claudeErrorsDoNotBecomeAssistantText() throws {
        var stream = ClaudeStream()
        #expect(throws: ChatFailure.authentication) {
            try stream.receive(["type": "assistant", "error": "authentication_failed"])
        }
        #expect(throws: ChatFailure.rateLimited) {
            try stream.receive(["type": "result", "is_error": true, "result": "Rate limit exceeded"])
        }
        #expect(stream.answer.take() == nil)
        try stream.receive(["type": "stream_event", "event": ["type": "content_block_delta",
                            "delta": ["type": "text_delta", "text": "partial"]]])
        #expect(stream.answer.take() == .delta("partial"))
        try stream.receive(["type": "result", "subtype": "success", "result": "corrected"])
        #expect(stream.answer.take() == .replace("corrected"))
        #expect(stream.done)
    }

    @Test func interruptTerminatesTheTargetClaudeProcess() async throws {
        let url = try fixture(#"""
        cat >/dev/null
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"a"}}}'
        exec /bin/sleep 15
        """#)
        defer { try? FileManager.default.removeItem(at: url) }
        let client = ClaudeClient(executable: url)
        let request = ChatRequest(id: UUID(), threadID: nil, temporary: false, text: "prompt")
        await #expect(throws: ChatFailure.cancelled) {
            try await client.send(request) { _ in await client.interrupt(request.id) }
        }
        await client.shutdown()
    }

    @Test func ollamaRequiresValidPacketsAndAnExplicitEnd() throws {
        var stream = OllamaStream()
        #expect(try stream.receive(Data(#"{"message":{"content":"猫","thinking":"hidden"},"done":false}"#.utf8)) == "猫")
        #expect(!stream.done)
        #expect(throws: ChatFailure.unavailable) { try stream.receive(Data(#"{"error":"no model"}"#.utf8)) }
        #expect(throws: ChatFailure.protocolError) { try stream.receive(Data("{}".utf8)) }
        #expect(try stream.receive(Data(#"{"done":true}"#.utf8)) == "")
        #expect(stream.done)
    }

    #if os(macOS)
    @Test func ollamaPostsOrderedMessagesToLoopback() async throws {
        let prior = Exchange(question: Question("earlier"), answer: "reply", outcome: .complete)
        let stopped = Exchange(question: Question("omitted"), answer: "partial", outcome: .stopped)
        let request = ChatRequest(id: UUID(), threadID: nil, temporary: true, text: "again", model: "test:1b", history: [prior, stopped])
        let post = try OllamaClient.makeRequest(request)
        #expect(post.url?.absoluteString == "http://127.0.0.1:11434/api/chat")
        #expect(post.httpMethod == "POST")
        let data = try #require(post.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? RPCObject)
        #expect(body["model"] as? String == "test:1b")
        #expect(body["stream"] as? Bool == true)
        let turns = try #require(body["messages"] as? [[String: String]])
        #expect(turns.compactMap { $0["role"] } == ["user", "assistant", "user"])
        #expect(turns.compactMap { $0["content"] } == ["earlier", "reply", "again"])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OllamaFixture.self]
        let client = OllamaClient(session: URLSession(configuration: config))
        let events = Events()
        try await client.send(request) { await events.add($0) }
        #expect(await events.values == [.delta("日"), .delta("本語")])
        await client.shutdown()
        for name in ["test-cloud", "test:cloud"] {
            let remote = ChatRequest(id: UUID(), threadID: nil, temporary: false, text: "test", model: name)
            #expect(throws: ChatFailure.unavailable) { try OllamaClient.makeRequest(remote) }
        }
    }
    #endif
}

#if os(macOS)
private final class OllamaFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/x-ndjson"]
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let bytes = Data("""
        {"message":{"content":"日"},"done":false}
        {"message":{"content":"本語"},"done":true}

        """.utf8)
        for byte in bytes { client?.urlProtocol(self, didLoad: Data([byte])) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
#endif
