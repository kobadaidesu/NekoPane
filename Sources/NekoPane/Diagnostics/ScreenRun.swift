#if NEKOPANE_DIAGNOSTICS
import AppKit
import NekoCore
import QuartzCore

// Hold the provider at each real stream boundary until the previous frame is on disk.
struct DemoProvider: AnswerProvider {
    static let prompt = "Go の defer はどんな順番で実行される？"
    static let followUp = "引数の値はいつ決まる？"
    static let reply = "引数は `defer` を登録した時点で評価されます。呼び出しは関数を抜ける直前です。"
    static let parts = [
        "複数の `defer` は、", "**最後に登録したものから逆順**に実行されます。\n\n",
        "```go\npackage main\n\n", "import \"fmt\"\n\n", "func main() {\n",
        "    defer fmt.Println(\"A\")\n", "    defer fmt.Println(\"B\")\n",
        "    fmt.Println(\"C\")\n", "}\n```\n\n", "出力は **C → B → A** です。",
        "関数を抜ける直前に B、A の順で呼ばれます。"
    ]
    let chunks: AsyncStream<String>

    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        guard !request.temporary else { throw ChatFailure.protocolError }
        if request.text == Self.prompt, request.threadID == nil {
            await emit(.thread("demo-defer"))
            for await text in chunks { await emit(.delta(text)) }
        } else if request.text == Self.followUp, request.threadID == "demo-defer" {
            await emit(.delta(Self.reply))
        } else {
            throw ChatFailure.protocolError
        }
    }

    func interrupt(_ id: UUID) async {}
    func forget(threadID: String) async {}
}

private struct ComparisonAnswer: AnswerProvider {
    let reply: String

    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        guard request.threadID == nil, request.history.isEmpty, request.text == DemoProvider.prompt else {
            throw ChatFailure.protocolError
        }
        await emit(.delta(reply))
    }

    func interrupt(_ id: UUID) async {}
    func forget(threadID: String) async {}
}

private struct OfflineAnswer: AnswerProvider {
    let expected: String

    func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        guard request.threadID == nil, !request.temporary, request.text == expected else {
            throw ChatFailure.protocolError
        }
        throw ChatFailure.network
    }

    func interrupt(_ id: UUID) async {}
    func forget(threadID: String) async {}
}

private struct CaptureError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

@MainActor
enum ScreenRun {
    private static func wait(_ message: String, for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CaptureError(message) }
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    static func run(_ app: NekoDelegate, output: URL) async throws {
        guard app.diagnostics, app.executable == nil, app.settings == nil, let controller = app.controller else {
            throw CaptureError("Screen tests require isolated settings without a CLI")
        }
        let panel = controller.panel
        let pane = controller.pane
        let editor = pane.composer.editor
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { throw CaptureError("Cannot create local key event") }
            panel.sendEvent(event)
        }

        let (chunks, continuation) = AsyncStream<String>.makeStream()
        let previous = controller.provider
        let appearance = NSApp.appearance
        let originalMode = controller.mode
        controller.provider = DemoProvider(chunks: chunks)
        controller.hide(restore: false)
        defer {
            continuation.finish()
            controller.hide(restore: false)
            controller.switchMode(originalMode)
            controller.provider = previous
            NSApp.appearance = appearance
        }

        NSApp.appearance = NSAppearance(named: .aqua)
        controller.switchMode(.global)
        let chat = controller.library.newChat(in: .saved(.global))
        controller.perform(.toggle)
        try await wait("Panel, editor or pet unavailable") {
            controller.visible && controller.session === chat && panel.firstResponder === editor &&
                panel.childWindows?.contains { $0.contentView is PetView && $0.isVisible } == true
        }

