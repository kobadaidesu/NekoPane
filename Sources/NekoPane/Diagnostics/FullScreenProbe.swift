#if NEKOPANE_DIAGNOSTICS
import AppKit
import ApplicationServices
import NekoCore

@MainActor
final class FullScreenProbe: NSObject, NSWindowDelegate {
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private enum Phase { case normal, fullScreen, exited }
    private var phase = Phase.normal

    func windowDidEnterFullScreen(_ notification: Notification) { phase = .fullScreen }
    func windowDidExitFullScreen(_ notification: Notification) { phase = .exited }

    private func wait(_ message: @autoclosure () -> String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure(message()) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func run(_ app: NekoDelegate, output: URL, child: Bool) async throws {
        if child {
            try await checkPanel(app.controller, in: output)
            return
        }
        guard let executable = Bundle.main.executableURL, let folder = app.directory,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main,
              NSApp.activationPolicy() == .regular else { throw Failure("Cannot start a full-screen document") }

        let frame = NSRect(x: screen.frame.midX - 250, y: screen.frame.midY - 160, width: 500, height: 320)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.delegate = self
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.title = "NekoPane full-screen fixture"
        let editor = NSTextView(frame: window.contentLayoutRect)
        let source = "func run() { defer cleanup() }"
        let selection = (source as NSString).range(of: "defer")
        editor.string = source
        editor.autoresizingMask = [.width, .height]
        window.contentView = editor
        let process = Process()
        defer {
            if process.isRunning { process.terminate() }
            window.close()
        }

        func focused() -> Bool {
            window.isKeyWindow && window.firstResponder === editor &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        }
        func onSpace() -> Bool {
            phase == .fullScreen && window.styleMask.contains(.fullScreen) &&
                window.isOnActiveSpace && window.occlusionState.contains(.visible)
        }

        func state() -> String {
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
            return "active \(NSApp.isActive), front \(front), key \(window.isKeyWindow), "
                + "editor \(window.firstResponder === editor), full screen \(window.styleMask.contains(.fullScreen)), "
                + "Space \(window.isOnActiveSpace), visible \(window.occlusionState.contains(.visible))"
        }

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        try await wait("Document did not acquire focus (\(state()))", until: focused)
        window.toggleFullScreen(nil)
        try await wait("No focused full-screen document (\(state()))") { onSpace() && focused() }
        editor.setSelectedRange(selection)
        let before = editor.selectedRange()
        guard before == selection else { throw Failure("Could not select the Go keyword") }

        process.executableURL = executable
        var environment = ProcessInfo.processInfo.environment
        environment["TMPDIR"] = folder.path
        process.environment = environment
        process.arguments = ["--full-screen-probe", folder.path, "--panel"]
        try process.run()
        let shown = folder.appendingPathComponent("panel.json")
        try await wait("Panel failed to report visibility") {
            FileManager.default.fileExists(atPath: shown.path) || !process.isRunning
        }
        let sameSpace = onSpace()
        guard process.isRunning, sameSpace, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        else { throw Failure("The full-screen document lost its Space or the child exited") }
        guard let panel = try JSONSerialization.jsonObject(with: Data(contentsOf: shown)) as? [String: Any],
              let display = panel["screen"] as? Int, let current = window.screen,
              NSScreen.screens.firstIndex(of: current) == display
        else { throw Failure("The panel appeared on a different display") }
        let hidden = folder.appendingPathComponent("hidden")
        try Data().write(to: folder.appendingPathComponent("checked"), options: .atomic)
        try await wait("Document lost focus after Escape (\(state()))") {
            !process.isRunning || (FileManager.default.fileExists(atPath: hidden.path) && onSpace() && focused())
        }
        guard process.isRunning else { throw Failure("Panel quit before focus returned") }
        let after = editor.selectedRange()
        guard editor.string == source, after == before else { throw Failure("Document or selection changed") }
        let result: [String: Any] = [
            "panel": panel, "documentFullScreenDuringPanel": sameSpace, "focusRestored": focused(),
            "selectionBefore": [before.location, before.length], "selectionAfter": [after.location, after.length],
            "documentUnchanged": editor.string == source
        ]
        try Data().write(to: folder.appendingPathComponent("restored"), options: .atomic)
        try await wait("Panel failed to exit") { !process.isRunning }
        guard process.terminationStatus == 0 else { throw Failure("Panel failed to dismiss") }
        window.toggleFullScreen(nil)
        try await wait("Document did not exit full screen") { self.phase == .exited }
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: output, options: .atomic)
    }

