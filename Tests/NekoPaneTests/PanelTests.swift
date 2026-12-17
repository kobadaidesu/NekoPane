import AppKit
import NekoCore
import Testing
@testable import NekoPaneKit

private actor ScriptedAnswer: AnswerProvider {
    private(set) var questions: [String] = []
    private var held: CheckedContinuation<Void, Error>?
    private var began = false
    private var wait: CheckedContinuation<Void, Never>?

    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        questions.append(request.text)
        await emit(.thread(request.threadID ?? "thread"))
        await emit(.delta("First "))
        if questions.count == 1 {
            began = true
            wait?.resume()
            try await withCheckedThrowingContinuation { held = $0 }
        }
        await emit(.delta("and last.\n\n" + String(repeating: "回答\n", count: 40)))
    }

    func waitForFirst() async {
        if !began { await withCheckedContinuation { wait = $0 } }
    }

    func finish() { held?.resume(); held = nil }
    func fail() { held?.resume(throwing: ChatFailure.network); held = nil }
    func interrupt(_ id: UUID) async { held?.resume(throwing: ChatFailure.cancelled); held = nil }
    func forget(threadID: String) async {}
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PanelTests {
    private func key(_ code: UInt16, _ characters: String, _ panel: NSPanel,
                     flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code))
        panel.sendEvent(event)
    }

    @Test func composerAccessibilityLabelsMatchTheCurrentPromptAndAction() {
        _ = NSApplication.shared
        let composer = Composer(frame: .zero)
        #expect(composer.editor.accessibilityLabel() == localized("Ask anything", "質問を入力"))
        composer.configure(expanded: true, generating: true, temporary: false)
        #expect(composer.editor.accessibilityLabel() == localized("Ask a follow-up", "続けて質問する"))
        #expect(composer.submit.accessibilityLabel() == localized("Stop", "生成を停止"))
        composer.configure(expanded: true, generating: false, temporary: true)
        #expect(composer.editor.accessibilityLabel() == localized("Temporary chat", "一時チャット"))
        #expect(composer.submit.accessibilityLabel() == localized("Send", "送信"))
    }

    @Test func enterHideReopenAndFollowUpInTheSameWindow() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let provider = ScriptedAnswer()
        let library = ChatLibrary(store: nil)
        let controller = PanelController(
            library: library, provider: provider, shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        let chat = library.newChat(in: .temporary(UUID()))
        let screen = try #require(NSScreen.main)
        controller.open(chat, screen: screen)
        defer { controller.hide() }
        let panel = controller.panel
        let view = controller.pane
        let editor = view.composer.editor
        #expect(panel.isVisible)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.firstResponder === editor)
        let inputHeight = panel.frame.height
        editor.insertText("defer", replacementRange: editor.selectedRange())
        try key(36, "\r", panel, flags: .shift)
        #expect(editor.string.contains("\n"))
        try key(36, "\r", panel)
        try #require(chat.busy)
        await provider.waitForFirst()
        controller.show(chat)
        #expect(view.transcript.displayedText.contains("First"))
        try key(53, "\u{1b}", panel)
        #expect(!panel.isVisible)
        #expect(chat.busy)
        await provider.finish()
        while chat.busy { await Task.yield() }
        controller.open(chat, screen: screen)
        #expect(view.transcript.displayedText.contains("First and last."))
        #expect(view.transcript.displayedText.components(separatedBy: "回答").count == 41)
        #expect(panel.frame.height > inputHeight)
        #expect(panel.frame.height < screen.visibleFrame.height)
        try key(40, "k", panel, flags: .command)
        #expect(view.showingPalette)
        try key(53, "\u{1b}", panel)
        #expect(!view.showingPalette && panel.isVisible)
        editor.insertText("more", replacementRange: editor.selectedRange())
        try key(36, "\r", panel)
        while chat.busy { await Task.yield() }
        #expect(await provider.questions == ["defer\n", "more"])
        #expect(chat.exchanges.count == 2)
        for _ in 0..<50 {
            controller.hide()
            controller.open(chat, screen: screen)
        }
        #expect(panel.isVisible)
        #expect(panel.firstResponder === editor)
        #expect(chat.exchanges.count == 2)
    }

    @Test func reopeningPreservesAnUnsentSelectionButANewChatHasNoUndoHistory() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = ChatLibrary(store: nil)
        let panel = PanelController(library: library, provider: ScriptedAnswer(),
                                    shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        let session = library.newChat(in: .saved(.global))
        let screen = try #require(NSScreen.main)
        panel.open(session, screen: screen)
        defer { panel.hide() }
        let editor = panel.pane.composer.editor
        editor.insertText("Go の defer について", replacementRange: editor.selectedRange())
        let selection = NSRange(location: 5, length: 5)
        editor.setSelectedRange(selection)
        panel.hide()
        panel.open(session, screen: screen)
        #expect(editor.selectedRange() == selection)
        #expect(editor.string == session.draft)
        panel.perform(.newChat)
        #expect(editor.string.isEmpty)
        #expect(editor.undoManager?.canUndo != true)
        #expect(session.draft.contains("defer"))
    }

    @Test func retryRestoresASelectionForReviewAndOnlySendCanSubmitIt() async throws {
        atexit {
            FileHandle.standardError.write(Data((Thread.callStackSymbols.joined(separator: "\n") + "\n").utf8))
        }
        func checkpoint(_ step: String) { FileHandle.standardError.write(Data(("Retry checkpoint " + step + "\n").utf8)) }
        defer { checkpoint("end") }
        checkpoint("0 NSApplication.shared")
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file)
        }
        let question = Question("翻訳して", selection: "  This is the first line.\n次の行 🐈\n")
        checkpoint("9 try HistoryStore")
        let store = try HistoryStore(url: file)
        try await store.save(Exchange(question: question, outcome: .failed),
                             in: UUID(), scope: .global, threadID: nil)
        let library = ChatLibrary(store: try HistoryStore(url: file))
        checkpoint("13 await library.open")
        let restored = await library.open(.saved(.global))
        let session = try #require(restored)
        let provider = ScriptedAnswer()
        let controller = PanelController(library: library, provider: provider,
                                         shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        let screen = try #require(NSScreen.main)
        checkpoint("19 controller.open")
        controller.open(session, screen: screen)
        defer { controller.hide() }
        let panel = controller.panel
        let view = controller.pane
        let editor = view.composer.editor
        checkpoint("24 view.retry.performClick")
        view.retry.performClick(nil)
        try #require(!session.busy && session.exchanges.count == 1)
        #expect(await provider.questions.isEmpty)
        #expect(editor.string == question.text)
        #expect(session.draft == question.text && session.selection == question.selection)
        let previews = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
        let preview = try #require(previews.first)
        #expect(preview.string == question.selection && !preview.isHiddenOrHasHiddenAncestor)
        #expect(!preview.isEditable && panel.firstResponder === editor)
        checkpoint("33 try key")
        try key(36, "\r", panel)
        try #require(session.busy)
        checkpoint("35 await provider.waitForFirst")
        await provider.waitForFirst()
        checkpoint("36 await provider.fail")
        await provider.fail()
        checkpoint("37 while session.busy { await Task.yield")
        while session.busy { await Task.yield() }
        #expect(await provider.questions == [question.message])
        try #require(!view.noticeAction.isHidden)
        checkpoint("40 view.noticeAction.performClick")
        view.noticeAction.performClick(nil)
        try #require(!session.busy && session.exchanges.count == 2)
        #expect(editor.string == question.text && preview.string == question.selection)
        checkpoint("43 try key")
        try key(40, "k", panel, flags: .command)
        checkpoint("44 try #require")
        let search = try #require(view.palette.search.currentEditor() as? NSTextView)
        checkpoint("45 search.insertText")
        search.insertText(localized("Remove attachment", "添付を外す"), replacementRange: search.selectedRange())
        checkpoint("46 try key")
        try key(36, "\r", panel)
        try #require(!view.showingPalette && session.selection == nil)
        #expect(preview.string.isEmpty && preview.isHiddenOrHasHiddenAncestor)
        #expect(panel.firstResponder === editor && editor.string == question.text)
        checkpoint("50 try key")
        try key(36, "\r", panel)
        checkpoint("51 while session.busy { await Task.yield")
        while session.busy { await Task.yield() }
        checkpoint("52 view.retry.performClick")
        view.retry.performClick(nil)
        checkpoint("53 while session.busy { await Task.yield")
        while session.busy { await Task.yield() }
        #expect(await provider.questions == [question.message, question.text, question.text])
        checkpoint("55 editor.setMarkedText")
        editor.setMarkedText("へんかん", selectedRange: NSRange(location: 0, length: 4),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        checkpoint("58 view.retry.invoke?")
        view.retry.invoke?()
        #expect(editor.hasMarkedText() && editor.string == "へんかん")
        checkpoint("60 editor.unmarkText")
        editor.unmarkText()
        #expect(session.exchanges.count == 4)
    }

    @Test func compositionStaysInTheDraftWhenThePanelRefreshes() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = ChatLibrary(store: nil)
        let panel = PanelController(library: library, provider: ScriptedAnswer(),
                                    shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        let chat = library.newChat(in: .saved(.global))
        let screen = try #require(NSScreen.main)
        panel.open(chat, screen: screen)
        defer { panel.hide() }
        let editor = panel.pane.composer.editor
        editor.setMarkedText("へんかん", selectedRange: NSRange(location: 0, length: 4),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        panel.show(chat)
        panel.perform(.send)
        #expect(editor.hasMarkedText())
        #expect(editor.string == "へんかん")
        #expect(chat.exchanges.isEmpty)
        #expect(panel.visible)
        editor.unmarkText()
    }
}
