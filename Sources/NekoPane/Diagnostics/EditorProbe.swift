#if NEKOPANE_DIAGNOSTICS
import AppKit
import CoreGraphics
import NekoCore

@MainActor
enum EditorProbe {
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static func wait(_ message: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw Failure(message) }
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    static func run(_ app: NekoDelegate, output: URL) async throws {
        let env = ProcessInfo.processInfo.environment
        let root = output.deletingLastPathComponent()
        func snapshot(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: root.appendingPathComponent(name + ".json").path)
        }
        guard app.diagnostics, let controller = app.controller, controller.mode == .perApp,
              snapshot("before"), let pid = Int32(env["NEKOPANE_EDITOR_PID"] ?? ""),
              let code = NSRunningApplication(processIdentifier: pid),
              let bundle = code.bundleIdentifier, bundle == "com.microsoft.VSCode" else {
            throw Failure("Start the isolated editor with scripts/test_vscode.py")
        }
        func editorIsFrontmost() -> Bool {
            !code.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }

        let panel = controller.panel
        let editor = controller.pane.composer.editor
        let transcript = controller.pane.transcript
        let (chunks, continuation) = AsyncStream<String>.makeStream()
        let loopback = env["NEKOPANE_EDITOR_CODEX"] == "1"
        if loopback {
            let relay = root.appendingPathComponent("codex-fixture")
            try await app.selectCLI(relay)
            guard app.executable?.path == relay.path else { throw Failure("Expected the isolated CLI relay") }
        } else {
            controller.provider = DemoProvider(chunks: chunks)
        }
        var received = 0
        controller.shortcuts.registerGlobal { [weak controller] command in
            guard command == .toggle else { return }
            received += 1
            controller?.perform(command)
        }
        defer {
            controller.shortcuts.unregisterGlobal()
            continuation.finish()
            controller.hide(restore: false)
        }
        guard controller.shortcuts.shortcut(.toggle) == Shortcut(49, .option),
              !controller.shortcuts.conflicts.contains(.toggle) else {
            throw Failure("Cannot register Option-Space")
        }
        let canPost = CGPreflightPostEventAccess()
        func show() async throws {
            try await wait("VS Code is not frontmost", until: editorIsFrontmost)
            if canPost {
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down) else {
                        throw Failure("Cannot construct Option-Space")
                    }
                    event.flags = .maskAlternate
                    event.post(tap: .cghidEventTap)
                }
            } else {
                controller.invoke()
            }
            try await wait("Panel did not acquire keyboard focus") {
                controller.visible && panel.isKeyWindow && panel.firstResponder === editor
            }
        }
        func key(_ code: UInt16, _ text: String) throws {
            guard panel.isKeyWindow, panel.firstResponder === editor,
                  let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                    isARepeat: false, keyCode: code
                  ) else { throw Failure("Lost panel input focus") }
            panel.sendEvent(event)
        }
        func dismiss() async throws {
            try key(53, "\u{1B}")
            try await wait("Escape did not return to VS Code") { !controller.visible && editorIsFrontmost() }
        }

        try await show()
        guard let chat = controller.session, chat.context == .saved(.app(bundle)), chat.selection == nil else {
            throw Failure("Expected the VS Code context without an automatic attachment")
        }
        let collapsed = panel.frame.height
        editor.insertText(DemoProvider.prompt, replacementRange: editor.selectedRange())
        try key(36, "\r")
        try await wait("Enter did not submit the question") { chat.phase == .waiting && chat.threadID != nil }
        let thread = chat.threadID
        if loopback {
            let go: [String: Any] = [
                "prompt": DemoProvider.prompt, "parts": DemoProvider.parts,
                "followUp": DemoProvider.followUp, "reply": DemoProvider.reply
            ]
            let data = try JSONSerialization.data(withJSONObject: go)
            try data.write(to: root.appendingPathComponent("go.json"), options: .atomic)
        }
        var response = ""
        for (index, part) in DemoProvider.parts.enumerated() {
            response += part
            if !loopback { continuation.yield(part) }
            try await wait("A stream delta was lost") { chat.phase == .streaming && chat.lastAnswer == response }
            if index == 0 {
                try await wait("First delta did not appear during generation") {
                    transcript.displayedText.contains("複数の") && panel.frame.height > collapsed
                }
            }
            if loopback {
                try Data().write(to: root.appendingPathComponent("seen-\(index)"), options: .atomic)
            }
        }
        continuation.finish()
        try await wait("First answer did not complete") { !chat.busy }
        let answered = panel.frame.height
        let body = transcript.displayedText as NSString
        let location = body.range(of: "func main()").location
        guard chat.phase == .ready, chat.lastAnswer == response, !chat.saveFailed, location != NSNotFound,
              transcript.code(at: location)?.contains("defer fmt.Println(\"B\")") == true,
              body.contains("C → B → A") else { throw Failure("Incomplete answer or Go code block") }

        editor.insertText(DemoProvider.followUp, replacementRange: editor.selectedRange())
        try key(36, "\r")
        try await wait("Follow-up did not use the original thread") {
            chat.phase == .ready && chat.threadID == thread && chat.exchanges.count == 2
                && chat.lastAnswer == DemoProvider.reply
                && transcript.displayedText.contains("登録した時点")
        }
        let original = transcript.displayedText
        try await dismiss()
        try Data().write(to: root.appendingPathComponent("hidden"), options: .atomic)
        try await wait("VS Code could not confirm the selection after Escape") { snapshot("after") }
        try await show()
        guard controller.session?.id == chat.id, !chat.saveFailed, transcript.displayedText == original,
              received == (canPost ? 2 : 0) else { throw Failure("Reopening lost the conversation") }
        try await dismiss()
        let report: [String: Any] = [
            "context": bundle, "registered": controller.shortcuts.label(.toggle),
            "invocation": canPost ? "CGEvent" : "PanelController.invoke (no event posting permission)",
            "hotKeyEvents": received, "turns": chat.exchanges.count, "chunks": DemoProvider.parts.count,
            "inputHeightPt": Double(collapsed), "answerHeightPt": Double(answered)
        ]
        try JSONSerialization.data(withJSONObject: report).write(to: output, options: .atomic)
        if canPost {
            try await wait("Missing final selection snapshot") { snapshot("reopened") }
            guard !panel.isKeyWindow else { throw Failure("Hidden panel retained keyboard focus") }
            for down in [true, false] {
                guard editorIsFrontmost(), CGPreflightPostEventAccess(),
                      let arrow = CGEvent(keyboardEventSource: nil, virtualKey: 123, keyDown: down) else {
                    throw Failure("Could not verify keyboard delivery")
                }
                arrow.flags = []
                arrow.postToPid(pid)
            }
            try await wait("VS Code did not acknowledge Left Arrow with the panel process still alive") {
                FileManager.default.fileExists(atPath: root.appendingPathComponent("caret").path)
            }
        }
    }
}
#endif
