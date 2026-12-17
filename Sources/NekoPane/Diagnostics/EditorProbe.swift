#if NEKOPANE_DIAGNOSTICS
import AppKit
import CoreGraphics
import NekoCore
import QuartzCore

@MainActor
enum EditorProbe {
    private static let otherDraft = "Unsent context draft"
    private static let otherAttachment = "Synthetic attachment"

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

    private static func visitContextApp(in root: URL, id: String, controller: PanelController,
                                        original: ChatSession) async throws -> ChatSession {
        let url = root.appendingPathComponent("Context.app", isDirectory: true)
        let fixture = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard fixture.isDirectory == true, fixture.isSymbolicLink == false else {
            throw Failure("Expected a local context app directory")
        }
        guard id.hasPrefix("org.nekopane.tests.Context."), Bundle(url: url)?.bundleIdentifier == id else {
            throw Failure("Unexpected fixture bundle identifier")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = true
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        config.environment = ["HOME": root.appendingPathComponent("context-home").path, "TMPDIR": root.path]
        let helper = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        let close = root.appendingPathComponent("context-close")
        defer { if !helper.isTerminated { try? Data().write(to: close, options: .atomic) } }
        func frontmost() -> Bool {
            !helper.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == helper.processIdentifier
        }
        try await wait("The context window did not acquire focus") {
            frontmost() && FileManager.default.fileExists(atPath: root.appendingPathComponent("context-ready").path)
        }
        guard helper.bundleIdentifier == id, helper.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        else { throw Failure("Unexpected context app") }

        controller.invoke()
        let editor = controller.pane.composer.editor
        try await wait("Panel did not open over the context window") {
            controller.visible && controller.panel.isKeyWindow && controller.panel.firstResponder === editor
        }
        guard let other = controller.session, other.id != original.id, other.context == .saved(.app(id)),
              other.threadID == nil, other.exchanges.isEmpty, controller.pane.transcript.displayedText.isEmpty,
              other.draft.isEmpty, editor.string.isEmpty, other.selection == nil, controller.pane.removeAttachment.isHidden,
              let undo = editor.undoManager, !undo.canUndo, !undo.canRedo else {
            throw Failure("The other app inherited editor content")
        }

        other.selection = otherAttachment
        controller.show(other)
        guard !controller.pane.removeAttachment.isHidden else { throw Failure("Other attachment not visible") }
        guard editor.undoManager === undo, undo.isUndoRegistrationEnabled, editor.allowsUndo else {
            throw Failure("Composer has no active undo manager")
        }
        guard undo.groupingLevel == 0 else { throw Failure("Open undo group before other draft") }
        let automatic = undo.groupsByEvent
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = automatic }
        func append(_ text: String) throws {
            let range = NSRange(location: editor.string.utf16.count, length: 0)
            undo.beginUndoGrouping()
            defer { undo.endUndoGrouping() }
            guard let storage = editor.textStorage, editor.shouldChangeText(in: range, replacementString: text) else {
                throw Failure("Composer declined the draft edit")
            }
            storage.replaceCharacters(in: range, with: text)
            editor.didChangeText()
            editor.breakUndoCoalescing()
        }
        try append(otherDraft)
        guard other.draft == otherDraft && editor.string == otherDraft else { throw Failure("Lost first draft edit") }
        guard undo.canUndo else { throw Failure("First draft edit has no undo action") }
        try append("!")
        guard other.draft == otherDraft + "!" && editor.string == other.draft else { throw Failure("Lost second edit") }
        undo.undo()
        try await wait("The draft needs both Undo and Redo before switching") {
            other.draft == otherDraft && editor.string == otherDraft && undo.canUndo && undo.canRedo
        }
        controller.hide()
        try await wait("Hiding did not restore the context window") { !controller.visible && frontmost() }
        try Data().write(to: close, options: .atomic)
        try await wait("The context app did not quit cleanly") {
            helper.isTerminated && FileManager.default.fileExists(atPath: root.appendingPathComponent("context-closed").path)
        }
        return other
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
        try Data().write(to: root.appendingPathComponent("probe-ready"), options: .atomic)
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
        var deliveredAt: UInt64 = 0
        controller.shortcuts.registerGlobal { [weak controller] command in
            guard command == .toggle else { return }
            deliveredAt = DispatchTime.now().uptimeNanoseconds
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
        let timing = canPost && env["NEKOPANE_TIME_SHORTCUTS"] == "1"

        func postShortcut() throws -> UInt64 {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: false),
                  CGPreflightPostEventAccess(), editorIsFrontmost(), !controller.visible else {
                throw Failure("Cannot post Option-Space to the editor fixture")
            }
            down.flags = .maskAlternate
            up.flags = .maskAlternate
            let start = DispatchTime.now().uptimeNanoseconds
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            return start
        }

        func show() async throws {
            try await wait("VS Code is not frontmost", until: editorIsFrontmost)
            if canPost {
                _ = try postShortcut()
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

        func reopens(_ session: ChatSession) async throws -> [[String: Double]] {
            guard timing else { return [] }
            let text = transcript.displayedText
            let turns = session.exchanges
            var samples = [[String: Double]]()
            func ready() -> Bool {
                controller.visible && panel.isKeyWindow && panel.firstResponder === editor
                    && editor.window === panel && editor.isEditable && !editor.isHiddenOrHasHiddenAncestor
                    && !editor.visibleRect.isEmpty
            }
            for _ in 0..<24 {
                try await dismiss()
                try await Task.sleep(for: .milliseconds(180))
                let expected = received + 1
                let start = try postShortcut()
                while !ready() {
                    guard DispatchTime.now().uptimeNanoseconds - start < 3_000_000_000 else {
                        throw Failure("Timed shortcut did not open a usable editor")
                    }
                    try await Task.sleep(for: .microseconds(500))
                }
                let key = DispatchTime.now().uptimeNanoseconds
                panel.contentView?.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                CATransaction.flush()
                let submitted = DispatchTime.now().uptimeNanoseconds
                guard received == expected, deliveredAt >= start, deliveredAt <= key, ready(),
                      controller.session === session, session.exchanges == turns, session.selection == nil,
                      editor.string.isEmpty, transcript.displayedText == text else {
                    throw Failure("Shortcut count, focus or conversation changed")
                }
                samples.append([
                    "handlerMs": Double(deliveredAt - start) / 1e6,
                    "keyMs": Double(key - start) / 1e6,
                    "submissionMs": Double(submitted - start) / 1e6,
                ])
            }
            return samples
        }

        try await show()
        guard let chat = controller.session, chat.context == .saved(.app(bundle)), chat.selection == nil else {
            throw Failure("Expected the VS Code context without an automatic attachment")
        }
        let collapsed = panel.frame.height
        let empty = try await reopens(chat)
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
        let exchanges = chat.exchanges
        try await dismiss()
        try Data().write(to: root.appendingPathComponent("hidden"), options: .atomic)
        try await wait("VS Code could not confirm the selection after Escape") { snapshot("after") }
        var other: ChatSession?
        if let id = env["NEKOPANE_CONTEXT_ID"] {
            other = try await visitContextApp(in: root, id: id, controller: controller, original: chat)
            if !editorIsFrontmost(), !code.isTerminated { code.activate(options: []) }
        }
        try await show()
        guard let reopened = controller.session, reopened.id == chat.id, !reopened.saveFailed,
              transcript.displayedText == original, received == (canPost ? 2 + empty.count : 0)
        else { throw Failure("Reopening lost the conversation") }
        var report: [String: Any] = [
            "context": bundle, "registered": controller.shortcuts.label(.toggle),
            "invocation": canPost ? "CGEvent" : "PanelController.invoke (no event posting permission)",
            "hotKeyEvents": received, "turns": chat.exchanges.count, "chunks": DemoProvider.parts.count,
            "inputHeightPt": Double(collapsed), "answerHeightPt": Double(answered)
        ]
        if let other {
            let checks = [
                "differentChatID": other.id != reopened.id,
                "differentAppContext": other.context != reopened.context && reopened.context == .saved(.app(bundle)),
                "noOtherTurns": other.exchanges.isEmpty && other.threadID == nil && !other.busy,
                "originalRestored": reopened.threadID == thread && reopened.exchanges == exchanges,
                "draftIsolated": other.draft == otherDraft && reopened.draft.isEmpty && editor.string.isEmpty,
                "attachmentIsolated": other.selection == otherAttachment && reopened.selection == nil
                    && controller.pane.removeAttachment.isHidden,
                "undoCleared": editor.undoManager?.canUndo == false && editor.undoManager?.canRedo == false
            ]
            if let failure = checks.first(where: { !$0.value }) { throw Failure("App switch failed: \(failure.key)") }
            report["appSwitch"] = checks
        }
        if timing {
            let answered = try await reopens(reopened)
            report["reopens"] = ["empty": empty, "twoTurns": answered]
            report["hotKeyEvents"] = received
        }
        let closing = ContinuousClock.now
        try await dismiss()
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
        if loopback {
            controller.shortcuts.unregisterGlobal()
            let status = root.appendingPathComponent("codex-status")
            func relay(_ state: String) -> Bool { (try? Data(contentsOf: status)) == Data(state.utf8) }
            guard await app.cli.isRunning, relay("started") else { throw Failure("No server after Escape") }
            try await Task.sleep(until: closing.advanced(by: .seconds(29)), clock: .continuous)
            guard await app.cli.isRunning, relay("started") else { throw Failure("Server stopped prematurely") }
            try await wait("Server did not exit during idle") { relay("exited") }
            let elapsed = closing.duration(to: .now)
            guard elapsed >= .seconds(30), await !app.cli.isRunning, !controller.visible,
                  controller.session === chat, chat.exchanges == exchanges, chat.threadID == thread,
                  transcript.displayedText == original else { throw Failure("Idle shutdown changed the conversation") }
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let idle: [String: Any] = ["exitObservedSeconds": seconds, "liveAt29Seconds": true,
                                      "conversationPreserved": true, "hidden": true]
            try JSONSerialization.data(withJSONObject: idle).write(
                to: root.appendingPathComponent("idle.json"), options: .atomic)
        }
    }
}
#endif
