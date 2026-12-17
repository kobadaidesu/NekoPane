import AppKit
import NekoCore

@MainActor
final class QuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var handleKey: ((NSEvent) -> Bool)?
    var onResign: (() -> Void)?
    private let surface: NSView

    init(content: NSView) {
        let frame = NSRect(x: 0, y: 0, width: 652, height: 64)
        content.frame = frame
        content.autoresizingMask = [.width, .height]
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = 23
            glass.contentView = content
            surface = glass
        } else {
            surface = Self.backdrop(frame: frame, content: content)
        }
        #else
        surface = Self.backdrop(frame: frame, content: content)
        #endif
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: false)
        title = "NekoPane"
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        isRestorable = false
        minSize = NSSize(width: 390, height: 64)
        contentView = surface
    }

    private static func backdrop(frame: NSRect, content: NSView) -> NSView {
        let view = NSVisualEffectView(frame: frame)
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 23
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 0.6
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        view.addSubview(content)
        return view
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        onResign?()
    }
}
