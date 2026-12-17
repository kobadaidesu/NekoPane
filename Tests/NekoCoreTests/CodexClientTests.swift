import Foundation
import Testing
@testable import NekoCore

private actor Transcript {
    var text = ""
    var thread: String?
    func append(_ event: ChatEvent) {
        switch event {
        case .thread(let id): thread = id
        case .delta(let value): text.append(value)
        case .replace(let value): text = value
        }
    }
}

private func question(_ text: String = "Hello", thread: String? = nil, temporary: Bool = false,
                      model: String? = nil) -> ChatRequest {
    ChatRequest(id: UUID(), threadID: thread, temporary: temporary, text: text, model: model)
}

private let realCLI = ProcessInfo.processInfo.environment["NEKOPANE_TEST_CODEX"]

@Test(.enabled(if: realCLI != nil)) func installedCodexUsesAnEmptyProfile() async throws {
    let fixture = try CodexFixture("")
    defer { fixture.remove() }
    let executable = URL(fileURLWithPath: try #require(realCLI))
    let client = CodexClient(executable: executable, home: fixture.profile.home)
    #expect(try await !client.isSignedIn())
    #expect(try await !client.models().isEmpty)
    await client.shutdown()
}

private func withClient(
    _ mode: String = "default",
    timeout: Duration = .seconds(5),
    operation: (CodexClient, URL) async throws -> Void
) async throws {
    let fixture = try CodexFixture(mode)
    defer { fixture.remove() }
    let client = CodexClient(executable: fixture.executable, home: fixture.profile.home,
                             rpcTimeout: timeout, turnTimeout: timeout)
    do {
        try await operation(client, fixture.profile.home)
        await client.shutdown()
    } catch {
        await client.shutdown()
        throw error
    }
}

private func ask(_ client: CodexClient, _ request: ChatRequest) async throws -> Transcript {
    let transcript = Transcript()
    try await client.send(request) { await transcript.append($0) }
    return transcript
}

@Test func managedLoginAndModelDiscovery() async throws {
    try await withClient { client, _ in
        #expect(try await client.startLogin().url.host == "auth.openai.com")
        let signedIn = try await client.isSignedIn()
        #expect(signedIn)
        #expect(try await client.models() == ["choice", "alternative"])
        try await client.logout()
    }
}

@Test(.timeLimit(.minutes(1))) func sessionLoginOutlivesIdleButNotAProcessRestart() async throws {
    let fixture = try CodexFixture("session")
    defer { fixture.remove() }
    let client = CodexClient(executable: fixture.executable, home: fixture.profile.home, storage: .ephemeral)
    #expect(try await !client.isSignedIn())
    let login = try await client.startLogin()
    var completion = login.completion.makeAsyncIterator()
    #expect(await completion.next() == true)
    #expect(await completion.next() == nil)
    await client.shutdownIfIdle()
    #expect(await client.isRunning)
    #expect(try await client.isSignedIn())
    #expect(try await ask(client, question()).text == "answer: Hello")
    await client.shutdown()
    #expect(try await !client.isSignedIn())
    await client.shutdownIfIdle()
    #expect(await !client.isRunning)
    let retry = try await client.startLogin()
    var retried = retry.completion.makeAsyncIterator()
    #expect(await retried.next() == true)
    try await client.logout()
    #expect(await !client.isRunning)
}

@Test(.timeLimit(.minutes(1)), arguments: ["pending", "callback-on-cancel"])
func browserDeadlineResolvesWithTheServer(_ mode: String) async throws {
    let fixture = try CodexFixture(mode)
    defer { fixture.remove() }
    let client = CodexClient(executable: fixture.executable, home: fixture.profile.home, storage: .ephemeral,
                             rpcTimeout: .seconds(5), turnTimeout: .seconds(5), loginTimeout: .milliseconds(100))
    let login = try await client.startLogin()
    var completion = login.completion.makeAsyncIterator()
    let result = await completion.next()
    if mode == "callback-on-cancel" {
        #expect(result == true)
        await client.shutdownIfIdle()
        #expect(await client.isRunning)
        #expect(try await client.isSignedIn())
    } else {
        #expect(result == nil)
        #expect(await !client.isRunning)
        #expect(try await !client.isSignedIn())
        _ = try await client.startLogin()
        await client.cancelLogin()
        #expect(await !client.isRunning)
    }
    #expect(await completion.next() == nil)
    await client.shutdown()
}

@Test(.timeLimit(.minutes(1))) func failedSaveEndsTheMatchingBrowserAttempt() async throws {
    try await withClient("persist-failed") { client, _ in
        let login = try await client.startLogin()
        var completion = login.completion.makeAsyncIterator()
        #expect(await completion.next() == false)
        #expect(await completion.next() == nil)
        #expect(try await !client.isSignedIn())
        await client.shutdownIfIdle()
        #expect(await !client.isRunning)
    }
}

@Test(arguments: ["keyring", "file", "auto"])
func sessionLoginRejectsEveryPersistentBackend(_ store: String) async throws {
    let fixture = try CodexFixture("override-" + store)
    defer { fixture.remove() }
    let client = CodexClient(executable: fixture.executable, home: fixture.profile.home, storage: .ephemeral)
    await #expect(throws: ChatFailure.protocolError) { try await client.startLogin() }
    await client.shutdown()
}

@Test func rejectsUnexpectedLoginDestinations() async throws {
    try await withClient("untrusted") { client, _ in
        await #expect(throws: ChatFailure.protocolError) { try await client.startLogin() }
    }
}

@Test func neverFallsBackToAnAPIKey() async throws {
    try await withClient("api") { client, _ in
        let signedIn = try await client.isSignedIn()
        #expect(!signedIn)
        await #expect(throws: ChatFailure.authentication) { try await ask(client, question()) }
    }
}

@Test(arguments: ["mcp", "unsafe"])
func rejectsUnsafeServerSettings(mode: String) async throws {
    try await withClient(mode) { client, _ in
        await #expect(throws: ChatFailure.protocolError) { try await ask(client, question()) }
    }
}

@Test func onlyExplicitlyIdentifiedSavedThreadsCanResume() async throws {
    try await withClient { client, _ in
        let original = try await ask(client, question("日本語", model: "alternative"))
        let thread = try #require(await original.thread)
        #expect(await original.text == "answer: 日本語")
        await client.shutdown()
        let next = try await ask(client, question("next", thread: thread))
        #expect(await next.thread == thread)
        #expect(await next.text == "answer: next")
        await #expect(throws: ChatFailure.resumeFailed) {
            try await ask(client, question(thread: "missing"))
        }
        await #expect(throws: ChatFailure.resumeFailed) {
            try await ask(client, question(thread: thread, temporary: true))
        }
    }
}

