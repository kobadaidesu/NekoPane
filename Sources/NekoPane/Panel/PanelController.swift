import AppKit
import NekoCore
import OSLog
import QuartzCore

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    let panel: QuickPanel
    let pane = PaneView(frame: .zero)
    let shortcuts: Shortcuts
    let library: ChatLibrary
    var provider: any AnswerProvider
    var claude: any AnswerProvider
    var ollama: any AnswerProvider = OllamaClient()
    private(set) var service: ChatService
    private var comparison: ChatSession?
    private var modelQuery: Task<Void, Never>?
    private var switching = false
    var isGenerating: Bool { session?.busy == true || comparison?.busy == true }
    var showSettings: ((PreferencesTab) -> Void)?
    var didChange: (() -> Void)?
    var frameChanged: (() -> Void)?
    var model: String?
    var petHeight: CGFloat = 0
    let defaults: UserDefaults
    private(set) var mode: ChatMode
    private(set) var pinned = false
    private var savedFrames: [String: NSRect] = [:]
    private var manualHeight: CGFloat?
    private var positioning = false
    private var invocation = 0
    private var opening = false
    private var temporary = ChatContext.temporary(UUID())
    private var previous: NSRunningApplication?
    private var sourceID: String?
    private var placement: PanelPlacement?
    private var shownSessionID: UUID?
    private weak var renderedSession: ChatSession?
    private enum DeferredAnswer {
        case suffix(utf8Bytes: Int)
        case replace
    }
    private var deferredAnswer: DeferredAnswer?
    private var displayedPhase: ChatSession.Phase?
    private var pendingText = ""
    private var cadence = StreamCadence()
    private var redraw: Task<Void, Never>?
    private var copied: Task<Void, Never>?
    private var noticeHandler: (() -> Void)?
    private var signedIn = false
    private let signposter = OSSignposter(subsystem: "org.nekopane.NekoPane", category: "Panel")
    var session: ChatSession? { library.current }
    var visible: Bool { panel.isVisible }

    init(library: ChatLibrary, provider: any AnswerProvider, shortcuts: Shortcuts, defaults: UserDefaults) {
        self.library = library
        self.provider = provider
        claude = ClaudeClient(executable: defaults.url(forKey: "claudeCLI"))
        service = defaults.string(forKey: "service").flatMap(ChatService.init(rawValue:)) ?? .chatGPT
        self.shortcuts = shortcuts
        self.defaults = defaults
        mode = defaults.string(forKey: "context").flatMap(ChatMode.init(rawValue:)) ?? .perApp
        model = defaults.string(forKey: "model")
        panel = QuickPanel(content: pane)
        super.init()
        panel.delegate = self
        panel.handleKey = { [weak self] in self?.route($0) ?? false }
        panel.onResign = { [weak self] in
            Task { @MainActor in
                guard let self, self.visible, !self.panel.isKeyWindow, !self.pinned else { return }
                self.hide(restore: false)
            }
        }
        pane.composer.submit.invoke = { [weak self] in
            guard let self else { return }
            if isGenerating { perform(.stop) } else { perform(.send) }
        }
        pane.composer.changed = { [weak self] text in
            guard let self, let session, shownSessionID == session.id else { return }
            session.draft = text
            resize()
        }
        pane.composer.serviceButton.target = self
        pane.composer.serviceButton.action = #selector(chooseModel)
        pane.closeComparison.invoke = { [weak self] in self?.endComparison() }
        pane.pin.invoke = { [weak self] in self?.perform(.pin) }
        pane.copy.invoke = { [weak self] in self?.copyAnswer(close: false) }
        pane.retry.invoke = { [weak self] in self?.regenerate() }
        pane.commands.invoke = { [weak self] in self?.perform(.palette) }
        pane.palette.dismiss = { [weak self] in self?.dismissPalette() }
        pane.removeAttachment.invoke = { [weak self] in self?.removeAttachment() }
        pane.noticeAction.target = self
        pane.noticeAction.action = #selector(noticeClicked)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
    }

    func perform(_ command: Command) {
        switch command {
        case .toggle:
            if visible || opening { hide() } else { invoke() }
        case .attach:
            invoke(attach: true)
        case .send:
            guard !pane.composer.editor.hasMarkedText(), let session, !isGenerating, !switching else { return }
            submit(Question(pane.composer.editor.string, selection: session.selection))
        case .newline:
            pane.composer.editor.insertNewlineIgnoringFieldEditor(nil)
        case .hide: hide()
        case .copyAndHide: copyAnswer(close: true)
        case .newChat: newChat()
        case .pin:
            pinned.toggle()
            refresh()
            resize()
        case .previous, .next:
            Task { await navigate(older: command == .previous) }
        case .palette:
            if pane.showingPalette { dismissPalette() } else { showCommands() }
        case .chatGPT: selectService(.chatGPT)
        case .claude: selectService(.claude)
        case .ollama: selectService(.ollama)
        case .chooseModel: chooseModel()
        case .askAnother: askAnother()
        case .settings:
            let tab: PreferencesTab
            switch visible ? session?.phase : nil {
            case .failed where service != .chatGPT:
                tab = .providers
            case .failed(.unavailable), .failed(.protocolError), .failed(.authentication):
                tab = .account
            default:
                tab = shortcuts.conflicts.isEmpty ? .general : .shortcuts
            }
            hide(restore: false)
            showSettings?(tab)
        case .stop:
            session?.stop()
            comparison?.stop()
        case .pageUp: pane.transcript.movePage(up: true)
        case .pageDown: pane.transcript.movePage(up: false)
        case .firstPage: pane.transcript.scrollToStart()
        case .lastPage: pane.transcript.scrollToEnd()
        }
    }

    private func route(_ event: NSEvent) -> Bool {
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let command = shortcuts.command(for: event, composing: false)
        if pane.showingPalette {
            if command == .hide || command == .palette { dismissPalette(); return true }
            return pane.palette.handle(event)
        }
        if let command {
            if command.scrollsAnswer {
                guard pane.transcript.canScroll, let field = panel.firstResponder as? NSTextView else { return false }
                if field === pane.composer.editor {
                    if shortcuts.shortcut(command).modifiers.isEmpty && pane.composer.canScroll { return false }
                } else if !field.isDescendant(of: pane.transcript) {
                    return false
                }
            }
            if (command == .send || command == .newline) && panel.firstResponder !== pane.composer.editor {
                return false
            }
            perform(command)
            return true
        }
        if shortcuts.suppressesRepeatedSend(event) { return true }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let editor = panel.firstResponder as? NSTextView else { return false }
        switch event.charactersIgnoringModifiers {
        case "a": editor.selectAll(nil)
        case "c": editor.copy(nil)
        case "v" where editor.isEditable: editor.pasteAsPlainText(nil)
        case "x" where editor.isEditable: editor.cut(nil)
        case "z" where editor.isEditable: editor.undoManager?.undo()
        default: return false
        }
        return true
    }

    func invoke(attach: Bool = false) {
        let front = NSWorkspace.shared.frontmostApplication
        let source = front?.processIdentifier == getpid() ? previous : front
        previous = source
        sourceID = source?.bundleIdentifier
        let pid = source?.processIdentifier
        let screen = currentScreen()
        invocation &+= 1
        let ticket = invocation
        opening = true
        switching = false
        Task {
            let interval = signposter.beginInterval("Invoke")
            defer { signposter.endInterval("Invoke", interval) }
            var selection: String?
            var selectionError: SelectionError?
            if attach {
                do { selection = try await SelectionReader.capture(from: pid ?? 0) }
                catch { selectionError = (error as? SelectionError) ?? .unavailable }
            }
            guard invocation == ticket else { return }
            let context = (mode == .temporary ? temporary : mode.resolve(bundleID: sourceID)).using(service)
            if mode != .temporary { library.discardTemporary(via: provider) }
            guard let next = await library.open(context), invocation == ticket else { return }
            if attach { next.selection = selection }
            open(next, screen: screen)
            if let selectionError { explain(selectionError) }
        }
    }

    func open(_ next: ChatSession, screen: NSScreen?) {
        opening = false
        if let screen { place(on: screen) }
        #if NEKOPANE_DIAGNOSTICS
        PanelPerformance.replay?.end(.resolveAndPlace)
        #endif
        show(next, orderingFront: true)
        #if NEKOPANE_DIAGNOSTICS
        PanelPerformance.replay?.end(.resizeAndResponder)
        #endif
        panel.makeKeyAndOrderFront(nil)
        #if NEKOPANE_DIAGNOSTICS
        PanelPerformance.replay?.end(.orderFront)
        #endif
        if panel.firstResponder !== pane.composer.editor { panel.makeFirstResponder(pane.composer.editor) }
        didChange?()
        signposter.emitEvent("KeyPanel")
    }

    func hide(restore: Bool = true) {
        invocation &+= 1
        opening = false
        switching = false
        guard visible else { return }
        modelQuery?.cancel()
        if pane.showingPalette { pane.palette.close(); pane.updateVisibility() }
        pauseRedraw()
        pane.pause()
        panel.orderOut(nil)
        if restore, let previous, !previous.isTerminated,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            previous.activate(options: [])
        }
        didChange?()
    }

    func switchMode(_ newMode: ChatMode) {
        guard newMode != mode else { return }
        if mode == .temporary { library.discardTemporary(via: provider) }
        mode = newMode
        defaults.set(mode.rawValue, forKey: "context")
        if newMode == .temporary { temporary = .temporary(UUID()) }
        if visible { invoke() }
        didChange?()
    }

    private func newChat() {
        guard let session else { return }
        var context = session.context
        if context.savedScope == nil {
            library.discardTemporary(via: provider)
            temporary = .temporary(UUID())
            context = temporary.using(service)
        }
        show(library.newChat(in: context))
    }

    private func navigate(older: Bool) async {
        let current = invocation
        do {
            if let next = try await library.navigate(older: older), current == invocation, visible { show(next) }
        } catch { storageWarning() }
    }

    func show(_ next: ChatSession, orderingFront: Bool = false) {
        pauseRedraw()
        clearNotice()
        if pane.showingPalette { pane.palette.close() }
        let sameChat = shownSessionID == next.id
        if !sameChat { endComparison() }
        if service != next.context.service {
            service = next.context.service
            defaults.set(service.rawValue, forKey: "service")
        }
        shownSessionID = next.id
        if renderedSession !== next {
            pane.transcript.reset()
            for turn in next.exchanges {
                pane.transcript.beginTurn(question: turn.question.text)
                pane.transcript.append(turn.answer)
                if turn.outcome != .generating { pane.transcript.finish() }
            }
            renderedSession = next
        } else if let deferredAnswer, let turn = next.exchanges.last {
            switch deferredAnswer {
            case .suffix(let bytes):
                let answer = turn.answer
                let tail = bytes == answer.utf8.count
                    ? answer : String(decoding: answer.utf8.suffix(bytes), as: UTF8.self)
                pane.transcript.append(tail)
            case .replace:
                pane.transcript.replaceAnswer(turn.answer)
            }
            if turn.outcome != .generating { pane.transcript.finish() }
        }
        deferredAnswer = nil
        let editor = pane.composer.editor
        if !sameChat || (!editor.hasMarkedText() && editor.string != next.draft) {
            pane.composer.load(next.draft)
        }
        pane.attachment(next.selection)
        next.didUpdate = { [weak self, weak next] update in
            guard let self, let next else { return }
            handle(update, from: next)
        }
        if case .failed(let failure) = next.phase { explain(failure) }
        else if library.loadFailed || next.saveFailed { storageWarning() }
        else if !shortcuts.conflicts.isEmpty {
            notice(localized("A shortcut is in use by another app.", "ほかのアプリがショートカットを使用中です。"),
                   localized("Settings", "設定")) { [weak self] in self?.perform(.settings) }
        }
        library.trim(via: provider)
        pane.state(for: next, pinned: pinned, visible: orderingFront || visible, comparing: comparison?.busy == true)
        displayedPhase = next.phase
        if !orderingFront { didChange?() }
        #if NEKOPANE_DIAGNOSTICS
        PanelPerformance.replay?.end(.finishAndControls)
        #endif
        resize()
        if panel.firstResponder !== editor { panel.makeFirstResponder(editor) }
    }

    private func submit(_ question: Question) {
        guard let session, session.id == shownSessionID else { return }
        guard !isGenerating, !switching else { return }
        endComparison()
        if send(question, to: session) {
            pane.composer.load("")
            pane.attachment(nil)
            panel.makeFirstResponder(pane.composer.editor)
            resize()
        }
    }

    func accountChanged(signedIn: Bool) {
        self.signedIn = signedIn
        if visible, service == .chatGPT, session?.phase == .failed(.authentication) { explain(.authentication) }
    }

    private func handle(_ update: ChatSession.Update, from source: ChatSession) {
        if case .finished = update, source.context.service == .chatGPT, source.phase == .failed(.authentication) {
            signedIn = false
        }
        if source === comparison {
            pane.updateComparison(update, from: source)
            switch update {
            case .began, .finished: refresh()
            default: break
            }
            return
        }
        guard visible, session === source, source === renderedSession else {
            if source === renderedSession {
                switch update {
                case .began: renderedSession = nil
                case .delta(let chunk): deferText(chunk)
                case .replace: deferredAnswer = .replace
                case .state: break
                case .finished: deferredAnswer = deferredAnswer ?? .suffix(utf8Bytes: 0)
                }
            }
            if case .finished = update {
                library.trim(via: provider)
                didChange?()
            }
            return
        }
        switch update {
        case .began(let question):
            cadence = StreamCadence()
            clearNotice()
            signposter.emitEvent("Submit")
            pane.transcript.beginTurn(question: question.text)
            refresh()
            resize(animated: true)
        case .delta(let chunk):
            pendingText.append(chunk)
            scheduleText()
        case .replace(let full):
            cancelRedraw()
            cadence.record()
            pane.transcript.replaceAnswer(full)
            refresh()
            resize()
        case .state: refresh()
        case .finished:
            flushText()
            pane.transcript.finish()
            if case .failed(let failure) = source.phase { explain(failure) }
            else if source.saveFailed { storageWarning() }
            refresh()
            resize()
            signposter.emitEvent("Complete")
        }
    }

    private func scheduleText() {
        let hz = panel.screen?.maximumFramesPerSecond ?? 60
        guard let deadline = cadence.deadline(now: .now, hz: hz) else {
            flushText()
            return
        }
        guard redraw == nil else { return }
        redraw = Task { [weak self] in
            do { try await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.flushText()
        }
    }

    private func deferText(_ text: String) {
        switch deferredAnswer {
        case .replace: break
        case .suffix(let bytes): deferredAnswer = .suffix(utf8Bytes: bytes + text.utf8.count)
        case nil: deferredAnswer = .suffix(utf8Bytes: text.utf8.count)
        }
    }

    private func pauseRedraw() {
        cadence = StreamCadence()
        if !pendingText.isEmpty { deferText(pendingText) }
        cancelRedraw()
    }

    private func cancelRedraw() {
        redraw?.cancel()
        redraw = nil
        pendingText = ""
    }

    private func flushText() {
        guard !pendingText.isEmpty else { return }
        let chunk = pendingText
        cancelRedraw()
        cadence.record()
        pane.transcript.append(chunk)
        if session?.phase == .streaming, displayedPhase != .streaming { refresh() }
        resize()
    }

    private func refresh() {
        guard let session else { return }
        displayedPhase = session.phase
        pane.state(for: session, pinned: pinned, visible: visible, comparing: comparison?.busy == true)
        didChange?()
    }

    private func removeAttachment() {
        guard let session, session.id == shownSessionID else { return }
        session.selection = nil
        pane.attachment(nil)
        resize()
        panel.makeFirstResponder(pane.composer.editor)
    }

    private func regenerate() {
        guard let session, session.id == shownSessionID, !session.busy,
              let question = session.exchanges.last?.question else { return }
        let editor = pane.composer.editor
        if editor.hasMarkedText() || !editor.string.isEmpty || !session.draft.isEmpty || session.selection != nil {
            notice(localized("Send or clear your draft first.", "下書きを送信するか、消去してください。"))
            return
        }
        guard let selection = question.selection else {
            submit(question)
            return
        }
        session.draft = question.text
        session.selection = selection
        clearNotice()
        pane.composer.load(question.text)
        pane.attachment(selection)
        resize()
        panel.makeFirstResponder(editor)
    }

    private func copyAnswer(close: Bool) {
        guard let answer = session?.lastAnswer else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(answer, forType: .string) else {
            notice(localized("Could not copy this answer.", "回答をコピーできませんでした。"))
            return
        }
        if close { hide(); return }
        pane.copy.set("checkmark", localized("Copied", "コピーしました"))
        copied?.cancel()
        copied = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            self?.pane.copy.set("doc.on.doc", localized("Copy answer", "回答をコピー"))
        }
    }

    private func currentScreen() -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    private func screenKey(_ screen: NSScreen) -> String {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.stringValue ?? NSStringFromRect(screen.frame)
    }

    private func place(on screen: NSScreen) {
        let frame = savedFrames[screenKey(screen)]
        let defaultWidth = CGFloat(defaults.double(forKey: "panelWidth"))
        let width = frame?.width ?? (defaultWidth > 0 ? max(390, defaultWidth) : 652)
        placement = PanelPlacement(screen: screen.visibleFrame, width: width, prior: frame, petHeight: petHeight)
    }

    func resize(animated: Bool = false) {
        guard let placement, !panel.inLiveResize else { return }
        let height: CGFloat
        if let manualHeight, session?.exchanges.isEmpty == false, !pane.showingPalette {
            height = max(manualHeight, pane.minimumHeight(width: placement.width))
        } else {
            height = pane.preferredHeight(width: placement.width, limit: placement.heightLimit)
        }
        let target = placement.rect(height: min(placement.heightLimit, height))
        guard panel.frame != target else { return }
        positioning = true
        defer { positioning = false }
        if animated, visible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
    }

    @objc private func screensChanged() {
        guard visible, let screen = panel.screen ?? currentScreen() else { return }
        place(on: screen)
        resize()
    }

    func windowDidMove(_ notification: Notification) {
        guard let screen = panel.screen, visible else { return }
        frameChanged?()
        if !positioning, NSEvent.pressedMouseButtons & 1 == 1, !panel.inLiveResize {
            savedFrames[screenKey(screen)] = panel.frame
            place(on: screen)
        }
    }

    func windowDidResize(_ notification: Notification) { frameChanged?() }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let screen = panel.screen else { return }
        savedFrames[screenKey(screen)] = panel.frame
        defaults.set(panel.frame.width, forKey: "panelWidth")
        if session?.exchanges.isEmpty == false { manualHeight = max(220, panel.frame.height) }
        place(on: screen)
        resize()
    }

    @objc private func noticeClicked() { noticeHandler?() }

    private func clearNotice() {
        pane.showNotice()
        noticeHandler = nil
    }

    func notice(_ text: String, _ button: String = "", action: (() -> Void)? = nil) {
        noticeHandler = action
        pane.showNotice(text, button: button)
        resize()
    }

    private func storageWarning() {
        notice(localized("Local history is unavailable. This conversation may not be saved.",
                         "履歴を開けません。会話が保存されない可能性があります。"))
    }
}