        let recorder = try Recorder(panel: panel, pane: pane, output: output)
        defer { recorder.backdrop.orderOut(nil) }
        let collapsed = panel.frame.height
        try await recorder.capture("input", hold: 480)
        for part in ["Go の ", "defer ", "はどんな", "順番で", "実行される？"] {
            editor.insertText(part, replacementRange: editor.selectedRange())
            let complete = editor.string == DemoProvider.prompt
            try await recorder.capture(complete ? "question" : nil, hold: complete ? 360 : 130)
        }
        try key(36, "\r")
        try await wait("Return did not submit the expected prompt") {
            chat.phase == .waiting && chat.threadID == "demo-defer" && editor.string.isEmpty
        }
        try await Task.sleep(for: .milliseconds(220))
        guard panel.frame.height > collapsed else { throw CaptureError("Panel did not expand") }
        try await recorder.capture("thinking", hold: 460)

        var response = ""
        for (index, part) in DemoProvider.parts.enumerated() {
            response += part
            continuation.yield(part)
            try await wait("Stream stalled") { chat.phase == .streaming && chat.lastAnswer == response }
            try await recorder.capture(index == 6 ? "streaming" : nil, hold: 140)
        }
        continuation.finish()
        try await wait("First turn did not finish") { !chat.busy }
        let transcript = pane.transcript.displayedText as NSString
        let offset = transcript.range(of: "func main()").location
        guard chat.phase == .ready, !chat.saveFailed, transcript.contains("C → B → A"),
              offset != NSNotFound, pane.transcript.code(at: offset)?.contains("defer fmt.Println") == true,
              [pane.pin, pane.copy, pane.retry, pane.commands].allSatisfy({ !$0.isHidden && $0.isEnabled })
        else { throw CaptureError("Incomplete answer, code or controls") }
        try await recorder.capture("answer-light", hold: 2000)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try await recorder.capture("answer-dark", hold: 0)
        NSApp.appearance = NSAppearance(named: .aqua)

        editor.insertText(DemoProvider.followUp, replacementRange: editor.selectedRange())
        try await recorder.capture("follow-up-input", hold: 580)
        try key(36, "\r")
        try await wait("Follow-up lost the thread") {
            !chat.busy && chat.exchanges.count == 2 && chat.lastAnswer == DemoProvider.reply
        }
        guard chat.phase == .ready && !chat.saveFailed else { throw CaptureError("Follow-up failed") }
        try await recorder.capture("follow-up", hold: 1450)
        let before = pane.transcript.displayedText
        try key(53, "\u{1B}")
        guard !controller.visible else { throw CaptureError("Escape did not dismiss panel") }
        try await recorder.capture("dismissed", hold: 330)
        controller.perform(.toggle)
        try await wait("Reopening lost the transcript") {
            controller.visible && controller.session === chat && panel.firstResponder === editor &&
                pane.transcript.displayedText == before && before.contains("登録した時点")
        }
        try await recorder.capture("restored", hold: 950)

