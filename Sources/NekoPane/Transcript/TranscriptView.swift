import AppKit
import NekoCore

@MainActor
final class TranscriptView: NSView, NSTextViewDelegate {
    private let scroll = NSScrollView()
    private let text = NSTextView(usingTextLayoutManager: true)
    private var stream = MarkdownStream()
    private var answerStart = 0
    private var previewStart = 0
    private var codeGroup: String?
    private var follow = true
    private var changingLayout = false
    private var cappedSize: NSSize?

    var displayedText: String { text.string }
    var canScroll: Bool { !isHidden && bounds.height > 0 && text.bounds.height > scroll.contentSize.height + 1 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        addSubview(scroll)

        text.frame = scroll.contentView.bounds
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = .width
        text.textContainerInset = TranscriptStyle.margin
        text.textContainer?.heightTracksTextView = false
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.allowsUndo = false
        text.linkTextAttributes = [.foregroundColor: TranscriptStyle.link, .underlineStyle: 0]
        text.delegate = self
        text.setAccessibilityLabel(TranscriptStyle.japanese ? "会話" : "Conversation")
        scroll.documentView = text
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
            object: scroll.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func reset() {
        stream = MarkdownStream()
        codeGroup = nil
        answerStart = 0
        previewStart = 0
        cappedSize = nil
        follow = true
        replaceTail(from: 0, with: NSAttributedString(string: ""))
        text.setSelectedRange(NSRange(location: 0, length: 0))
    }

    func beginTurn(question: String) {
        finish()
        follow = true
        let start = text.textStorage?.length ?? 0
        let prompt = TranscriptStyle.question(question, first: start == 0)
        replaceTail(from: start, with: prompt)
        answerStart = start + prompt.length
        previewStart = answerStart
    }

    func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        #if NEKOPANE_DIAGNOSTICS
        PanelPerformance.replay?.end(.prepareAnswer)
        #endif
        apply(stream.append(chunk))
    }

    func finish() {
        apply(stream.finish())
        codeGroup = nil
    }

    func replaceAnswer(_ value: String) {
        stream = MarkdownStream()
        codeGroup = nil
        previewStart = answerStart
        cappedSize = nil
        apply(stream.append(value))
    }

    func preferredHeight(width: CGFloat, limit: CGFloat) -> CGFloat {
        guard width > 0, limit > 0, let storage = text.textStorage, storage.length > 0 else { return 0 }
        let size = NSSize(width: width, height: limit)
        if size == cappedSize { return limit }
        changingLayout = true
        defer { changingLayout = false }
        if text.frame.width != width {
            text.setFrameSize(NSSize(width: width, height: text.frame.height))
        }
        guard let manager = text.textLayoutManager else { return min(limit, text.frame.height) }
        manager.ensureLayout(for: CGRect(origin: .zero, size: size))
        let measured = ceil(manager.usageBoundsForTextContainer.maxY) + 2 * TranscriptStyle.margin.height
        cappedSize = measured >= limit ? size : nil
        return min(measured, limit)
    }

    func movePage(up: Bool) {
        let viewport = scroll.documentVisibleRect
        let step = max(1, viewport.height - 28)
        let y = viewport.minY + (up ? -step : step)
        if !up && y + viewport.height >= text.bounds.maxY {
            scrollToEnd()
        } else {
            moveTo(y: max(0, y))
        }
    }

    func scrollToStart() { moveTo(y: 0) }

