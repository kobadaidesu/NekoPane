import AppKit

@MainActor
final class SymbolButton: NSButton {
    var invoke: (() -> Void)?
    private let points: CGFloat
    private var hover: NSTrackingArea?
    private var currentSymbol = ""

    init(_ symbol: String, _ label: String, size: CGFloat = 14) {
        points = size
        super.init(frame: .zero)
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        setButtonType(.momentaryChange)
        focusRingType = .none
        contentTintColor = .secondaryLabelColor
        set(symbol, label)
        target = self
        action = #selector(pressed)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
    }

    func set(_ symbol: String, _ label: String) {
        guard currentSymbol != symbol || toolTip != label else { return }
        currentSymbol = symbol
        let config = NSImage.SymbolConfiguration(pointSize: points, weight: .medium)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(config)
        toolTip = label
        setAccessibilityLabel(label)
    }

    override func updateTrackingAreas() {
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        hover = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        if isEnabled { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor }
    }

    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
    @objc private func pressed() { invoke?() }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

@MainActor
final class Hint: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class DragStrip: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

@MainActor
final class Composer: NSView, NSTextViewDelegate {
    let editor = NSTextView(usingTextLayoutManager: true)
    let serviceButton = NSButton(title: "ChatGPT", target: nil, action: nil)
    let submit = SymbolButton("arrow.up.circle.fill", localized("Send", "送信"), size: 25)
    private let scroll = NSScrollView()
    private let placeholder = Hint(labelWithString: "")
    private(set) var expanded = false
    var changed: ((String) -> Void)?
    var canSend = false
    var generating = false
    var canScroll: Bool { !editor.string.isEmpty && editor.bounds.height > scroll.contentSize.height + 1 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.heightTracksTextView = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.delegate = self
        scroll.documentView = editor
        placeholder.textColor = .secondaryLabelColor
        placeholder.setAccessibilityElement(false)
        addSubview(scroll)
        addSubview(placeholder)
        serviceButton.bezelStyle = .recessed
        serviceButton.controlSize = .small
        serviceButton.font = .systemFont(ofSize: 12, weight: .medium)
        serviceButton.toolTip = localized("Choose AI and model", "AI とモデルを選択")
        addSubview(serviceButton)
        addSubview(submit)
        configure(expanded: false, generating: false, temporary: false)
    }

    func configure(expanded: Bool, generating: Bool, temporary: Bool) {
        if expanded != self.expanded || editor.font?.pointSize != (expanded ? 16 : 19) {
            self.expanded = expanded
            let font = NSFont.systemFont(ofSize: expanded ? 16 : 19)
            editor.font = font
            placeholder.font = font
        }
        if generating != self.generating {
            self.generating = generating
            submit.set(generating ? "stop.circle.fill" : "arrow.up.circle.fill",
                       generating ? localized("Stop", "生成を停止") : localized("Send", "送信"))
        }
        let prompt = if temporary {
            localized("Temporary chat", "一時チャット")
        } else if expanded {
            localized("Ask a follow-up", "続けて質問する")
        } else {
            localized("Ask anything", "質問を入力")
        }
        if placeholder.stringValue != prompt {
            placeholder.stringValue = prompt
            editor.setAccessibilityLabel(prompt)
        }
        refresh()
    }

    func load(_ value: String) {
        editor.breakUndoCoalescing()
        editor.undoManager?.removeAllActions()
        editor.string = value
        editor.setSelectedRange(NSRange(location: value.utf16.count, length: 0))
        refresh()
    }

    func textDidChange(_ notification: Notification) {
        refresh()
        changed?(editor.string)
    }

    private func refresh() {
        canSend = !editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        submit.isEnabled = generating || canSend
        submit.contentTintColor = generating || canSend ? .controlAccentColor : .tertiaryLabelColor
        placeholder.isHidden = !editor.string.isEmpty
        needsLayout = true
    }

    private var left: CGFloat { expanded ? 17 : 21 }

    private func textHeight(width: CGFloat) -> CGFloat {
        let minimum: CGFloat = expanded ? 22 : 26
        guard !editor.string.isEmpty else { return minimum }
        let box = NSSize(width: max(10, width - left - 132), height: 130)
        if editor.frame.width != box.width { editor.setFrameSize(NSSize(width: box.width, height: editor.frame.height)) }
        guard let layout = editor.textLayoutManager else { return minimum }
        layout.ensureLayout(for: CGRect(origin: .zero, size: box))
        return min(130, max(minimum, ceil(layout.usageBoundsForTextContainer.maxY) + 2))
    }

    func height(width: CGFloat) -> CGFloat { textHeight(width: width) + (expanded ? 30 : 38) }

    override func layout() {
        super.layout()
        let h = min(bounds.height, textHeight(width: bounds.width))
        scroll.frame = NSRect(x: left, y: floor((bounds.height - h) / 2),
                              width: max(10, bounds.width - left - 132), height: h)
        serviceButton.frame = NSRect(x: bounds.width - 127, y: floor((bounds.height - 26) / 2), width: 76, height: 26)
        placeholder.sizeToFit()
        placeholder.setFrameSize(NSSize(width: min(placeholder.frame.width, scroll.frame.width),
                                        height: placeholder.frame.height))
        placeholder.setFrameOrigin(NSPoint(x: left - 2, y: floor((bounds.height - placeholder.frame.height) / 2) + 1))
        submit.frame = NSRect(x: bounds.width - 47, y: floor((bounds.height - 34) / 2), width: 34, height: 34)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
