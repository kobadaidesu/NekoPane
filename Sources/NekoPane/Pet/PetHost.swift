import AppKit
import NekoCore

@MainActor
final class PetHost {
    private let defaults: UserDefaults
    private let sheetURL: URL
    private let pet = PetView(frame: .zero)
    private var restoration: Task<Void, Never>?
    private let window = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    var custom: Bool { defaults.bool(forKey: "customPet") }

    init(defaults: UserDefaults, directory: URL) {
        self.defaults = defaults
        sheetURL = directory.appendingPathComponent("Pet.png")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.hasShadow = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.level = .floating
        window.contentView = pet
    }

    var enabled: Bool {
        get { defaults.object(forKey: "pet") as? Bool ?? true }
        set {
            guard enabled != newValue else { return }
            defaults.set(newValue, forKey: "pet")
            if !newValue {
                restoration?.cancel()
                restoration = nil
                pet.unload()
            } else if custom, !pet.hasCustomSheet { restore() }
        }
    }

    var onDesktop: Bool {
        get { defaults.bool(forKey: "petOnDesktop") }
        set { defaults.set(newValue, forKey: "petOnDesktop") }
    }

    var width: CGFloat {
        get {
            let stored = defaults.double(forKey: "petWidth")
            return [96, 128, 160].contains(stored) ? stored : 128
        }
        set { defaults.set(newValue, forKey: "petWidth") }
    }

    var heightAbovePanel: CGFloat { enabled ? width / 2 : 0 }

    func restore() {
        guard enabled, custom else { return }
        restoration?.cancel()
        restoration = Task { [weak self] in
            guard let self, enabled, custom, !Task.isCancelled else { return }
            do { try await pet.setSpriteSheet(sheetURL) }
            catch is CancellationError { return }
            catch { if !Task.isCancelled { defaults.set(false, forKey: "customPet") } }
        }
    }

    func importSheet(_ url: URL?) async throws {
        restoration?.cancel()
        restoration = nil
        try await pet.setSpriteSheet(url, persistingTo: sheetURL)
        defaults.set(url != nil, forKey: "customPet")
        enabled = true
    }

    func position(on panel: NSWindow) {
        guard window.parent === panel else { return }
        let w = width
        let frame = NSRect(x: panel.frame.maxX - w - 22, y: panel.frame.maxY - w / 16,
                           width: w, height: w * 9 / 16)
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    func update(panel: NSWindow, state: PetState) {
        if enabled, panel.isVisible {
            if window.parent !== panel {
                panel.addChildWindow(window, ordered: .above)
            }
            position(on: panel)
            pet.display(state)
            if !window.isVisible { window.orderFront(nil) }
            return
        }
        if !enabled || onDesktop { window.parent?.removeChildWindow(window) }
        if enabled, onDesktop, let screen = panel.screen ?? NSScreen.main {
            let bounds = screen.visibleFrame
            let w = width
            window.setFrame(NSRect(x: bounds.maxX - w - 22, y: bounds.minY + 12,
                                   width: w, height: w * 9 / 16), display: true)
            pet.display(.sleeping, animated: false)
            if !window.isVisible { window.orderFront(nil) }
        } else {
            pet.stop()
            if window.isVisible { window.orderOut(nil) }
        }
    }
}