    private func moveTo(y: CGFloat) {
        follow = false
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func scrollToEnd() {
        follow = true
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        changingLayout = true
        defer { changingLayout = false }
        super.layout()
        needsDisplay = true
        guard follow, bounds.height > 0, let storage = text.textStorage, storage.length > 0 else { return }
        // Reaching the last viewport can replace TextKit's estimated height with a taller one.
        for _ in 0..<2 {
            text.layoutSubtreeIfNeeded()
            let y = max(0, text.bounds.maxY - scroll.contentSize.height)
            guard abs(y - scroll.contentView.bounds.minY) > 0.5 else { break }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    @objc private func scrolled() {
        needsDisplay = true
        guard !changingLayout else { return }
        follow = text.bounds.maxY - scroll.documentVisibleRect.maxY <= 8
    }

    private func apply(_ change: MarkdownChange) {
        guard let storage = text.textStorage else { return }
        switch change {
        case .extend(let suffix):
            replaceTail(from: storage.length, with: TranscriptStyle.extensionText(suffix, group: codeGroup))
        case .render(let complete, let preview):
            let start = previewStart
            if complete.isEmpty && preview == nil && start == storage.length { return }
            #if NEKOPANE_DIAGNOSTICS
            PanelPerformance.replay?.end(.parse)
            #endif
            let batch = NSMutableAttributedString(string: "")
            TranscriptStyle.append(complete, to: batch, group: &codeGroup)
            previewStart = start + batch.length
            if let preview {
                var transientGroup = codeGroup
                TranscriptStyle.append(preview, to: batch, group: &transientGroup, sealed: false)
            }
            replaceTail(from: start, with: batch)
        }
    }

    private func replaceTail(from offset: Int, with content: NSAttributedString) {
        guard let storage = text.textStorage else { return }
        let origin = scroll.contentView.bounds.origin
        changingLayout = true
        defer { changingLayout = false }
        let range = NSRange(location: offset, length: storage.length - offset)
        #if NEKOPANE_DIAGNOSTICS
        PanelPerformance.replay?.end(.style)
        #endif
        storage.replaceCharacters(in: range, with: content)
        #if NEKOPANE_DIAGNOSTICS
        PanelPerformance.replay?.end(.storage)
        #endif
        needsDisplay = true
        if follow {
            needsLayout = true
        } else if scroll.contentView.bounds.origin != origin {
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func code(at index: Int) -> String? {
        guard let storage = text.textStorage, index >= 0, index < storage.length else { return nil }
        var block = NSRange()
        guard
            storage.attribute(
                TranscriptStyle.codeGroup, at: index, longestEffectiveRange: &block,
                in: NSRange(location: 0, length: storage.length)) != nil
        else { return nil }
        let source = storage.mutableString
        let first = NSMaxRange(source.lineRange(for: NSRange(location: block.location, length: 0)))
        guard first < NSMaxRange(block) else { return nil }
        return source.substring(with: NSRange(location: first, length: NSMaxRange(block) - first))
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        guard let storage = textView.textStorage, index >= 0, index < storage.length else { return true }
        if let body = code(at: index) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body, forType: .string)
        } else if let value = storage.attribute(.link, at: index, effectiveRange: nil) as? String,
            let url = URL(string: value), url.scheme == "https" || url.scheme == "http"
        {
            NSWorkspace.shared.open(url)
        }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        #if NEKOPANE_DIAGNOSTICS
        if let sampler = ScrollProfile.active {
            sampler.measure { self.drawCodeBlocks() }
            return
        }
        #endif
        drawCodeBlocks()
    }

    // A document tile's dirty rect may cover thousands of offscreen paragraphs.
    // Paint in the fixed viewport, independent of TextKit’s tile cache.
    private func drawCodeBlocks() {
        let visible = scroll.documentVisibleRect
        guard visible.height > 0, let manager = text.textLayoutManager,
              let range = manager.textViewportLayoutController.viewportRange else { return }
        let origin = text.textContainerOrigin
        let clip = visible.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: -12)
        let point = CGPoint(x: clip.midX, y: max(0, clip.minY))
        let start = manager.textLayoutFragment(for: point)?.rangeInElement.location ?? range.location
        let width = max(1, text.bounds.width - 2 * origin.x)
        var block = CGRect.null
        var active: String?
        func fill() {
            guard !block.isNull else { return }
            let rect = convert(block.offsetBy(dx: origin.x, dy: origin.y), from: text)
            #if NEKOPANE_DIAGNOSTICS
            if let probe = ScrollProfile.active, probe.comparing {
                let painted = rect.insetBy(dx: 0, dy: -3)
                probe.edges.append([Double(bounds.minY - painted.minY), Double(painted.maxY - bounds.maxY)])
                if painted.minY + 8 < bounds.minY, painted.maxY - 8 > bounds.maxY {
                    probe.interiors += 1
                    if probe.variant == .paintRect, let context = NSGraphicsContext.current {
                        NSColor.labelColor.withAlphaComponent(0.055).setFill()
                        context.cgContext.fill(painted.intersection(bounds.insetBy(dx: 0, dy: -1)))
                        probe.rectangles += 1
                        block = .null
                        return
                    }
                }
                if probe.variant == .paintLayer {
                    probe.fillLayer(painted, in: bounds)
                    block = .null
                    return
                }
                if probe.variant == .paintInterior, probe.setup != nil,
                   let context = NSGraphicsContext.current {
                    NSColor.labelColor.withAlphaComponent(0.055).setFill()
                    context.cgContext.fill(CGRect(x: painted.minX, y: bounds.minY - 1,
                                                  width: painted.width, height: bounds.height + 2))
                    probe.rectangles += 1
                    block = .null
                    return
                }
                probe.rounded += 1
            }
            #endif
            NSColor.labelColor.withAlphaComponent(0.055).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: -3), xRadius: 8, yRadius: 8).fill()
            block = .null
        }
        _ = manager.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            #if NEKOPANE_DIAGNOSTICS
            ScrollProfile.active?.fragments += 1
            if let probe = ScrollProfile.active, probe.comparing,
               fragment.rangeInElement.location.compare(range.endLocation) != .orderedAscending,
               let active, !block.isNull, block.maxY >= visible.maxY - origin.y,
               block.maxY <= visible.maxY - origin.y + 5 {
                probe.adjacent += 1
                if let paragraph = fragment.textElement as? NSTextParagraph {
                    let line = paragraph.attributedString
                    if line.length > 0, line.attribute(TranscriptStyle.codeGroup, at: 0, effectiveRange: nil) as? String == active {
                        probe.matching += 1
                        if fragment.state == .layoutAvailable {
                            probe.laidOut += 1
                            if fragment.layoutFragmentFrame.minY == block.maxY, fragment.layoutFragmentFrame.height > 0 {
                                probe.contiguous += 1
                            }
                        }
                    }
                }
            }
            #endif
            guard fragment.rangeInElement.location.compare(range.endLocation) == .orderedAscending else { return false }
            let frame = fragment.layoutFragmentFrame
            if frame.minY > clip.maxY { return false }
            guard frame.maxY >= clip.minY, let paragraph = fragment.textElement as? NSTextParagraph else { return true }
            let line = paragraph.attributedString
            let group = line.length == 0 ? nil : line.attribute(TranscriptStyle.codeGroup, at: 0, effectiveRange: nil) as? String
            if group != active {
                fill()
                active = group
            }
            if group != nil {
                block = block.union(CGRect(x: 0, y: frame.minY, width: width, height: frame.height))
            }
            return true
        }
        fill()
    }
}
