import AppKit
import NekoCore
import Testing
@testable import NekoPaneKit

// The animated performClick can stop SwiftPM's main run loop at the next suspension.
@MainActor
func sendButtonAction(_ button: NSButton) throws {
    try #require(button.isEnabled)
    let action = try #require(button.action)
    let sent = button.sendAction(action, to: button.target)
    try #require(sent)
}

private actor ScriptedAnswer: AnswerProvider {
    private(set) var questions: [String] = []
    private let opening: String
    private var held: CheckedContinuation<Void, Error>?
    private var began = false
    private var wait: CheckedContinuation<Void, Never>?

    init(opening: String = "First ") { self.opening = opening }

    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        questions.append(request.text)
        await emit(.thread(request.threadID ?? "thread"))
        await emit(.delta(opening))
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
    func fail(_ error: ChatFailure = .network) { held?.resume(throwing: error); held = nil }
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

    @Test func aMissingCLILeadsToAccountSettingsWithoutStartingLoginOrResending() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let provider = CodexClient(executable: nil, home: home)
        let library = ChatLibrary(store: nil)
        let chat = library.newChat(in: .temporary(UUID()))
        let controller = PanelController(library: library, provider: provider,
                                         shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        var destinations = [PreferencesTab]()
        controller.showSettings = { destinations.append($0) }
        let screen = try #require(NSScreen.main)
        defer { controller.hide() }
        controller.open(chat, screen: screen)
        try key(43, ",", controller.panel, flags: .command)
        try #require(destinations == [.general] && !controller.visible)
        controller.open(chat, screen: screen)
        let editor = controller.pane.composer.editor
        editor.insertText("Go defer", replacementRange: editor.selectedRange())
        try key(36, "\r", controller.panel)
        while chat.busy { await Task.yield() }
        try #require(chat.phase == .failed(.unavailable))
        try #require(!controller.pane.noticeAction.isHidden)
        try sendButtonAction(controller.pane.noticeAction)
        #expect(!controller.visible)
        controller.open(chat, screen: screen)
        try key(43, ",", controller.panel, flags: .command)
        #expect(destinations == [.general, .account, .account])
        #expect(!controller.visible)
        #expect(chat.exchanges.count == 1)
        #expect(await !provider.isRunning)
    }

    @Test func signInOpensAccountChoicesAndReturnsToAnExplicitRetry() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let provider = ScriptedAnswer()
        let library = ChatLibrary(store: nil)
        let chat = library.newChat(in: .saved(.global))
        let controller = PanelController(library: library, provider: provider,
                                         shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        var destinations = [PreferencesTab]()
        controller.showSettings = { destinations.append($0) }
        let screen = try #require(NSScreen.main)
        defer { controller.hide() }
        controller.open(chat, screen: screen)
        let editor = controller.pane.composer.editor
        editor.insertText("What is defer?", replacementRange: editor.selectedRange())
        try key(36, "\r", controller.panel)
        await provider.waitForFirst()
        await provider.fail(.authentication)
        while chat.busy { await Task.yield() }
        try #require(chat.phase == .failed(.authentication))
        let action = controller.pane.noticeAction
        try sendButtonAction(action)
        try #require(destinations == [.account] && !controller.visible)
        controller.accountChanged(signedIn: true)
        controller.open(chat, screen: screen)
        #expect(await provider.questions == ["What is defer?"])
        #expect(action.title == localized("Retry", "再試行"))
        controller.accountChanged(signedIn: false)
        #expect(action.title == localized("Sign in", "ログイン"))
        controller.accountChanged(signedIn: true)
        try sendButtonAction(action)
        while chat.busy { await Task.yield() }
        #expect(await provider.questions == ["What is defer?", "What is defer?"])
        #expect(destinations == [.account])
        #expect(chat.phase == .ready)
    }

    @Test func hidingWhileReadingAnAnswerPreservesTheSelectionAndScrollPosition() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let opening = String(repeating: "本文 🐈\n", count: 6) + "ここを読む\n"
            + String(repeating: "次の段落\n", count: 300) + "First "
        let provider = ScriptedAnswer(opening: opening)
        let library = ChatLibrary(store: nil)
        let controller = PanelController(
            library: library, provider: provider, shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        let chat = library.newChat(in: .temporary(UUID()))
        let screen = try #require(NSScreen.main)
        let reply = try #require(chat.send(Question("説明して"), via: provider))
        defer { chat.stop(); controller.hide(restore: false) }
        await provider.waitForFirst()
        controller.open(chat, screen: screen)
        controller.perform(.pin)
        let transcript = controller.pane.transcript
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.panel.displayIfNeeded()
        let scroll = try #require(transcript.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try #require(scroll.documentView as? NSTextView)
        let selection = (text.string as NSString).range(of: "ここを読む")
        try #require(selection.location != NSNotFound)
        text.setSelectedRange(selection)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 80))
        scroll.reflectScrolledClipView(scroll.contentView)
        let before = scroll.documentVisibleRect
        try #require(before.height > 0 && before.minY > 0 && before.maxY < text.bounds.maxY - 100)
        let visible = text.string
        controller.hide(restore: false)
        await provider.finish()
        await reply.value
        #expect(!controller.visible && text.string == visible)

        controller.open(chat, screen: screen)
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.panel.displayIfNeeded()
        #expect(controller.pinned && controller.visible)
        #expect(text.string == "説明して\n" + opening + "and last.\n\n" + String(repeating: "回答\n", count: 40))
        #expect(text.selectedRange() == selection)
        #expect(abs(scroll.documentVisibleRect.minY - before.minY) < 1)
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
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file)
        }
        let question = Question("翻訳して", selection: "  This is the first line.\n次の行 🐈\n")
        let store = try HistoryStore(url: file)
        try await store.save(Exchange(question: question, outcome: .failed),
                             in: UUID(), scope: .global, threadID: nil)
        let library = ChatLibrary(store: try HistoryStore(url: file))
        let restored = await library.open(.saved(.global))
        let session = try #require(restored)
        let provider = ScriptedAnswer()
        let controller = PanelController(library: library, provider: provider,
                                         shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
        let screen = try #require(NSScreen.main)
        controller.open(session, screen: screen)
        defer { controller.hide() }
        let panel = controller.panel
        let view = controller.pane
        let editor = view.composer.editor
        try sendButtonAction(view.retry)
        try #require(!session.busy && session.exchanges.count == 1)
        #expect(await provider.questions.isEmpty)
        #expect(editor.string == question.text)
        #expect(session.draft == question.text && session.selection == question.selection)
        let previews = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
        let preview = try #require(previews.first)
        #expect(preview.string == question.selection && !preview.isHiddenOrHasHiddenAncestor)
        #expect(!preview.isEditable && panel.firstResponder === editor)
        try key(36, "\r", panel)
        try #require(session.busy)
        await provider.waitForFirst()
        await provider.fail()
        while session.busy { await Task.yield() }
        #expect(await provider.questions == [question.message])
        try #require(!view.noticeAction.isHidden)
        try sendButtonAction(view.noticeAction)
        try #require(!session.busy && session.exchanges.count == 2)
        #expect(editor.string == question.text && preview.string == question.selection)
        try key(40, "k", panel, flags: .command)
        let search = try #require(view.palette.search.currentEditor() as? NSTextView)
        search.insertText(localized("Remove attachment", "添付を外す"), replacementRange: search.selectedRange())
        try key(36, "\r", panel)
        try #require(!view.showingPalette && session.selection == nil)
        #expect(preview.string.isEmpty && preview.isHiddenOrHasHiddenAncestor)
        #expect(panel.firstResponder === editor && editor.string == question.text)
        try key(36, "\r", panel)
        while session.busy { await Task.yield() }
        try sendButtonAction(view.retry)
        while session.busy { await Task.yield() }
        #expect(await provider.questions == [question.message, question.text, question.text])
        editor.setMarkedText("へんかん", selectedRange: NSRange(location: 0, length: 4),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        try sendButtonAction(view.retry)
        #expect(editor.hasMarkedText() && editor.string == "へんかん")
        editor.unmarkText()
        #expect(session.exchanges.count == 4)
    }

    @Test func readingWithPageKeysLeavesTheDraftAndItsSelectionAlone() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file)
        }
        let store = try HistoryStore(url: file)
        let answer = String(repeating: "本文とサンプルコードを確認してください。\n", count: 500)
        let turn = Exchange(question: Question("説明して"), answer: answer, outcome: .complete)
        try await store.save(turn, in: UUID(), scope: .global, threadID: nil)
        let library = ChatLibrary(store: store)
        let loaded = await library.open(.saved(.global))
        let chat = try #require(loaded)
        let keys = Shortcuts(defaults: defaults)
        let controller = PanelController(library: library, provider: ScriptedAnswer(), shortcuts: keys, defaults: defaults)
        let screen = try #require(NSScreen.main)
        controller.open(chat, screen: screen)
        defer { controller.hide(restore: false) }
        let panel = controller.panel
        let editor = controller.pane.composer.editor
        let view = controller.pane.transcript
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let draft = "もう一度 🐈"
        let selection = NSRange(location: 2, length: 2)
        editor.insertText(draft, replacementRange: editor.selectedRange())
        editor.setSelectedRange(selection)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        let bottom = scroll.documentVisibleRect.minY
        try #require(bottom > 2 * scroll.documentVisibleRect.height)
        try key(116, "\u{F72C}", panel, flags: .function)
        let earlier = scroll.documentVisibleRect.minY
        #expect(earlier < bottom && earlier > bottom - scroll.documentVisibleRect.height)
        try key(115, "\u{F729}", panel, flags: .function)
        #expect(abs(scroll.documentVisibleRect.minY) < 1)
        try key(121, "\u{F72D}", panel, flags: .function)
        let later = scroll.documentVisibleRect.minY
        #expect(later > 0 && later < scroll.documentVisibleRect.height)
        try key(119, "\u{F72B}", panel, flags: .function)
        #expect(scroll.documentVisibleRect.minY > earlier)
        #expect(editor.string == draft && chat.draft == draft)
        #expect(editor.selectedRange() == selection && panel.firstResponder === editor)

        let home = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: "\u{F729}", charactersIgnoringModifiers: "\u{F729}", isARepeat: false, keyCode: 115))
        editor.setMarkedText("へんかん", selectedRange: NSRange(location: 0, length: 4), replacementRange: selection)
        try #require(editor.hasMarkedText())
        #expect(panel.handleKey?(home) == false)
        editor.unmarkText()
        editor.insertText(String(repeating: "下書き\n", count: 40), replacementRange: editor.selectedRange())
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try #require(controller.pane.composer.canScroll)
        #expect(panel.handleKey?(home) == false)
        try keys.set(Shortcut(115, .control), for: .firstPage)
        try key(115, "\u{F729}", panel, flags: [.control, .function])
        #expect(abs(scroll.documentVisibleRect.minY) < 1)
        #expect(panel.firstResponder === editor && chat.exchanges == [turn])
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