    private func checkSelection(in host: NSRunningApplication) async throws -> String {
        let owner = host.processIdentifier
        func focused() -> Bool {
            !host.isTerminated && getppid() == owner &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == owner
        }

        let trusted = AXIsProcessTrusted()
        guard focused() else { throw Failure("Document lost focus before selection capture") }
        let outcome: String
        do {
            let text = try await SelectionReader.capture(from: owner)
            guard trusted, text == "defer" else { throw Failure("Unexpected selection from the document") }
            outcome = "matched"
        } catch SelectionError.denied where !trusted {
            outcome = "denied"
        }
        guard focused(), trusted == AXIsProcessTrusted() else {
            throw Failure("Document focus or Accessibility access changed during capture")
        }
        return outcome
    }

    private func checkPanel(_ controller: PanelController, in folder: URL) async throws {
        let owner = getppid()
        guard let host = NSRunningApplication(processIdentifier: owner),
              host.bundleIdentifier == "org.nekopane.tests.FullScreen",
              let executable = host.executableURL, UUID(uuidString: folder.lastPathComponent) != nil,
              executable.resolvingSymlinksInPath() == Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw Failure("Expected the full-screen fixture as parent")
        }
        let pasteboardCount = NSPasteboard.general.changeCount
        let selectionResult = try await checkSelection(in: host)
        let panel = controller.panel
        let editor = controller.pane.composer.editor
        func ready() -> Bool {
            panel.isVisible && panel.isKeyWindow && panel.firstResponder === editor &&
                panel.isOnActiveSpace && panel.occlusionState.contains(.visible)
        }

        controller.perform(.toggle)
        try await wait("Panel not visible and focused on the active Space", until: ready)
        guard controller.session?.selection == nil else { throw Failure("Toggle attached the selection") }
        let draft = "Explain defer"
        editor.insertText(draft, replacementRange: editor.selectedRange())
        guard editor.string == draft && controller.session?.draft == draft else {
            throw Failure("Composer did not receive the draft")
        }
        guard let screen = panel.screen, let display = NSScreen.screens.firstIndex(of: screen)
        else { throw Failure("Could not locate the panel display") }
        let unchanged = NSPasteboard.general.changeCount == pasteboardCount
        guard unchanged else { throw Failure("Pasteboard changed during selection capture or panel invocation") }
        let state: [String: Any] = [
            "accessibilitySelection": selectionResult, "pasteboardUnchanged": unchanged,
            "screen": display, "isKey": panel.isKeyWindow, "isOnActiveSpace": panel.isOnActiveSpace,
            "visible": panel.occlusionState.contains(.visible), "draftLength": editor.string.count
        ]
        let checked = folder.appendingPathComponent("checked")
        try JSONSerialization.data(withJSONObject: state)
            .write(to: folder.appendingPathComponent("panel.json"), options: .atomic)
        try await wait("The document did not confirm panel visibility") {
            FileManager.default.fileExists(atPath: checked.path)
        }
        guard ready(), let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: 53
        ) else { throw Failure("Lost input focus before Escape") }
        panel.sendEvent(escape)
        guard !panel.isVisible else { throw Failure("Escape did not hide the panel") }
        guard NSPasteboard.general.changeCount == pasteboardCount else {
            throw Failure("Pasteboard changed before dismissal")
        }
        let restored = folder.appendingPathComponent("restored")
        try Data().write(to: folder.appendingPathComponent("hidden"), options: .atomic)
        try await wait("The document did not recover focus") {
            FileManager.default.fileExists(atPath: restored.path)
        }
    }
}
#endif
