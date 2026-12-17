import Foundation
import Testing
@testable import NekoCore

struct CodexFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var profile: CodexProfile { CodexProfile(home: folder.appendingPathComponent("App Support", isDirectory: true)) }
    var executable: URL { folder.appendingPathComponent("codex test") }

    init(_ mode: String) throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/fixtures/app_server.py")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(mode.utf8).write(to: folder.appendingPathComponent("mode"))
        try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: script)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func codexKeepsItsOwnProfileAndCanFindTheLoginKeychain() throws {
    let fixture = try CodexFixture("echo")
    defer { fixture.remove() }
    let environment = fixture.profile.environment(for: fixture.executable)
    #expect(environment["CODEX_HOME"] == fixture.profile.home.path)
    #expect(environment["HOME"] == FileManager.default.homeDirectoryForCurrentUser.path)
    #expect(environment["HOME"] != environment["CODEX_HOME"])
    #expect(Set(environment.keys) == ["HOME", "CODEX_HOME", "PATH", "LANG"])
    #expect(fixture.profile.arguments.contains("cli_auth_credentials_store=\"keyring\""))
}

@Test func largeWritesRetainOrderAcrossPipeReads() async throws {
    let fixture = try CodexFixture("echo")
    defer { fixture.remove() }
    let transport = try StdioTransport(executable: fixture.executable, profile: fixture.profile)
    let payload = Data(String(repeating: "こんにちは\n", count: 100_000).utf8)
    transport.write(payload) { Issue.record("Write failed") }
    transport.write(Data("end".utf8)) { Issue.record("Write failed") }
    var received = Data()
    while received.count < payload.count + 3 { received += try await transport.readBatch() }
    #expect(received == payload + Data("end".utf8))
    transport.close()
    await transport.waitForExit()
}

@Test func aClosedPipeDoesNotTerminateTheApp() async throws {
    let fixture = try CodexFixture("exit")
    defer { fixture.remove() }
    let transport = try StdioTransport(executable: fixture.executable, profile: fixture.profile)
    defer { transport.close() }
    await #expect(throws: ChatFailure.processExited) { try await transport.readBatch() }
    await withCheckedContinuation { continuation in
        transport.write(Data(repeating: 0, count: 1_000_000)) { continuation.resume() }
    }
}

@Test func anExistingSharedHomeIsRejected() throws {
    let fixture = try CodexFixture("exit")
    defer { fixture.remove() }
    try FileManager.default.createDirectory(at: fixture.profile.home, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.profile.home.path)
    #expect(throws: ChatFailure.unavailable) { try fixture.profile.prepare() }
}

@Test func packetsSurviveEveryBoundaryInAMultiByteString() throws {
    let wire = Data("{\"msg\":\"🐈 日本語\"}\n{\"msg\":\"next\"}\n".utf8)
    for boundary in wire.indices {
        var reader = JSONLines()
        var texts = [String]()
        try reader.consume(wire[..<boundary]) { texts.append(try #require($0["msg"] as? String)) }
        try reader.consume(wire[boundary...]) { texts.append(try #require($0["msg"] as? String)) }
        #expect(texts == ["🐈 日本語", "next"])
    }
}

@Test func oversizedAndMalformedPacketsAreRejected() {
    var reader = JSONLines()
    #expect(throws: ChatFailure.protocolError) {
        try reader.consume(Data(repeating: 97, count: 16 * 1024 * 1024 + 1)) { _ in }
    }
    #expect(throws: ChatFailure.protocolError) {
        try reader.consume(Data("[]\n".utf8)) { _ in }
    }
}

@Test func closingStdinEndsTheChild() async throws {
    let fixture = try CodexFixture("echo")
    defer { fixture.remove() }
    let transport = try StdioTransport(executable: fixture.executable, profile: fixture.profile)
    transport.close()
    await transport.waitForExit()
    await #expect(throws: ChatFailure.processExited) { try await transport.readBatch() }
}