@Test(arguments: ["default", "closed"])
func aDelayedTrimCannotCancelAReopenedSavedChat(mode: String) async throws {
    try await withClient(mode) { client, _ in
        let original = try await ask(client, question())
        let thread = try #require(await original.thread)
        let reopened = Transcript()
        if mode == "closed" { await client.forget(threadID: thread) }
        try await client.send(question("reopened", thread: thread)) { event in
            await reopened.append(event)
            if mode == "default", case .thread = event { await client.forget(threadID: thread) }
        }
        #expect(await reopened.text == "answer: reopened")
        await client.forget(threadID: thread)
        let resumed = try await ask(client, question("again", thread: thread))
        #expect(await resumed.text == "answer: again")
    }
}

@Test func closingTheCurrentThreadBeforeItsReplyKeepsTheFailure() async throws {
    try await withClient { client, _ in
        await #expect(throws: ChatFailure.resumeFailed) {
            try await ask(client, question("closed-during-start"))
        }
    }
}

@Test func temporaryThreadsStayInMemoryAndCannotResumeAfterForget() async throws {
    try await withClient { client, _ in
        let first = try await ask(client, question(temporary: true))
        let thread = try #require(await first.thread)
        let next = try await ask(client, question("follow-up", thread: thread, temporary: true))
        #expect(await next.text == "answer: follow-up")
        await client.forget(threadID: thread)
        await #expect(throws: ChatFailure.resumeFailed) {
            try await ask(client, question(thread: thread, temporary: true))
        }
    }
}

