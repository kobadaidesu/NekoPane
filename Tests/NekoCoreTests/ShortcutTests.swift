import Foundation
import Testing
import NekoCore

@Test func defaultShortcutsCoverAllActions() {
    let keys = ShortcutMap()
    let defaults: [Command: Shortcut] = [
        .toggle: Shortcut(49, .option),
        .attach: Shortcut(49, [.option, .shift]),
        .send: Shortcut(36),
        .newline: Shortcut(36, .shift),
        .hide: Shortcut(53),
        .copyAndHide: Shortcut(36, .command),
        .newChat: Shortcut(45, .command),
        .pin: Shortcut(35, .command),
        .previous: Shortcut(126, .command),
        .next: Shortcut(125, .command),
        .pageUp: Shortcut(116),
        .pageDown: Shortcut(121),
        .firstPage: Shortcut(115),
        .lastPage: Shortcut(119),
        .palette: Shortcut(40, .command),
        .settings: Shortcut(43, .command),
        .stop: Shortcut(47, .command),
        .chatGPT: Shortcut(18, .command),
        .claude: Shortcut(19, .command),
        .ollama: Shortcut(20, .command),
        .chooseModel: Shortcut(46, [.command, .shift]),
        .askAnother: Shortcut(15, [.command, .shift])
    ]
    #expect(defaults.count == Command.allCases.count)
    #expect(Set(defaults.values).count == defaults.count)
    for (command, shortcut) in defaults {
        #expect(keys[command] == shortcut)
        #expect(keys.localCommand(for: shortcut) == (command.isGlobal ? nil : command))
    }
}

@Test func markedTextConsumesReturnAndEscapeBeforeThePanel() {
    let keys = ShortcutMap()
    for key in [Shortcut(36), Shortcut(76), Shortcut(36, .shift), Shortcut(53), Shortcut(36, .command)] {
        #expect(keys.localCommand(for: key, composing: true) == nil)
    }
    #expect(keys.localCommand(for: Shortcut(36)) == .send)
    #expect(keys.localCommand(for: Shortcut(76)) == .send)
    #expect(keys.localCommand(for: Shortcut(53)) == .hide)
}

@Test func holdingReturnDoesNotSendTwice() {
    let keys = ShortcutMap()
    #expect(keys.localCommand(for: Shortcut(36), repeating: true) == nil)
    #expect(keys.localCommand(for: Shortcut(53), repeating: true) == nil)
    #expect(keys.localCommand(for: Shortcut(126, .command), repeating: true) == .previous)
}

@Test func duplicateBindingsDoNotStealKeys() throws {
    var keys = ShortcutMap()
    #expect(throws: ShortcutError.inUse(.toggle)) {
        try keys.set(Shortcut(49, .option), for: .send)
    }
    #expect(throws: ShortcutError.inUse(.hide)) {
        try keys.set(Shortcut(53), for: .send)
    }
    #expect(keys.localCommand(for: Shortcut(36)) == .send)
    #expect(keys.localCommand(for: Shortcut(53)) == .hide)
}

@Test func typingAndSystemCommandsStayAvailable() {
    var keys = ShortcutMap()
    for key in [Shortcut(49), Shortcut(0, .shift), Shortcut(36), Shortcut(53)] {
        #expect(throws: ShortcutError.modifierRequired) { try keys.set(key, for: .toggle) }
    }
    #expect(throws: ShortcutError.modifierRequired) { try keys.set(Shortcut(0), for: .send) }
    #expect(throws: ShortcutError.reserved) { try keys.set(Shortcut(12, .command), for: .toggle) }
    #expect(throws: ShortcutError.unsupported) { try keys.set(Shortcut(56, .command), for: .pin) }
    #expect(throws: ShortcutError.unsupported) { try keys.set(Shortcut(2, .init(rawValue: 128)), for: .pin) }
}

@Test func reassignmentsSurviveRestarts() throws {
    var keys = ShortcutMap()
    for (index, command) in Command.allCases.enumerated() {
        try keys.set(Shortcut(UInt16(index), [.option, .command, .shift]), for: command)
    }
    let restored = ShortcutMap(restoring: try keys.encoded())
    for (index, command) in Command.allCases.enumerated() {
        let shortcut = Shortcut(UInt16(index), [.option, .command, .shift])
        #expect(restored[command] == shortcut)
        #expect(restored.localCommand(for: shortcut) == (command.isGlobal ? nil : command))
    }
    #expect(restored.localCommand(for: Shortcut(36)) == nil)
    #expect(restored.localCommand(for: Shortcut(53)) == nil)
}

@Test func invalidPreferencesRestoreSafeDefaults() throws {
    let collision = try JSONEncoder().encode(["send": Shortcut(53)])
    let unsafe = try JSONEncoder().encode(["toggle": Shortcut(49)])
    for data in [collision, unsafe, Data([0xff])] {
        let keys = ShortcutMap(restoring: data)
        #expect(keys.localCommand(for: Shortcut(36)) == .send)
        #expect(keys[.toggle] == Shortcut(49, .option))
    }
}

@Test func pageKeysReadAnswersWithoutReservingTypingShortcuts() throws {
    var map = ShortcutMap()
    for code: UInt16 in [116, 121, 115, 119] {
        let bare = Shortcut(code)
        let command = try #require(map.localCommand(for: bare))
        #expect(map.localCommand(for: bare, composing: true) == nil)
        #expect(map.localCommand(for: Shortcut(code, .shift)) == nil)
        #expect(map.localCommand(for: bare, repeating: true) == ([116, 121].contains(code) ? command : nil))
        #expect(throws: ShortcutError.modifierRequired) { try map.set(bare, for: .toggle) }
        #expect(throws: ShortcutError.modifierRequired) { try map.set(bare, for: .send) }
        try map.set(Shortcut(code, .control), for: command)
        let restored = ShortcutMap(restoring: try map.encoded())
        #expect(restored.localCommand(for: bare) == nil)
        #expect(restored.localCommand(for: Shortcut(code, .control)) == command)
        try map.set(bare, for: command)
    }
}

@Test func upgradingPreservesCustomShortcutsThatUsedNewDefaults() throws {
    let old = try JSONEncoder().encode(["toggle": Shortcut(18, .command), "pin": Shortcut(46, [.command, .shift])])
    let keys = ShortcutMap(restoring: old)
    #expect(keys[.toggle] == Shortcut(18, .command))
    #expect(keys[.pin] == Shortcut(46, [.command, .shift]))
    #expect(Set(Command.allCases.map { keys[$0] }).count == Command.allCases.count)
}