        try await verifyActions(controller, after: chat, recorder: recorder, key: key)
        try recorder.finish()
        recorder.backdrop.orderOut(nil)
        controller.switchMode(.perApp)
        try await wait("Default conversation did not reopen") {
            controller.visible && controller.session?.exchanges.isEmpty == true && panel.firstResponder === editor
        }
        try key(43, ",", .command)
        try await captureSettings(app, output: output)
    }

    private static func captureSettings(_ app: NekoDelegate, output: URL) async throws {
        guard !app.controller.visible, let window = app.settings?.window, let view = window.contentView else {
            throw CaptureError("Command-comma did not replace the panel with Settings")
        }
        defer { window.close() }
        try await wait("Settings did not take focus") {
            window.isVisible && window.isKeyWindow && window.occlusionState.contains(.visible)
        }
        let tabs: [(PreferencesTab, String)] = [
            (.general, "general"), (.account, "account"), (.providers, "providers"),
            (.shortcuts, "shortcuts"), (.pet, "pet")
        ]
        var images = Set<Data>()
        for (tab, name) in tabs {
            if tab != .general { app.preferences(tab: tab) }
            try await Task.sleep(for: .milliseconds(400))
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            guard app.executable == nil, await !app.cli.isRunning, !app.controller.visible, window.isKeyWindow,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CaptureError("Expected the visible \(name) tab with no CLI process")
            }
            if tab == .shortcuts { try checkShortcuts(in: view) }
            view.cacheDisplay(in: view.bounds, to: image)
            guard let graphics = NSGraphicsContext(bitmapImageRep: image) else {
                throw CaptureError("Missing Settings drawing context")
            }
            // AppKit draws the transparent tab bar and shortcut labels over a window material.
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                let context = graphics.cgContext
                context.setBlendMode(.destinationOver)
                context.setFillColor(NSColor.windowBackgroundColor.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: image.pixelsWide, height: image.pixelsHigh))
                context.flush()
            }
            guard let png = image.representation(using: .png, properties: [:]),
                  images.insert(png).inserted else { throw CaptureError("Missing or duplicate \(name) tab") }
            try png.write(to: output.appendingPathComponent("settings-\(name).png"), options: .atomic)
        }
    }

    private static func checkShortcuts(in root: NSView) throws {
        var pending = [root]
        while let view = pending.popLast() {
            guard let pane = view as? ShortcutSettingsView else {
                pending.append(contentsOf: view.subviews)
                continue
            }
            let controls = pane.subviews.compactMap { $0 as? NSButton }
            let labels = pane.subviews.compactMap { $0 as? NSTextField }
            guard controls.count == Command.allCases.count + 1, labels.count == controls.count,
                  controls.allSatisfy({ !$0.title.isEmpty && $0.isEnabled && pane.visibleRect.contains($0.frame) }),
                  labels.allSatisfy({ !$0.stringValue.isEmpty && pane.visibleRect.contains($0.frame) })
            else { throw CaptureError("Incomplete or clipped shortcut controls") }
            return
        }
        throw CaptureError("Missing shortcut editor")
    }

    private static func verifyActions(
        _ controller: PanelController, after chat: ChatSession, recorder: Recorder,
        key: (UInt16, String, NSEvent.ModifierFlags) throws -> Void
    ) async throws {
        let panel = controller.panel
        let pane = controller.pane
        let editor = pane.composer.editor
        try key(40, "k", .command)
        guard pane.showingPalette, let field = pane.palette.search.currentEditor() as? NSTextView else {
            throw CaptureError("Command-K did not focus the search field")
        }
        try await recorder.capture("commands", hold: 0)
        guard let table = pane.palette.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? NSTableView }).first,
              table.numberOfRows > 7, table.visibleRect.maxY == table.rect(ofRow: 6).maxY else {
            throw CaptureError("Opening the palette clipped a command")
        }
        let query = "zzz-404"
        field.insertText(query, replacementRange: field.selectedRange())
        try await wait("Unmatched query kept stale results") {
            pane.palette.search.stringValue == query && table.numberOfRows == 0
        }
        try key(36, "\r", [])
        guard pane.showingPalette, controller.session === chat,
              pane.palette.subviews.contains(where: {
                  ($0 as? NSTextField)?.stringValue == localized("No results", "該当する項目がありません") && !$0.isHidden
              }) else {
            throw CaptureError("Empty results did not leave search ready for another query")
        }
        try await recorder.capture("no-results", hold: 0)
        try key(53, "\u{1B}", [])
        guard controller.visible, !pane.showingPalette, panel.firstResponder === editor else {
            throw CaptureError("Escape closed the panel with the command palette open")
        }
        try key(35, "p", .command)
        guard controller.pinned else { throw CaptureError("Command-P failed to pin") }
        try key(35, "p", .command)
        try key(45, "n", .command)
        guard !controller.pinned, let draft = controller.session, draft !== chat,
              draft.exchanges.isEmpty, pane.transcript.displayedText.isEmpty else {
            throw CaptureError("New conversation retained the previous transcript")
        }

        let question = Question(
            localized("Explain this function.", "この関数を説明して"),
            selection: "func run() {\n    defer cleanup()\n    work()\n}")
        draft.selection = question.selection
        controller.show(draft)
        editor.insertText(question.text, replacementRange: editor.selectedRange())
        guard !pane.removeAttachment.isHidden, draft.draft == question.text else {
            throw CaptureError("The attachment or question was lost before sending")
        }
        try await recorder.capture("attachment", hold: 0)
        controller.provider = OfflineAnswer(expected: question.message)
        try key(36, "\r", [])
        try await wait("The offline fixture did not finish") { !draft.busy }
        guard draft.phase == .failed(.network), draft.exchanges.count == 1,
              draft.selection == nil, !pane.noticeAction.isHidden, pane.noticeAction.isEnabled else {
            throw CaptureError("Missing network failure or retry action")
        }
        try await recorder.capture("offline", hold: 0)
        pane.noticeAction.performClick(nil)
        guard draft.selection == question.selection, editor.string == question.text,
              !pane.removeAttachment.isHidden, pane.noticeAction.isHidden, panel.firstResponder === editor,
              draft.exchanges.count == 1, !draft.busy else {
            throw CaptureError("Retry should restore an attached question for review")
        }
        try await recorder.capture("review", hold: 0)
        try key(40, "k", .command)
        guard let search = pane.palette.search.currentEditor() as? NSTextView else {
            throw CaptureError("Could not type in the command palette")
        }
        let command = localized("Remove attachment", "添付を外す")
        search.insertText(command, replacementRange: search.selectedRange())
        try await wait("The command search lost its query") { pane.palette.search.stringValue == command }
        try key(36, "\r", [])
        guard controller.session === draft, draft.selection == nil, draft.exchanges.count == 1,
              pane.removeAttachment.isHidden, editor.string == question.text,
              panel.firstResponder === editor, !pane.showingPalette else {
            throw CaptureError("Keyboard removal changed the question or sent another turn")
        }

        controller.provider = ComparisonAnswer(reply: "最後に登録した処理が最初に実行されます。\n\nA、B、C の順に登録すると、実行順は **C → B → A** です。")
        controller.claude = ComparisonAnswer(reply: "関数を抜ける直前に、登録した順番とは逆に実行されます。\n\nファイルを開いてからロックした場合は、先にロックを解除し、その後でファイルを閉じます。")
        try key(45, "n", .command)
        editor.insertText(DemoProvider.prompt, replacementRange: editor.selectedRange())
        try key(15, "R", [.command, .shift])
        guard pane.showingPalette else { throw CaptureError("Missing comparison command") }
        try key(125, "\u{F701}", [])
        try key(125, "\u{F701}", [])
        try key(36, "\r", [])
        guard !pane.noticeAction.isHidden, editor.string == DemoProvider.prompt,
              !controller.library.hasActiveTurns, pane.second == nil else {
            throw CaptureError("Comparison skipped review")
        }
        pane.noticeAction.performClick(nil)
        try await wait("Two independent answers did not appear") {
            !controller.library.hasActiveTurns && pane.transcript.displayedText.contains("C → B → A") &&
                pane.second?.displayedText.contains("ロックを解除") == true
        }
        try await recorder.capture("comparison", hold: 0)
        guard let second = pane.second, !second.isHidden, !second.frame.isEmpty,
              !pane.transcript.frame.intersects(second.frame) else {
            throw CaptureError("Comparison views overlap or are hidden")
        }
    }
}