@Test func interleavedTurnsAndOutOfOrderResponsesStayIsolated() async throws {
    try await withClient { client, _ in
        async let one = ask(client, question("first"))
        async let two = ask(client, question("second"))
        let (first, second) = try await (one, two)
        #expect(await first.text == "first answer")
        #expect(await second.text == "second answer")
        let a = await first.thread
        #expect(await second.thread != a)
    }
}

@Test func stopDuringStartupOnlyInterruptsWhenTheTurnIsActive() async throws {
    try await withClient { client, home in
        let request = question("hold-before-start", thread: "saved")
        let task = Task { try await ask(client, request) }
        let marker = home.appendingPathComponent("waiting")
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !FileManager.default.fileExists(atPath: marker.path) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        await #expect(throws: ChatFailure.busy) { try await ask(client, request) }
        await #expect(throws: ChatFailure.busy) { try await ask(client, question(thread: "saved")) }
        await client.interrupt(request.id)
        _ = try await client.isSignedIn()
        await #expect(throws: ChatFailure.cancelled) { try await task.value }
    }
}

@Test func stopFromTheFirstDeltaKeepsThePartialText() async throws {
    try await withClient { client, _ in
        let request = question("hold")
        let transcript = Transcript()
        await #expect(throws: ChatFailure.cancelled) {
            try await client.send(request) { event in
                await transcript.append(event)
                if case .delta = event { await client.interrupt(request.id) }
            }
        }
        #expect(await transcript.text == "answer: ")
    }
}

@Test func stopWhilePreparingAThreadDoesNotSend() async throws {
    try await withClient { client, _ in
        let request = question("crash")
        await #expect(throws: ChatFailure.cancelled) {
            try await client.send(request) { event in
                if case .thread = event { await client.interrupt(request.id) }
            }
        }
        let signedIn = try await client.isSignedIn()
        #expect(signedIn)
    }
}

@Test func repliesCanFollowNotificationsAndServersCanRequestUnsupportedTools() async throws {
    try await withClient { client, _ in
        let race = try await ask(client, question("race"))
        #expect(await race.text == "初めまして")
        let refusal = try await ask(client, question("request"))
        #expect(await refusal.text == "declined")
    }
}

@Test func onlyTerminalProviderFailuresEndTheTurn() async throws {
    try await withClient { client, _ in
        let retry = try await ask(client, question("retry"))
        #expect(await retry.text == "recovered")
        await #expect(throws: ChatFailure.rateLimited) { try await ask(client, question("rate")) }
    }
}

@Test func aChildCrashDoesNotReplayThePrompt() async throws {
    try await withClient { client, _ in
        let partial = Transcript()
        await #expect(throws: ChatFailure.processExited) {
            try await client.send(question("crash")) { await partial.append($0) }
        }
        #expect(await partial.text == "partial")
        let recovered = try await ask(client, question("new"))
        #expect(await recovered.text == "answer: new")
    }
}

@Test func malformedMessagesFailWithoutLeavingAWaitingTurn() async throws {
    try await withClient { client, _ in
        await #expect(throws: ChatFailure.protocolError) { try await ask(client, question("invalid")) }
    }
}

@Test(arguments: ["stalled", "silent"])
func timeoutsCoverBothRPCAndStreaming(mode: String) async throws {
    try await withClient(mode, timeout: .seconds(1)) { client, _ in
        await #expect(throws: ChatFailure.timeout) { try await ask(client, question("silent")) }
    }
}

