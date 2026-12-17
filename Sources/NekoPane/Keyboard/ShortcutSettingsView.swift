import AppKit
import NekoCore

@MainActor
final class ShortcutSettingsView: NSView {
    private let shortcuts: Shortcuts
    private let language: AppLanguage
    private let status = NSTextField(wrappingLabelWithString: "")
    private let reset = NSButton(title: "", target: nil, action: nil)
    private let divider = NSBox()
    private var rows: [(command: Command, label: NSTextField, button: NSButton)] = []
    private var recording: Command?

    init(shortcuts: Shortcuts, language: AppLanguage = .current) {
        self.shortcuts = shortcuts
        self.language = language
        super.init(frame: .init(x: 0, y: 0, width: 460, height: 450))
        for command in Command.allCases {
            let label = NSTextField(labelWithString: "")
            let button = NSButton(title: "", target: self, action: #selector(startRecording))
            button.controlSize = .small
            rows.append((command, label, button))
            addSubview(label)
            addSubview(button)
        }
        divider.boxType = .separator
        reset.title = language.text("Restore Defaults", "デフォルトに戻す")
        reset.controlSize = .small
        reset.target = self
        reset.action = #selector(restore)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        addSubview(divider)
        addSubview(status)
        addSubview(reset)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { recording != nil }

    override func layout() {
        super.layout()
        let step = min(30, floor((bounds.height - 74) / CGFloat(rows.count)))
        let buttonHeight = min(23, max(0, step - 2))
        let width = bounds.width - 36
        var y: CGFloat = 12
        for row in rows {
            row.label.frame = NSRect(x: 18, y: y + (step - 18) / 2, width: width - 138, height: 18)
            row.button.frame = NSRect(x: bounds.width - 148, y: y + (step - buttonHeight) / 2,
                                      width: 132, height: buttonHeight)
            y += step
            if row.command == .attach {
                divider.frame = NSRect(x: 18, y: y + 3, width: width, height: 1)
                y += 8
            }
        }
        status.frame = NSRect(x: 18, y: y + 6, width: width - 136, height: 44)
        reset.frame = NSRect(x: bounds.width - 148, y: y + 4, width: 132, height: 24)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        cancelRecording()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        if let newWindow {
            NotificationCenter.default.addObserver(
                self, selector: #selector(endCapture), name: NSWindow.didResignKeyNotification, object: newWindow
            )
        }
    }

    override func resignFirstResponder() -> Bool {
        cancelRecording()
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording != nil, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording != nil else { return super.keyDown(with: event) }
        if !event.isARepeat { record(Shortcut(event: event)) }
    }

    @objc private func startRecording(_ sender: NSButton) {
        guard let command = rows.first(where: { $0.button === sender })?.command else { return }
        if recording == command { cancelRecording(); return }
        recording = command
        guard window?.makeFirstResponder(self) == true else { cancelRecording(); return }
        shortcuts.recorder = self
        refresh()
    }

    @objc private func endCapture(_ note: Notification) { cancelRecording() }

    private func cancelRecording() {
        guard recording != nil else { return }
        recording = nil
        shortcuts.recorder = nil
        refresh()
    }

    func record(_ shortcut: Shortcut) {
        guard let command = recording else { return }
        cancelRecording()
        guard shortcut != Shortcut(53) else { return }
        do {
            try shortcuts.set(shortcut, for: command)
            refresh()
        } catch {
            refresh(error: error)
        }
    }

    @objc private func restore() {
        cancelRecording()
        do {
            try shortcuts.restoreDefaults()
            refresh()
        } catch {
            refresh(error: error)
        }
    }

    private func refresh(error: Error? = nil) {
        let conflicts = shortcuts.conflicts
        for row in rows {
            let title = language.title(for: row.command)
            let occupied = conflicts.contains(row.command)
            row.label.stringValue = occupied ? language.text("\(title) (in use)", "\(title)（競合）") : title
            row.label.textColor = occupied ? .systemRed : .labelColor
            row.button.title = recording == row.command
                ? language.text("Press keys…", "キーを押す…") : shortcuts.label(row.command)
            row.button.toolTip = occupied ? message(for: ShortcutError.unavailable) : title
            row.button.setAccessibilityLabel(language.text(
                "Change shortcut for \(row.label.stringValue), \(row.button.title)",
                "「\(row.label.stringValue)」のショートカットを変更、\(row.button.title)"))
        }

        status.textColor = .secondaryLabelColor
        if let error {
            status.textColor = .systemRed
            status.stringValue = message(for: error)
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
                .announcement: status.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ])
        } else if recording != nil {
            status.stringValue = language.text("Press your new shortcut. Press Esc to cancel.",
                                               "新しいショートカットを押してください。Esc でキャンセルします。")
        } else if !conflicts.isEmpty {
            status.textColor = .systemRed
            status.stringValue = language.text("Select a shortcut marked “in use” to change it.",
                                               "「競合」と表示されたショートカットを選んで変更してください。")
        } else {
            status.stringValue = language.text("The first two shortcuts work in any app. Select a shortcut to change it.",
                                               "上の 2 項目はどのアプリでも使えます。変更するにはショートカットを選んでください。")
        }
    }

    private func message(for error: Error) -> String {
        switch error {
        case ShortcutError.inUse(let command):
            let title = language.title(for: command)
            return language.text("Already assigned to “\(title)”.", "「\(title)」に割り当て済みです。")
        case ShortcutError.modifierRequired:
            return language.text("Include Command, Control, or Option.", "⌘、⌃、⌥ のいずれかを組み合わせてください。")
        case ShortcutError.reserved:
            return language.text("macOS uses this shortcut. Choose another.",
                                 "macOS が使用中です。別の組み合わせを選んでください。")
        case ShortcutError.unsupported:
            return language.text("Choose another key.", "別のキーを選んでください。")
        default:
            return language.text("Shortcut unavailable. Try another combination.",
                                 "このショートカットは使えません。別の組み合わせを試してください。")
        }
    }
}