@MainActor
private final class Recorder {
    private struct Frame: Encodable {
        let name: String?
        let file: String?
        let source: String
        let holdMs: Int
        let panelPoints: CGSize
        let petPoints: CGSize
        let canvasPoints: CGSize
        let scale: CGFloat
    }

    private let panel: NSWindow
    private let pane: PaneView
    private let output: URL
    private var frames = [Frame]()
    private var count = 0
    let backdrop: NSWindow

    init(panel: NSWindow, pane: PaneView, output: URL) throws {
        guard let screen = panel.screen else { throw CaptureError("Missing GUI session") }
        self.panel = panel
        self.pane = pane
        self.output = output
        try FileManager.default.createDirectory(at: output.appendingPathComponent("frames"),
                                                withIntermediateDirectories: true)
        let bounds = screen.visibleFrame
        let top = min(bounds.maxY, panel.frame.maxY + 98)
        let bottom = max(bounds.minY, top - 750)
        let region = CGRect(x: panel.frame.minX - 42, y: bottom, width: panel.frame.width + 84,
                            height: top - bottom).integral.intersection(bounds)
        backdrop = NSWindow(contentRect: region, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isOpaque = true
        backdrop.isReleasedWhenClosed = false
        backdrop.ignoresMouseEvents = true
        backdrop.hasShadow = false
        backdrop.animationBehavior = .none
        backdrop.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        backdrop.orderFront(nil)
    }

    func capture(_ name: String?, hold: Int) async throws {
        let dark = NSApp.appearance?.name == .darkAqua
        backdrop.backgroundColor = dark ? NSColor(srgbRed: 0.13, green: 0.18, blue: 0.24, alpha: 1)
                                        : NSColor(srgbRed: 0.78, green: 0.85, blue: 0.91, alpha: 1)
        try await Task.sleep(for: .milliseconds(name == nil ? 50 : 210))
        let pet = panel.childWindows?.first { $0.isVisible && $0.contentView is PetView }
        let region = backdrop.frame
        guard panel.isVisible == (name != "dismissed"), panel.isVisible == (pet != nil)
        else { throw CaptureError("Unexpected panel/pet visibility at \(name ?? "frame")") }
        if panel.isVisible {
            guard let pet, region.contains(panel.frame.union(pet.frame))
            else { throw CaptureError("Missing or clipped panel/pet at \(name ?? "frame")") }
        }
        for window in [backdrop, panel, pet].compactMap({ $0 }) {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(40))

        let rep: NSBitmapImageRep
        let source: String
        if let shot = try? screenImage(pet: pet), verified(shot, dark: dark) {
            rep = shot
            source = "screencapture -R"
        } else if let view = try? viewImage(pet: pet, useLayer: false), verified(view, dark: dark) {
            rep = view
            source = "PaneView cacheDisplay + pet layer on windowBackgroundColor"
        } else {
            rep = try viewImage(pet: pet, useLayer: true)
            source = "PaneView and pet layers on windowBackgroundColor"
            guard verified(rep, dark: dark) else {
                try save(rep, to: "invalid.png")
                throw CaptureError("Empty frame at \(name ?? "stream"). Pane \(pane.frame) window \(panel.frame)")
            }
        }
        let scale = CGFloat(rep.pixelsWide) / region.width
        let file = hold == 0 ? nil : String(format: "frames/%03d.png", count)
        if let file {
            try save(rep, to: file)
            count += 1
        }
        if let name, let pet, let image = rep.cgImage {
            let box = panel.frame.union(pet.frame).insetBy(dx: -42, dy: -32).intersection(region)
            let crop = CGRect(x: (box.minX - region.minX) * scale, y: (region.maxY - box.maxY) * scale,
                              width: box.width * scale, height: box.height * scale)
            guard let cropped = image.cropping(to: crop.integral) else { throw CaptureError("Crop failed") }
            try save(NSBitmapImageRep(cgImage: cropped), to: name + ".png")
        }
        frames.append(Frame(name: name, file: file, source: source, holdMs: hold,
                            panelPoints: panel.isVisible ? panel.frame.size : .zero,
                            petPoints: pet?.frame.size ?? .zero, canvasPoints: region.size, scale: scale))
    }

    func finish() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(frames).write(to: output.appendingPathComponent("capture.json"), options: .atomic)
    }

