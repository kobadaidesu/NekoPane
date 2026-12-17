import AppKit
import NekoCore

@MainActor
final class PaneView: NSView {
    let transcript = TranscriptView(frame: .zero)
    let composer = Composer(frame: .zero)
    let palette = CommandPalette(frame: .zero)
    let pin = SymbolButton("pin", localized("Pin", "最前面に固定"))
    let copy = SymbolButton("doc.on.doc", localized("Copy answer", "回答をコピー"))
    let retry = SymbolButton("arrow.clockwise", localized("Regenerate", "再生成"))
    let commands = SymbolButton("ellipsis", localized("Commands", "コマンド"))
    let removeAttachment = SymbolButton("xmark.circle.fill", localized("Remove attachment", "添付を外す"))
    let noticeAction = NSButton(title: "", target: nil, action: nil)
    private let separator = NSBox()
    private let hint = Hint(labelWithString: "")
    private let indicator = NSProgressIndicator()
    private let selection = NSScrollView()
    private let selectionText = NSTextView(usingTextLayoutManager: true)
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let drag = DragStrip()
    private var hasTranscript = false
    private var hasSelection = false
    private var showsStatus = false
    private var noticeHeight: CGFloat = 0
    private var tools: [NSView] { [pin, copy, retry, commands, hint, indicator] }

    override var isFlipped: Bool { true }
    var showingPalette: Bool { !palette.isHidden }

    override init(frame: NSRect) {
        super.init(frame: frame)
        separator.boxType = .separator
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isDisplayedWhenStopped = false
        indicator.setAccessibilityElement(false)
        selection.drawsBackground = false
        selection.hasVerticalScroller = true
        selection.autohidesScrollers = true
        selectionText.drawsBackground = false
        selectionText.isEditable = false
        selectionText.isSelectable = true
        selectionText.isVerticallyResizable = true
        selectionText.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        selectionText.autoresizingMask = .width
        selectionText.textContainer?.widthTracksTextView = true
        selectionText.textContainerInset = NSSize(width: 0, height: 3)
        selectionText.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        selectionText.textColor = .secondaryLabelColor
        selectionText.setAccessibilityLabel(localized("Selected text", "選択したテキスト"))
        selection.documentView = selectionText
        notice.font = .systemFont(ofSize: 13)
        notice.textColor = .secondaryLabelColor
        notice.maximumNumberOfLines = 0
        noticeAction.bezelStyle = .rounded
        noticeAction.controlSize = .small
        let views: [NSView] = [transcript, drag, composer, separator, selection, removeAttachment, notice, noticeAction]
        for view in views + tools + [palette] { addSubview(view) }
        updateVisibility()
    }

