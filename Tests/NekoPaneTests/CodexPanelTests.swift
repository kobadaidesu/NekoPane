import AppKit
import NekoCore
import Testing
@testable import NekoPaneKit

private let fixturePath = ProcessInfo.processInfo.environment["NEKOPANE_PANEL_LOOPBACK"]

@MainActor
@Test(.enabled(if: fixturePath != nil), .timeLimit(.minutes(1)))
func panelTalksThroughInstalledCodex() async throws {
    _ = NSApplication.shared
    let root = URL(fileURLWithPath: try #require(fixturePath))
    let data = try Data(contentsOf: root.appendingPathComponent("questions.json"))
    let values = try JSONDecoder().decode([String].self, from: data)
    try #require(values.count == 5)
    let database = root.appendingPathComponent("history.sqlite")
    let client = CodexClient(executable: root.appendingPathComponent("codex-fixture"),
                             home: root.appendingPathComponent("App Support"))
    let suite = "NekoPane.PanelTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let screen = try #require(NSScreen.main)
    let code = ChatMode.perApp.resolve(bundleID: "org.example.Editor")
    let web = ChatMode.perApp.resolve(bundleID: "org.example.Browser")

    func controller() throws -> PanelController {
        PanelController(library: ChatLibrary(store: try HistoryStore(url: database)),
                        provider: client, shortcuts: Shortcuts(defaults: defaults), defaults: defaults)
    }

    func key(_ code: UInt16, _ text: String, _ panel: NSPanel, flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        panel.sendEvent(event)
    }

    func submit(_ prompt: String, to app: PanelController) throws {
        let editor = app.pane.composer.editor
        try #require(app.panel.firstResponder === editor)
        editor.insertText(prompt, replacementRange: editor.selectedRange())
        try key(36, "\r", app.panel)
        try #require(app.session?.busy == true)
    }

    func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    let first = try controller()
    defer { first.hide() }
    let chat = try #require(await first.library.open(code))
    first.open(chat, screen: screen)
    try submit(values[0], to: first)
    try key(53, "\u{1B}", first.panel)
    #expect(!first.visible)
    try await wait { !chat.busy }
    try #require(chat.lastAnswer == values[3] && !chat.saveFailed)
    let thread = try #require(chat.threadID)
    await client.shutdown()

    let app = try controller()
    defer { app.hide() }
    let unrelated = try #require(await app.library.open(web))
    #expect(unrelated.exchanges.isEmpty)
    let reopened = try #require(await app.library.open(code))
    try #require(reopened.threadID == thread)
    app.open(reopened, screen: screen)
    #expect(app.pane.transcript.displayedText.contains(values[3]))
    try submit(values[1], to: app)
    try await wait { reopened.lastAnswer == values[4] || !reopened.busy }
    try #require(reopened.busy && reopened.phase == .streaming)
    try key(47, ".", app.panel, flags: .command)
    try await wait { !reopened.busy }
    #expect(reopened.exchanges.last?.outcome == .stopped)
    #expect(reopened.lastAnswer == values[4])

    let temporary = app.library.newChat(in: .temporary(UUID()))
    app.show(temporary)
    try submit(values[2], to: app)
    try await wait { !temporary.busy }
    #expect(temporary.lastAnswer == values[3])
    #expect(temporary.threadID != nil && temporary.threadID != thread)
    app.hide()
    app.library.discardTemporary(via: client)
    await client.shutdown()

    let restored = try controller().library
    let saved = try #require(await restored.open(code))
    #expect(saved.exchanges.count == 2)
    #expect(saved.exchanges.last?.outcome == .stopped)
    let browser = try #require(await restored.open(web))
    #expect(browser.exchanges.isEmpty)
}
