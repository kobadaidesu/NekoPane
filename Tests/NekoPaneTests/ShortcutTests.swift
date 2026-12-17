import AppKit
import Carbon
import NekoCore
import Testing
@testable import NekoPaneKit

@MainActor
@Suite(.serialized)
struct NativeShortcutTests {
    private func event(
        _ code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code
        ))
    }

    @Test func composingTextKeepsReturnAndEscapeInTheEditor() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = Shortcuts(defaults: defaults)
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        editor.setMarkedText("ねこ", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        let enter = try event(36, characters: "\r")
        let escape = try event(53, characters: "\u{1b}")
        #expect(editor.hasMarkedText())
        #expect(keys.command(for: enter, composing: editor.hasMarkedText()) == nil)
        #expect(keys.command(for: escape, composing: editor.hasMarkedText()) == nil)
        editor.unmarkText()
        #expect(keys.command(for: enter, composing: editor.hasMarkedText()) == .send)
        #expect(keys.command(for: escape, composing: editor.hasMarkedText()) == .hide)
    }

    @Test func editsUpdateRoutingAndMenuAcrossLaunches() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = Shortcuts(defaults: defaults)
        let item = NSMenuItem()
        keys.onChange = { [weak keys] in keys?.apply(.newChat, to: item) }
        try keys.set(Shortcut(36, .control), for: .newChat)
        #expect(item.keyEquivalent == "\r")
        #expect(item.keyEquivalentModifierMask == .control)
        #expect(throws: ShortcutError.inUse(.newChat)) {
            try keys.set(Shortcut(36, .control), for: .pin)
        }
        let restored = Shortcuts(defaults: defaults)
        let key = try event(36, characters: "\r", modifiers: [.control, .capsLock])
        #expect(restored.command(for: key, composing: false) == .newChat)
        #expect(restored.shortcut(.pin) == Shortcut(35, .command))
        try restored.restoreDefaults()
        #expect(restored.command(for: key, composing: false) == nil)
    }

    @Test func shortcutEditorShowsTheCurrentBindingAndReportsConflictsInBothLanguages() throws {
        _ = NSApplication.shared
        for (language, title, reset, recording, conflict) in [
            (AppLanguage.japanese, "送信", "デフォルトに戻す", "キーを押す…", "「改行」に割り当て済みです。"),
            (.english, "Send", "Restore Defaults", "Press keys…", "Already assigned to “Insert new line”.")
        ] {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let view = ShortcutSettingsView(shortcuts: Shortcuts(defaults: defaults), language: language)
            let window = NSWindow(contentRect: view.bounds, styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view
            defer { window.contentView = nil }
            let buttons = view.subviews.compactMap { $0 as? NSButton }
            let labels = view.subviews.compactMap { $0 as? NSTextField }
            view.layoutSubtreeIfNeeded()
            let frames = buttons.map(\.frame).sorted { $0.minY < $1.minY }
            #expect(frames.count == Command.allCases.count + 1)
            for (first, next) in zip(frames, frames.dropFirst()) {
                #expect(first.height >= 18 && first.maxY <= next.minY)
            }
            #expect(buttons.contains { $0.title == reset })
            #expect(labels.contains { $0.stringValue == title })
            let send = try #require(buttons.first { $0.title == "↩" })
            #expect(send.accessibilityLabel()?.contains(title) == true)
            try sendButtonAction(send)
            #expect(send.title == recording)
            view.record(Shortcut(36, .control))
            #expect(send.title == "⌃↩")
            #expect(send.accessibilityLabel()?.contains("⌃↩") == true)
            try sendButtonAction(send)
            view.record(Shortcut(36, .shift))
            #expect(send.title == "⌃↩")
            #expect(labels.contains { $0.stringValue == conflict })
        }
    }

    @Test func holdingALetterDoesNotInvokeItsModifiedSendShortcut() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = Shortcuts(defaults: defaults)
        try keys.set(Shortcut(1, .command), for: .send)
        for modifier in [NSEvent.ModifierFlags.command, []] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifier, timestamp: 0,
                windowNumber: 0, context: nil, characters: "s", charactersIgnoringModifiers: "s",
                isARepeat: true, keyCode: 1))
            #expect(keys.suppressesRepeatedSend(event) == modifier.contains(.command))
        }
    }

    @Test func systemCollisionKeepsThePreviousBindingUsable() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = Shortcuts(defaults: defaults)
        let modifiers: Shortcut.Modifiers = [.control, .shift, .option, .command]
        let occupied = Shortcut(97, modifiers)
        let original = Shortcut(100, modifiers)
        try keys.set(original, for: .toggle)
        try keys.set(Shortcut(109, modifiers), for: .attach)
        keys.registerGlobal { _ in }
        defer { keys.unregisterGlobal() }
        try #require(keys.conflicts.isEmpty)
        var competitor: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(occupied.keyCode), occupied.carbonModifiers,
            EventHotKeyID(signature: 0x54657374, id: 1), GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &competitor
        )
        try #require(status == noErr)
        let other = try #require(competitor)
        #expect(throws: ShortcutError.unavailable) { try keys.set(occupied, for: .toggle) }
        #expect(keys.shortcut(.toggle) == original)
        #expect(keys.conflicts.isEmpty)
        try #require(UnregisterEventHotKey(other) == noErr)
        try keys.set(occupied, for: .toggle)
        #expect(keys.shortcut(.toggle) == occupied)
    }
}