    func showNotice(_ text: String = "", button: String = "") {
        if text.isEmpty, notice.stringValue.isEmpty { return }
        notice.stringValue = text
        noticeAction.title = button
        noticeAction.sizeToFit()
        updateVisibility()
        if !text.isEmpty {
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ])
        }
    }

    func attachment(_ text: String?) {
        if text == nil, !hasSelection { return }
        hasSelection = text != nil
        selectionText.string = text ?? ""
        selectionText.scrollToBeginningOfDocument(nil)
        updateVisibility()
    }

    func state(for session: ChatSession, pinned: Bool, visible: Bool) {
        hasTranscript = !session.exchanges.isEmpty
        let temporary = session.context.savedScope == nil
        composer.configure(expanded: hasTranscript, generating: session.busy, temporary: temporary)
        let label = pinned ? localized("Unpin", "固定を解除") : localized("Pin", "最前面に固定")
        pin.set(pinned ? "pin.fill" : "pin", label)
        pin.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        showsStatus = hasTranscript || pinned
        copy.isEnabled = session.lastAnswer != nil
        retry.isEnabled = !session.busy && hasTranscript
        retry.set("arrow.clockwise", session.retryLabel)
        switch session.phase {
        case .waiting: hint.stringValue = localized("Thinking…", "考え中…")
        case .streaming: hint.stringValue = ""
        case .stopping: hint.stringValue = localized("Stopping…", "停止中…")
        case .ready, .failed:
            switch session.exchanges.last?.outcome {
            case .stopped: hint.stringValue = localized("Stopped", "停止しました")
            case .interrupted: hint.stringValue = localized("Interrupted", "前回の生成が中断されました")
            default: hint.stringValue = temporary ? localized("Temporary", "一時チャット") : ""
            }
        }
        if visible && (session.phase == .waiting || session.phase == .stopping) {
            indicator.startAnimation(nil)
        } else {
            indicator.stopAnimation(nil)
        }
        updateVisibility()
    }

    func pause() { indicator.stopAnimation(nil) }

    func updateVisibility() {
        let covering = showingPalette
        transcript.isHidden = covering || !hasTranscript
        composer.isHidden = covering
        drag.isHidden = covering
        for view in tools { view.isHidden = covering || !showsStatus }
        selection.isHidden = covering || !hasSelection
        removeAttachment.isHidden = selection.isHidden
        notice.isHidden = covering || notice.stringValue.isEmpty
        noticeAction.isHidden = notice.isHidden || noticeAction.title.isEmpty
        separator.isHidden = covering || !(hasTranscript || hasSelection || showsStatus || !notice.isHidden)
        needsLayout = true
    }

    private var toolHeight: CGFloat { showsStatus ? 34 : 0 }
    private var selectionHeight: CGFloat { hasSelection ? 86 : 0 }

    func minimumHeight(width: CGFloat) -> CGFloat {
        footerHeight(width: width) + (hasTranscript ? 53 : 0)
    }

    func preferredHeight(width: CGFloat, limit: CGFloat) -> CGFloat {
        if showingPalette { return min(limit, palette.preferredHeight) }
        let chrome = footerHeight(width: width)
        guard hasTranscript else { return min(limit, max(64, chrome)) }
        let room = max(0, limit - chrome)
        let textHeight = transcript.preferredHeight(width: width, limit: room)
        return min(limit, chrome + max(48, textHeight + 5))
    }

    private func footerHeight(width: CGFloat) -> CGFloat {
        if notice.isHidden {
            noticeHeight = 0
        } else {
            let space = noticeAction.isHidden ? 0 : noticeAction.frame.width + 8
            let textWidth = max(100, width - 36 - space)
            let box = NSSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
            noticeHeight = max(40, ceil(notice.cell?.cellSize(forBounds: NSRect(origin: .zero, size: box)).height ?? 20) + 20)
        }
        return composer.height(width: width) + toolHeight + selectionHeight + noticeHeight
    }

    override func layout() {
        super.layout()
        if showingPalette {
            palette.frame = bounds
            return
        }
        let w = bounds.width
        let bottom = footerHeight(width: w)
        let y = max(0, bounds.height - bottom)
        transcript.frame = NSRect(x: 0, y: 5, width: w, height: max(0, y - 5))
        drag.frame = NSRect(x: 24, y: 0, width: w - 48, height: hasTranscript ? 9 : 12)
        copy.frame = NSRect(x: 11, y: y, width: 30, height: 28)
        retry.frame = NSRect(x: 43, y: y, width: 30, height: 28)
        pin.frame = NSRect(x: w - 75, y: y, width: 30, height: 28)
        commands.frame = NSRect(x: w - 43, y: y, width: 30, height: 28)
        indicator.frame = NSRect(x: 85, y: y + 6, width: 16, height: 16)
        hint.frame = NSRect(x: 109, y: y + 5, width: max(20, w - 210), height: 20)
        let selectionY = y + toolHeight
        selection.frame = NSRect(x: 13, y: selectionY + 9, width: w - 58, height: 69)
        removeAttachment.frame = NSRect(x: w - 41, y: selectionY + 6, width: 28, height: 28)
        let noticeY = selectionY + selectionHeight
        let buttonWidth = noticeAction.isHidden ? 0 : noticeAction.frame.width
        notice.frame = NSRect(x: 18, y: noticeY + 10, width: max(10, w - 44 - buttonWidth),
                              height: max(0, noticeHeight - 16))
        noticeAction.setFrameOrigin(NSPoint(x: w - 17 - buttonWidth,
                                            y: noticeY + floor((noticeHeight - noticeAction.frame.height) / 2)))
        let inputY = hasTranscript || showsStatus || hasSelection || noticeHeight > 0 ? noticeY + noticeHeight : 0
        separator.frame = NSRect(x: 15, y: inputY, width: w - 30, height: 1)
        composer.frame = NSRect(x: 0, y: inputY, width: w, height: max(0, bounds.height - inputY))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

extension ChatSession {
    var retryLabel: String {
        exchanges.last?.question.selection == nil
            ? localized("Regenerate", "再生成")
            : localized("Review question and selection…", "質問と選択範囲を確認…")
    }
}
