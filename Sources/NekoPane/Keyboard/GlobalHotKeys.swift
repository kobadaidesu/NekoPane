import Carbon
import Foundation
import NekoCore

private let signature: OSType = 0x4E6B506E

private func receiveHotKey(
    _ next: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var key = EventHotKeyID(signature: 0, id: 0)
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &key
    )
    guard status == noErr, key.signature == signature else { return OSStatus(eventNotHandledErr) }
    let receiver = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
    let id = key.id
    let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    return MainActor.assumeIsolated { receiver.handleHotKey(id: id, down: down) }
}

final class GlobalHotKeys {
    private var handler: EventHandlerRef?
    private var active: [Shortcut: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var pressed = Set<UInt32>()
    private var nextID: UInt32 = 0

    @MainActor
    func listen(to receiver: Shortcuts) {
        guard handler == nil else { return }
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(
            GetApplicationEventTarget(), receiveHotKey, ItemCount(types.count), &types,
            Unmanaged.passUnretained(receiver).toOpaque(), &handler
        )
    }

    func contains(_ shortcut: Shortcut) -> Bool { active[shortcut] != nil }

    @MainActor
    func bind(_ shortcut: Shortcut) -> Bool {
        if contains(shortcut) { return true }
        guard handler != nil, !systemUses(shortcut) else { return false }
        nextID &+= 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), shortcut.carbonModifiers,
            EventHotKeyID(signature: signature, id: nextID), GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &ref
        )
        guard status == noErr, let ref else { return false }
        active[shortcut] = (nextID, ref)
        return true
    }

    @MainActor
    private func systemUses(_ shortcut: Shortcut) -> Bool {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let keys = array?.takeRetainedValue() as? [[String: Any]] else { return false }
        return keys.contains {
            ($0[kHISymbolicHotKeyEnabled] as? Bool) == true &&
            ($0[kHISymbolicHotKeyCode] as? Int) == Int(shortcut.keyCode) &&
            ($0[kHISymbolicHotKeyModifiers] as? Int) == Int(shortcut.carbonModifiers)
        }
    }

    func shortcut(for id: UInt32) -> Shortcut? {
        active.first { $0.value.id == id }?.key
    }

    func beganPress(id: UInt32, down: Bool) -> Bool {
        if down { return pressed.insert(id).inserted }
        pressed.remove(id)
        return false
    }

    func keep(_ desired: [Shortcut]) {
        for (shortcut, key) in active where !desired.contains(shortcut) {
            UnregisterEventHotKey(key.ref)
            pressed.remove(key.id)
            active.removeValue(forKey: shortcut)
        }
    }

    func stop() {
        keep([])
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    deinit { stop() }
}