private extension PanelController {
    func showCommands() {
        typealias Entry = CommandPalette.Entry
        func item(_ title: String, _ command: Command) -> Entry {
            Entry(title, shortcuts.label(command)) { [weak self] in self?.perform(command) }
        }
        var rows: [Entry] = [
            item(localized("New conversation", "新規会話"), .newChat),
            item(localized("Choose AI and model", "AI とモデルを選択"), .chooseModel),
            item(localized("Ask another AI or compare", "別の AI に質問・比較"), .askAnother),
            item(pinned ? localized("Unpin", "固定を解除") : localized("Keep on top", "最前面に固定"), .pin)
        ]
        if session?.context.savedScope != nil {
            rows.append(Entry(localized("Conversation history", "会話履歴")) { [weak self] in
                Task { await self?.showHistory() }
            })
        }
        if session?.selection != nil {
            rows.append(Entry(localized("Remove attachment", "添付を外す")) { [weak self] in self?.removeAttachment() })
        }
        if session?.lastAnswer != nil {
            rows.append(item(localized("Copy answer and hide", "回答をコピーして閉じる"), .copyAndHide))
        }
        if let session, !isGenerating, !session.exchanges.isEmpty {
            rows.append(Entry(session.retryLabel) { [weak self] in self?.regenerate() })
        }
        if isGenerating { rows.append(item(localized("Stop generating", "生成を停止"), .stop)) }
        for target in ChatMode.allCases where target != mode {
            rows.append(Entry(target.label) { [weak self] in self?.switchMode(target) })
        }
        rows.append(item(localized("Settings…", "設定…"), .settings))
        if !isGenerating && session?.exchanges.isEmpty == false && session?.context.savedScope != nil {
            rows.append(Entry(localized("Delete local conversation…", "ローカルの会話を削除…")) { [weak self] in
                self?.confirmDeletion()
            })
        }
        rows.append(item(localized("Hide NekoPane", "NekoPane を隠す"), .hide))
        present(rows, prompt: localized("Find a command", "コマンドを検索"))
    }

