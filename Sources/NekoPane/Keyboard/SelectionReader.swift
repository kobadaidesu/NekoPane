import ApplicationServices
import Carbon
import Foundation
import NekoCore

enum SelectionReader {
    @MainActor
    static func capture(from pid: pid_t) async throws -> String {
        guard pid > 0, pid != getpid() else { throw SelectionError.unavailable }
        try SelectionPolicy.checkAccess(trusted: AXIsProcessTrusted(), secureInput: IsSecureEventInputEnabled())
        let text = try await Task.detached(priority: .userInitiated) {
            try readSelection(from: pid)
        }.value
        try Task.checkCancellation()
        return text
    }

    private static func readSelection(from pid: pid_t) throws -> String {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.4)
        guard let focused = try attribute(kAXFocusedUIElementAttribute, on: application),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { throw SelectionError.unavailable }
        let field = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.4)
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == pid,
              let role = try attribute(kAXRoleAttribute, on: field) as? String else {
            throw SelectionError.unavailable
        }
        let subrole = try attribute(kAXSubroleAttribute, on: field)
        let protected = try attribute("AXProtectedContent", on: field)
        guard subrole == nil || subrole is String,
              protected == nil || protected is Bool else { throw SelectionError.unavailable }
        return try SelectionPolicy.read(
            role: role, subrole: subrole as? String, protectedContent: protected as? Bool ?? false
        ) {
            guard let current = try attribute(kAXFocusedUIElementAttribute, on: application),
                  CFEqual(focused, current) else { throw SelectionError.unavailable }
            return try attribute(kAXSelectedTextAttribute, on: field) as? String
        }
    }

    private static func attribute(_ name: String, on element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value
        case .attributeUnsupported, .noValue: return nil
        case .apiDisabled: throw SelectionError.denied
        default: throw SelectionError.unavailable
        }
    }
}
