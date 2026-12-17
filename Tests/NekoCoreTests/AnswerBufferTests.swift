import Testing
@testable import NekoCore

@Test func aFinalItemDoesNotRepeatTheStream() {
    var output = AnswerBuffer()
    output.append("よ", item: "one")
    output.append("よ", item: "one")
    #expect(output.take() == .delta("よよ"))
    output.complete("よよ", item: "one")
    output.complete("よよ", item: "one")
    output.append("stale", item: "one")
    #expect(output.take() == nil)
}

@Test func anAuthoritativeItemRepairsAnIncompleteStream() {
    var output = AnswerBuffer()
    output.append("Draft", item: "intro")
    #expect(output.take() == .delta("Draft"))
    output.complete("Final", item: "intro")
    output.append("例", item: "code")
    #expect(output.take() == .replace("Final\n\n例"))
    output.complete("例です", item: "code")
    #expect(output.take() == .delta("です"))
    output.complete("Summary", item: "last")
    #expect(output.take() == .delta("\n\nSummary"))
}

@Test func outputIsLosslessWhenTheConsumerIsSlow() {
    var output = AnswerBuffer()
    for _ in 0..<100_000 { output.append("あ", item: "id") }
    #expect(output.take() == .delta(String(repeating: "あ", count: 100_000)))
    #expect(output.take() == nil)
}

@Test func providerErrorsRemainTypedAndDoNotReturnRawMessages() {
    #expect(ChatFailure(server: ["codexErrorInfo": "usageLimitExceeded"]) == .rateLimited)
    #expect(ChatFailure(server: ["codexErrorInfo": ["responseStreamDisconnected": ["httpStatusCode": 401]]]) == .authentication)
    #expect(ChatFailure(server: ["codexErrorInfo": ["httpConnectionFailed": [:]]]) == .network)
    #expect(ChatFailure(server: ["code": -32601, "message": "sensitive detail"]) == .protocolError)
    #expect(ChatFailure(server: ["message": "sensitive detail"]) == .unknown)
}