    func present(_ actions: [CommandPalette.Entry], prompt: String) {
        pane.palette.present(actions, prompt: prompt)
        pane.updateVisibility()
        resize()
        panel.makeFirstResponder(pane.palette.search)
    }

    func dismissPalette() {
        modelQuery?.cancel()
        pane.palette.close()
        pane.updateVisibility()
        resize()
        panel.makeFirstResponder(pane.composer.editor)
    }

    func showHistory() async {
        guard let current = session else { return }
        do {
            let history = try await library.history()
            guard visible, current === session else { return }
            let choices = history.map { item in
                let name = item.title.isEmpty ? localized("New conversation", "新しい会話") : item.title
                return CommandPalette.Entry(name, item.id == current.id ? "✓" : "") { [weak self] in
                    guard let self else { return }
                    Task { [self] in
                        if let next = await library.open(current.context, id: item.id), visible { show(next) }
                    }
                }
            }
            present(choices, prompt: localized("Find a conversation", "履歴を検索"))
        } catch { storageWarning() }
    }

    func confirmDeletion() {
        guard let session, session.id == shownSessionID, !session.busy else { return }
        notice(
            localized("Delete from NekoPane? Codex and provider records may remain.",
                      "NekoPane の履歴から削除しますか？ Codex やプロバイダー側の記録は残る場合があります。"),
            localized("Delete", "削除")
        ) { [weak self, weak session] in
            guard let self, let session, self.session === session, !session.busy else { return }
            clearNotice()
            Task { [self] in
                do {
                    try await library.deleteCurrent(ifMatching: session, via: provider)
                    guard visible, !opening, session.id == shownSessionID, library.current == nil else { return }
                    show(library.newChat(in: session.context))
                } catch {
                    if visible, !opening, self.session === session { storageWarning() }
                }
            }
        }
    }

