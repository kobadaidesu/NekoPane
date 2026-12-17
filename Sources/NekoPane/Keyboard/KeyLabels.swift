import AppKit
import Carbon
import NekoCore

extension Shortcut {
    @MainActor
    init(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers = Modifiers()
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self.init(event.keyCode, modifiers)
    }

    var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if modifiers.contains(.control) { mask |= UInt32(controlKey) }
        if modifiers.contains(.option) { mask |= UInt32(optionKey) }
        if modifiers.contains(.shift) { mask |= UInt32(shiftKey) }
        if modifiers.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    @MainActor
    var label: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (key?.label ?? localized("Key \(keyCode)", "キー \(keyCode)"))
    }

    @MainActor
    var key: (label: String, equivalent: String)? {
        switch keyCode {
        case 36: return ("↩", "\r")
        case 48: return ("⇥", "\t")
        case 49: return ("Space", " ")
        case 51: return ("⌫", "\u{8}")
        case 53: return ("Esc", "\u{1B}")
        case 76: return ("⌤", "\u{3}")
        case 115: return ("↖", "\u{F729}")
        case 116: return ("⇞", "\u{F72C}")
        case 117: return ("⌦", "\u{F728}")
        case 119: return ("↘", "\u{F72B}")
        case 121: return ("⇟", "\u{F72D}")
        case 123: return ("←", "\u{F702}")
        case 124: return ("→", "\u{F703}")
        case 125: return ("↓", "\u{F701}")
        case 126: return ("↑", "\u{F700}")
        default: break
        }
        let functionKeys: [UInt16] = [
            122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
            103, 111, 105, 107, 113, 106, 64, 79, 80, 90
        ]
        if let index = functionKeys.firstIndex(of: keyCode), let scalar = UnicodeScalar(0xF704 + index) {
            return ("F\(index + 1)", String(scalar))
        }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        defer { withExtendedLifetime(data) {} }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(
            layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, units.count, &length, &units
        )
        guard status == noErr, length > 0 else { return nil }
        let character = String(decoding: units.prefix(length), as: UTF16.self)
        guard character.count == 1, character.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return (character.uppercased(), character.lowercased())
    }
}
