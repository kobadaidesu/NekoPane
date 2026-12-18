import AppKit
import NekoCore
import Testing
@testable import NekoPaneKit

private actor Recorder: AnswerProvider {
    private(set) var requests: [ChatRequest] = []
    let name: String
    init(_ name: String) { self.name = name }

    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        requests.append(request)
        await emit(.thread(name + "-id"))
        await emit(.delta(name + " reply"))
    }

    func interrupt(_ id: UUID) {}
    func forget(threadID: String) {}
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1)))
struct ProviderPanelTests {
    private func settle(_ library: ChatLibrary) async throws {
        for _ in 0..<500 {
            if !library.hasActiveTurns { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The test providers did not finish")
    }

    @Test func changingAIKeepsDraftAndSelectionPrivateUntilReview() async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("sonnet", forKey: "claudeModel")
        let library = ChatLibrary(store: nil)
        let gpt = Recorder("GPT")
        let claude = Recorder("Claude")
        let ollama = Recorder("Ollama")
        let panel = PanelController(library: library, provider: gpt, shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        panel.claude = claude
        panel.ollama = ollama
        let context = ChatContext.temporary(UUID())
        let first = library.newChat(in: context)
        first.draft = "draft"
        first.selection = "attachment"
        panel.show(first)
        await panel.switchService(.claude)
        #expect(panel.pane.composer.serviceButton.title == "Claude")
        #expect(panel.pane.composer.editor.string.isEmpty)
        #expect(panel.session?.selection == nil)
        await panel.switchService(.ollama)
        #expect(panel.session?.context == context.using(.ollama))
        await panel.switchService(.chatGPT)
        #expect(panel.session === first)
        #expect(panel.pane.composer.editor.string == "draft")
        #expect(first.selection == "attachment")
        panel.stage(Question("review", selection: "sample"), for: .claude)
        #expect(panel.pane.composer.editor.string == "review")
        #expect(panel.session?.selection == "sample")
        #expect(await claude.requests.isEmpty)
        panel.perform(.send)
        try await settle(library)
        #expect(panel.session?.lastAnswer == "Claude reply")
        #expect(panel.session?.threadID == nil)
        #expect(await gpt.requests.isEmpty)
        #expect(await ollama.requests.isEmpty)
        let sent = await claude.requests
        #expect(sent.count == 1)
        #expect(sent.first?.model == "sonnet")
        #expect(sent.first?.text == Question("review", selection: "sample").message)
        #expect(sent.first?.history == [])
        await panel.switchService(.chatGPT)
        #expect(panel.pane.composer.editor.string == "draft")
        #expect(first.selection == "attachment")
        library.discardTemporary(via: gpt)
        #expect(library.current == nil)
        #expect(library.selectedChat(in: context.using(.claude)) == nil)
    }

    @Test func returnDuringASwitchCannotSendThePreviousDraft() async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let library = ChatLibrary(store: nil)
        let gpt = Recorder("GPT")
        let claude = Recorder("Claude")
        let panel = PanelController(library: library, provider: gpt, shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        panel.claude = claude
        let first = library.newChat(in: .temporary(UUID()))
        first.draft = "private draft"
        panel.show(first)
        panel.perform(.claude)
        panel.perform(.send)
        for _ in 0..<100 where panel.service != .claude { try await Task.sleep(for: .milliseconds(5)) }
        #expect(panel.service == .claude)
        #expect(first.draft == "private draft")
        #expect(panel.session?.draft == "")
        #expect(await gpt.requests.isEmpty)
        #expect(await claude.requests.isEmpty)
    }

    @Test func compareRequiresConfirmationAndCreatesIndependentSavedChats() async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HistoryStore(url: folder.appendingPathComponent("history.sqlite"))
        let library = ChatLibrary(store: store)
        let gpt = Recorder("GPT")
        let claude = Recorder("Claude")
        let panel = PanelController(library: library, provider: gpt, shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        panel.claude = claude
        let context = ChatContext.saved(.app("editor"))
        let original = library.newChat(in: context)
        let previous = try #require(original.send(Question("earlier"), via: gpt))
        await previous.value
        panel.show(original)
        panel.stage(Question("shared", selection: "excerpt"), for: .chatGPT, compare: true)
        #expect(await gpt.requests.count == 1)
        #expect(await claude.requests.isEmpty)
        try sendButtonAction(panel.pane.removeAttachment)
        try sendButtonAction(panel.pane.noticeAction)
        try await settle(library)
        #expect(panel.pane.second?.displayedText.contains("Claude reply") == true)
        #expect(panel.session?.lastAnswer == "GPT reply")
        #expect(panel.session?.threadID == "GPT-id")
        let second = try #require(library.selectedChat(in: context.using(.claude)))
        #expect(second.threadID == nil)
        #expect(second.lastAnswer == "Claude reply")
        let primaryMessages = await gpt.requests
        #expect(primaryMessages.last?.text == "shared")
        #expect(primaryMessages.last?.threadID == nil)
        let secondaryMessages = await claude.requests
        #expect(secondaryMessages.count == 1)
        #expect(secondaryMessages.first?.text == "shared")
        #expect(secondaryMessages.first?.history == [])
        let reopened = ChatLibrary(store: store)
        let destination = try #require(await reopened.open(context.using(.claude)))
        #expect(destination.lastAnswer == "Claude reply")
        let history = try await reopened.history()
        #expect(history.map(\.title) == ["shared"])
        let follow = try #require(destination.send(Question("follow"), via: claude))
        await follow.value
        let followUp = await claude.requests.last
        #expect(followUp?.history.map(\.answer) == ["Claude reply"])
        #expect(followUp?.threadID == nil)
        #expect(await reopened.open(context.using(.ollama))?.exchanges.isEmpty == true)
        #expect(await reopened.open(.saved(.global).using(.claude))?.exchanges.isEmpty == true)
        #expect(await reopened.open(context, id: original.id)?.lastAnswer == "GPT reply")
    }
}