    func explain(_ error: SelectionError) {
        switch error {
        case .denied:
            notice(localized("Allow Accessibility access to attach selected text.",
                             "選択範囲を添付するには、アクセシビリティの許可が必要です。"),
                   localized("Privacy Settings", "プライバシー設定")) {
                if let link = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(link)
                }
            }
        case .protected:
            notice(localized("This field is protected. Nothing was attached.",
                             "保護された入力欄のため、添付しませんでした。"))
        case .empty:
            notice(localized("Select some text first.", "先にテキストを選択してください。"))
        case .unavailable:
            notice(localized("This app did not expose a selection. You can paste it here.",
                             "選択範囲を取得できませんでした。ここに貼り付けてください。"))
        }
    }

    func explain(_ error: ChatFailure) {
        if service != .chatGPT {
            let message: String
            switch (service, error) {
            case (_, .cancelled): return
            case (.claude, .authentication):
                message = localized("Sign in to Claude Code in Terminal, then retry.", "ターミナルで Claude Code にログインしてから再試行してください。")
            case (.claude, .unavailable), (.claude, .protocolError), (.claude, .processExited):
                message = localized("Check your Claude Code installation, version and model.", "Claude Code の場所、バージョン、モデルを確認してください。")
            case (_, .rateLimited):
                message = localized("Usage limit reached. Try again later.", "利用上限です。時間をおいて再試行してください。")
            case (_, .timeout):
                message = localized("The request timed out.", "タイムアウトしました。")
            case (.ollama, _):
                message = localized("Start Ollama and check your installed model.", "Ollama を起動し、インストール済みのモデル名を確認してください。")
            default:
                message = localized("Claude could not complete this answer. Check your connection.", "Claude の回答を取得できませんでした。接続を確認してください。")
            }
            notice(message, localized("Settings", "設定")) { [weak self] in self?.perform(.settings) }
            return
        }
        switch error {
        case .authentication where signedIn:
            notice(localized("Signed in. Retry your question.", "ログインしました。質問を再送できます。"),
                   localized("Retry", "再試行")) { [weak self] in self?.regenerate() }
        case .authentication:
            notice(localized("Sign in with ChatGPT, then retry your question.",
                             "ChatGPT にログインしてから、もう一度送信してください。"),
                   localized("Sign in", "ログイン")) { [weak self] in self?.perform(.settings) }
        case .unavailable, .protocolError:
            notice(error == .unavailable
                   ? localized("Check the Codex CLI location and selected model.", "Codex CLI の場所とモデルを確認してください。")
                   : localized("This Codex version or configuration is incompatible.", "Codex のバージョンまたは設定に互換性がありません。"),
                   localized("Settings", "設定")) { [weak self] in self?.perform(.settings) }
        case .resumeFailed:
            notice(localized("Codex couldn’t reopen this thread. Start a new conversation.",
                             "Codex の履歴を復元できませんでした。新しい会話を開始してください。"),
                   localized("New chat", "新しい会話")) { [weak self] in self?.newChat() }
        case .cancelled: break
        default:
            let message: String
            switch error {
            case .network: message = localized("Check your internet connection.", "ネットワーク接続を確認してください。")
            case .rateLimited: message = localized("Usage limit reached. Try again later.", "利用上限です。時間をおいて再度お試しください。")
            case .processExited: message = localized("Codex stopped unexpectedly. Retry to restart it.", "Codex が予期せず終了しました。再試行すると再起動します。")
            case .timeout: message = localized("Codex timed out. Check your connection.", "タイムアウトしました。接続を確認してください。")
            case .busy: message = localized("Codex is busy. Wait for the current operation.", "Codex は処理中です。少しお待ちください。")
            default: message = localized("The answer could not be completed.", "回答を完了できませんでした。")
            }
            notice(message, localized("Retry", "再試行")) { [weak self] in self?.regenerate() }
        }
    }
}

