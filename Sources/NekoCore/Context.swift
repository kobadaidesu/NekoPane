import Foundation

public enum SavedScope: Hashable, Codable, Sendable {
    case global
    case app(String)
}

public enum ChatContext: Hashable, Sendable {
    case saved(SavedScope)
    case temporary(UUID)

    public var savedScope: SavedScope? {
        guard case .saved(let scope) = self else { return nil }
        return scope
    }
}

public enum ChatMode: String, CaseIterable, Sendable {
    case global, perApp, temporary

    public func resolve(bundleID: String?) -> ChatContext {
        switch self {
        case .global: return .saved(.global)
        case .perApp:
            guard let id = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                return .temporary(UUID())
            }
            return .saved(.app(id))
        case .temporary: return .temporary(UUID())
        }
    }
}