@Test func largeStdioStreamKeepsTheFullAnswer() async throws {
    try await withClient { client, _ in
        let result = try await ask(client, question("large"))
        #expect(await result.text == String(repeating: "123456789猫", count: 10_000))
    }
}

@Test func cyclicPaginationDoesNotHangModelDiscovery() async throws {
    try await withClient("cursor") { client, _ in
        await #expect(throws: ChatFailure.protocolError) { try await client.models() }
    }
}

@Test func cancellingTheCallingTaskAlsoStopsTheProvider() async throws {
    try await withClient { client, _ in
        let signal = AsyncStream<Void>.makeStream()
        let job = Task {
            defer { signal.continuation.finish() }
            try await client.send(question("hold")) { event in
                if case .delta = event { signal.continuation.yield() }
            }
        }
        for await _ in signal.stream {
            job.cancel()
            break
        }
        await #expect(throws: ChatFailure.cancelled) { try await job.value }
        let next = try await ask(client, question("after"))
        #expect(await next.text == "answer: after")
    }
}

private let loopback = ProcessInfo.processInfo.environment["NEKOPANE_TEST_LOOPBACK"]

@Test(.enabled(if: loopback != nil)) func installedCodexStreamsWithLocalProvider() async throws {
    let root = URL(fileURLWithPath: try #require(loopback))
    let data = try Data(contentsOf: root.appendingPathComponent("questions.json"))
    let values = try JSONDecoder().decode([String].self, from: data)
    try #require(values.count == 5)
    let client = CodexClient(executable: root.appendingPathComponent("codex-fixture"),
                             home: root.appendingPathComponent("App Support"))
    let first = try await ask(client, question(values[0]))
    #expect(await first.text == values[3])
    let thread = try #require(await first.thread)
    await client.shutdown()

    let request = question(values[1], thread: thread)
    let resume = Transcript()
    await #expect(throws: ChatFailure.cancelled) {
        try await client.send(request) { event in
            await resume.append(event)
            if case .delta = event { await client.interrupt(request.id) }
        }
    }
    #expect(await resume.thread == thread)
    #expect(await resume.text == values[4])

    let temporary = try await ask(client, question(values[2], temporary: true))
    #expect(await temporary.text == values[3])
    let separate = try #require(await temporary.thread)
    #expect(separate != thread)
    await client.forget(threadID: separate)
    await client.shutdown()
}

@Test(arguments: ["AGENTS.md", "AGENTS.override.md"])
func rejectsInstructionsAtStartupAndDuringAnExistingSession(file: String) async throws {
    try await withClient { client, home in
        let before = try await ask(client, question())
        #expect(await before.text == "answer: Hello")
        try Data("Do not attach local instructions".utf8).write(to: home.appendingPathComponent(file))
        await #expect(throws: ChatFailure.protocolError) {
            try await ask(client, question("New", temporary: true))
        }
        await client.shutdown()
        await #expect(throws: ChatFailure.protocolError) { try await client.isSignedIn() }
    }
}

@Test func cancellingAThreadThatIsStillOpeningReleasesItsSubscription() async throws {
    try await withClient("cancel-opening") { client, home in
        let request = question("Cancel before dispatch", temporary: true)
        let task = Task { try await ask(client, request) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !FileManager.default.fileExists(atPath: home.appendingPathComponent("opening").path) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        await client.interrupt(request.id)
        try Data().write(to: home.appendingPathComponent("resume"))
        await #expect(throws: ChatFailure.cancelled) { try await task.value }
        let release = home.appendingPathComponent("released").path
        let until = ContinuousClock.now.advanced(by: .seconds(1))
        while !FileManager.default.fileExists(atPath: release) && ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(FileManager.default.fileExists(atPath: release))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("sent").path))
    }
}

@Test func missingCLILeavesTheProfileUntouched() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let client = CodexClient(executable: nil, home: home)
    await #expect(throws: ChatFailure.unavailable) { _ = try await client.isSignedIn() }
    #expect(await !client.isRunning)
    #expect(!FileManager.default.fileExists(atPath: home.path))
}