extension ChatMode {
    var label: String {
        switch self {
        case .global: localized("Global context", "すべてのアプリで共有")
        case .perApp: localized("Per-app context", "アプリごとの会話")
        case .temporary: localized("Temporary chat", "一時チャット")
        }
    }
}

extension PanelController {
    static let claudeModels = ["sonnet", "opus", "haiku"]

    func shutdownProviders() async {
        await (ollama as? OllamaClient)?.shutdown()
        await (claude as? ClaudeClient)?.shutdown()
    }

    private func selectedModel(_ target: ChatService) -> String? {
        switch target {
        case .chatGPT: return model
        case .claude: return defaults.string(forKey: "claudeModel")
        case .ollama: return defaults.string(forKey: "ollamaModel") ?? OllamaClient.defaultModel
        }
    }

    private func send(_ question: Question, to chat: ChatSession) -> Bool {
        let target = chat.context.service
        let client: any AnswerProvider = switch target {
        case .chatGPT: provider
        case .claude: claude
        case .ollama: ollama
        }
        return chat.send(question, via: client, model: selectedModel(target)) != nil
    }

    private func selectService(_ target: ChatService) {
        switching = true
        Task { await switchService(target) }
    }

    func switchService(_ target: ChatService) async {
        guard let current = session, current.id == shownSessionID else { switching = false; return }
        invocation &+= 1
        let ticket = invocation
        opening = false
        switching = true
        defer { if invocation == ticket { switching = false } }
        let context = current.context.using(target)
        guard let chat = await library.open(context), ticket == invocation else { return }
        show(chat)
    }

