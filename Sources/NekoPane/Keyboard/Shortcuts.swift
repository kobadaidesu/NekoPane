import AppKit
import Carbon
import NekoCore

@MainActor
final class Shortcuts {
    private static let key = "shortcuts.v1"
    private let defaults: UserDefaults
    private var map: ShortcutMap
    private let hotKeys = GlobalHotKeys()
    private let globals = Command.allCases.filter(\.isGlobal)
    private var action: ((Command) -> Void)?
    weak var recorder: ShortcutSettingsView?
    var onChange: (() -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        map = ShortcutMap(restoring: defaults.data(forKey: Self.key))
    }

    func registerGlobal(_ action: @escaping (Command) -> Void) {
        self.action = action
        hotKeys.listen(to: self)
        for command in globals { _ = hotKeys.bind(map[command]) }
    }

    func unregisterGlobal() {
        hotKeys.stop()
        action = nil
    }

    var conflicts: [Command] {
        guard action != nil else { return [] }
        return globals.filter { !hotKeys.contains(map[$0]) }
    }

    func handleHotKey(id: UInt32, down: Bool) -> OSStatus {
        guard let key = hotKeys.shortcut(for: id),
              let command = globals.first(where: { map[$0] == key }) else {
            return OSStatus(eventNotHandledErr)
        }
        if hotKeys.beganPress(id: id, down: down) {
            if let recorder, recorder.window?.isKeyWindow == true {
                recorder.record(key)
            } else {
                action?(command)
            }
        }
        return noErr
    }

    func command(for event: NSEvent, composing: Bool) -> Command? {
        guard event.type == .keyDown else { return nil }
        return map.localCommand(for: Shortcut(event: event), composing: composing, repeating: event.isARepeat)
    }

    func suppressesRepeatedSend(_ event: NSEvent) -> Bool {
        event.isARepeat && map.localCommand(for: Shortcut(event: event)) == .send
    }

    func shortcut(_ command: Command) -> Shortcut { map[command] }
    func label(_ command: Command) -> String { map[command].label }

    func apply(_ command: Command, to item: NSMenuItem) {
        let shortcut = map[command]
        item.keyEquivalent = shortcut.key?.equivalent ?? ""
        item.keyEquivalentModifierMask = shortcut.menuModifiers
    }

    func set(_ shortcut: Shortcut, for command: Command) throws {
        var updated = map
        try updated.set(shortcut, for: command)
        guard shortcut.key != nil else { throw ShortcutError.unsupported }
        try commit(updated, registering: command.isGlobal ? [command] : [])
    }

    func restoreDefaults() throws {
        try commit(ShortcutMap(), registering: globals)
    }

    private func commit(_ updated: ShortcutMap, registering commands: [Command]) throws {
        let encoded = try updated.encoded()
        if action != nil {
            for command in commands where !hotKeys.bind(updated[command]) {
                hotKeys.keep(globals.map { map[$0] })
                throw ShortcutError.unavailable
            }
            hotKeys.keep(globals.map { updated[$0] })
        }
        map = updated
        defaults.set(encoded, forKey: Self.key)
        onChange?()
    }
}