    private func save(_ rep: NSBitmapImageRep, to name: String) throws {
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CaptureError("PNG failed") }
        try png.write(to: output.appendingPathComponent(name), options: .atomic)
    }

    // Only an isolated CI GUI session may use a screen capture. Reject any overlapping
    // window except this panel and its own child, both before and after the capture.
    private func screenImage(pet: NSWindow?) throws -> NSBitmapImageRep? {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
              CGPreflightScreenCaptureAccess(), let main = NSScreen.screens.first,
              backdrop.isVisible, backdrop.isOpaque, backdrop.screen?.visibleFrame.contains(backdrop.frame) == true
        else { return nil }
        let region = backdrop.frame
        let rect = CGRect(x: region.minX, y: main.frame.maxY - region.maxY,
                          width: region.width, height: region.height)
        guard rect == rect.integral, rect.width <= 800, rect.height <= 760 else { return nil }
        let allowed = [panel.windowNumber, pet?.windowNumber].compactMap { $0 }
        func covered() -> Bool {
            guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                CGWindowID(backdrop.windowNumber)) as? [[String: Any]] else { return false }
            return windows.allSatisfy { item in
                guard let id = item[kCGWindowNumber as String] as? Int,
                      let bounds = item[kCGWindowBounds as String] as? [String: Any],
                      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
                return !frame.intersects(rect) || allowed.contains(id)
            }
        }
        guard covered() else { return nil }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: path) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", path.path]
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0, covered() else { return nil }
        return NSBitmapImageRep(data: try Data(contentsOf: path))
    }

    // Preserve real AppKit layout, text, controls and pet artwork when TCC excludes
    // screen capture. WindowServer glass, shadows and live motion are absent here.
    private func viewImage(pet: NSWindow?, useLayer: Bool) throws -> NSBitmapImageRep {
        let region = backdrop.frame
        let scale = backdrop.backingScaleFactor
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(region.width * scale),
              pixelsHigh: Int(region.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
              isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: image) else { throw CaptureError("No drawing context") }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -region.minX, y: -region.minY)
        context.setFillColor(backdrop.backgroundColor.cgColor)
        context.fill(region)
        guard panel.isVisible, let root = panel.contentView, let pet else { return image }
        guard pane.window === panel, !pane.bounds.isEmpty else { throw CaptureError("Missing panel content") }
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            var radius = root.layer?.cornerRadius ?? 0
            #if compiler(>=6.2)
            if #available(macOS 26.0, *), let glass = root as? NSGlassEffectView { radius = glass.cornerRadius }
            #endif
            context.saveGState()
            defer { context.restoreGState() }
            // NSGlassEffectView caches its material mask. Capture its live content separately.
            let border = NSBezierPath(roundedRect: panel.frame, xRadius: radius, yRadius: radius)
            NSColor.windowBackgroundColor.setFill()
            border.fill()
            border.addClip()
            if useLayer, let layer = pane.layer {
                context.translateBy(x: panel.frame.minX, y: panel.frame.minY)
                layer.render(in: context)
            } else if let rep = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) {
                pane.cacheDisplay(in: pane.bounds, to: rep)
                let contents = NSImage(size: pane.bounds.size)
                contents.addRepresentation(rep)
                contents.draw(in: panel.frame, from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
        context.translateBy(x: pet.frame.minX, y: pet.frame.minY)
        pet.contentView?.layer?.render(in: context)
        return image
    }

    private func verified(_ image: NSBitmapImageRep, dark: Bool) -> Bool {
        let width = image.pixelsWide, height = image.pixelsHigh
        guard width > 0, height > 0, abs(CGFloat(width) / backdrop.frame.width -
                CGFloat(height) / backdrop.frame.height) < 0.01,
              let edge = image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB),
              abs(edge.blueComponent - backdrop.backgroundColor.blueComponent) < 0.09 else { return false }
        guard panel.isVisible else { return true }
        let scale = CGFloat(width) / backdrop.frame.width
        let box = panel.frame.insetBy(dx: 16, dy: 10)
        let body = CGRect(x: (box.minX - backdrop.frame.minX) * scale,
                          y: (backdrop.frame.maxY - box.maxY) * scale,
                          width: box.width * scale, height: box.height * scale)
        var ginger = 0, ink = 0, background = 0
        let step = max(1, Int(2 * scale))
        let required = pane.transcript.isHidden ? 8 : 80
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if x > width * 2 / 3 && CGFloat(y) < body.minY &&
                    c.redComponent > 0.7 && c.redComponent - c.blueComponent > 0.35 { ginger += 1 }
                guard body.contains(CGPoint(x: x, y: y)), x < width * 2 / 3 else { continue }
                if dark ? c.greenComponent > 0.46 : c.greenComponent < 0.79 { ink += 1 }
                if dark ? c.greenComponent < 0.30 : c.greenComponent > 0.84 { background += 1 }
                if ginger > 8, ink > required, background > 400 { return true }
            }
        }
        return false
    }
}
#endif