    @objc private func chooseModel() {
        guard !pane.composer.editor.hasMarkedText() else { return }
        modelQuery?.cancel()
        showModels([])
        let target = service
        modelQuery = Task { [weak self] in
            let names: [String]?
            switch target {
            case .chatGPT: names = try? await (self?.provider as? CodexClient)?.models()
            case .ollama: names = try? await (self?.ollama as? OllamaClient)?.models()
            case .claude: return
            }
            guard let names, !Task.isCancelled, let self, self.pane.showingPalette,
                  self.pane.palette.search.stringValue.isEmpty, self.service == target else { return }
            self.showModels(names)
        }
    }

    private func showModels(_ models: [String]) {
        typealias Entry = CommandPalette.Entry
        let target = service
        let choices: [(ChatService, Command)] = [(.chatGPT, .chatGPT), (.claude, .claude), (.ollama, .ollama)]
        var entries = choices.map { item, command in
            Entry((item == target ? "✓  " : "") + item.title, shortcuts.label(command)) { [weak self] in
                self?.perform(command)
            }
        }
        let current = selectedModel(target)
        var names = target == .claude ? Self.claudeModels : models
        if let current, !names.contains(current) { names.append(current) }
        if target != .ollama { names.insert("", at: 0) }
        for name in names {
            let label = name.isEmpty ? localized("Default", "既定値") : name
            entries.append(Entry(target.title + "  ·  " + label, name == (current ?? "") ? "✓" : "") { [weak self] in
                guard let self, service == target else { return }
                let value = name.isEmpty ? nil : name
                switch target {
                case .chatGPT:
                    model = value
                    defaults.set(value, forKey: "model")
                case .claude: defaults.set(value, forKey: "claudeModel")
                case .ollama: defaults.set(value, forKey: "ollamaModel")
                }
            })
        }
        entries.append(Entry(localized("Configure models…", "モデルの設定…")) { [weak self] in
            self?.hide(restore: false)
            self?.showSettings?(target == .chatGPT ? .account : .providers)
        })
        present(entries, prompt: localized("Choose AI or model", "AI またはモデルを選択"))
    }

    private func askAnother() {
        guard !switching, let chat = session, chat.id == shownSessionID else { return }
        let draft = pane.composer.editor.string
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? chat.exchanges.last?.question : Question(draft, selection: chat.selection)
        guard let question else {
            notice(localized("Type a question first.", "まず質問を入力してください。"))
            return
        }
        var entries = ChatService.allCases.filter { $0 != service }.map { target in
            CommandPalette.Entry(localized("Review for ", "送信内容を確認  ·  ") + target.title) { [weak self] in
                self?.stage(question, for: target)
            }
        }
        entries.append(CommandPalette.Entry(localized("Compare ChatGPT and Claude…", "ChatGPT と Claude で比較…")) { [weak self] in
            self?.stage(question, for: .chatGPT, compare: true)
        })
        present(entries, prompt: localized("Only this question and its attachment", "この質問と添付だけを使用"))
    }

    // A fresh destination excludes both source history and unrelated target threads.
    func stage(_ question: Question, for target: ChatService, compare: Bool = false, replaceTemporary: Bool = false) {
        guard let current = session, current.id == shownSessionID else { return }
        let context = current.context.using(target)
        let targets: [ChatService] = compare ? [.chatGPT, .claude] : [target]
        for item in targets {
            guard let other = library.selectedChat(in: current.context.using(item)) else { continue }
            if other.busy || (other !== current && (!other.draft.isEmpty || other.selection != nil)) {
                notice(localized("Finish generating or clear the destination draft first.",
                                 "先に送信先の生成を完了するか、下書きを消してください。"))
                return
            }
        }
        if context.savedScope == nil {
            let hasMessages = targets.contains { item in
                library.selectedChat(in: context.using(item))?.exchanges.isEmpty == false
            }
            if hasMessages && !replaceTemporary {
                let names = targets.map { $0.title }.joined(separator: " / ")
                notice(localized("Start a fresh temporary chat and clear previous messages for ",
                                 "次の一時チャットを消去して、新しい会話を開始しますか？ ") + names,
                       localized("Start fresh", "新しく開始")) { [weak self, weak current] in
                    guard let self, let current, current === session else { return }
                    stage(question, for: target, compare: compare, replaceTemporary: true)
                }
                return
            }
            library.discardTemporary(via: provider, in: context)
        }
        let chat = library.newChat(in: context)
        chat.draft = question.text
        chat.selection = question.selection
        show(chat)
        if compare {
            notice(localized("Send this question and attachment to ChatGPT and Claude? Return sends to ChatGPT only.",
                             "この質問と添付を ChatGPT と Claude に送りますか？ Return は ChatGPT のみに送信します。"),
                   localized("Send to both", "両方に送信")) { [weak self, weak chat] in
                guard let self, let chat, session === chat, !switching, !chat.busy, chat.exchanges.isEmpty,
                      !pane.composer.editor.hasMarkedText() else { return }
                let reviewed = Question(pane.composer.editor.string, selection: chat.selection)
                guard !reviewed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                let side = context.using(.claude)
                if side.savedScope == nil { library.discardTemporary(via: provider, in: side) }
                let other = library.newComparison(in: side)
                submit(reviewed)
                comparison = other
                pane.startComparison()
                other.didUpdate = { [weak self, weak other] update in
                    guard let self, let other else { return }
                    handle(update, from: other)
                }
                _ = send(reviewed, to: other)
                resize()
            }
        } else {
            notice(localized("Review before sending to ", "送信前に内容を確認してください  ·  ") + target.title)
        }
    }

    private func endComparison() {
        guard comparison != nil else { return }
        comparison = nil
        pane.endComparison()
        if session?.id == shownSessionID { refresh() }
        resize()
    }
}
