import Foundation

public enum ChatService: String, CaseIterable, Codable, Sendable {
    case chatGPT, claude, ollama

    public var title: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .claude: "Claude"
        case .ollama: "Ollama"
        }
    }
}

public struct SavedScope: Hashable, Codable, Sendable {
    public let service: ChatService
    public let bundleID: String?

    public static let global = Self(service: .chatGPT, bundleID: nil)
    public static func app(_ identifier: String) -> Self {
        Self(service: .chatGPT, bundleID: identifier)
    }
}

public enum ChatContext: Hashable, Sendable {
    case saved(SavedScope)
    case temporary(UUID, service: ChatService = .chatGPT)

    public var service: ChatService {
        switch self {
        case .saved(let scope): scope.service
        case .temporary(_, let service): service
        }
    }

    public func using(_ service: ChatService) -> Self {
        switch self {
        case .saved(let scope): .saved(SavedScope(service: service, bundleID: scope.bundleID))
        case .temporary(let id, _): .temporary(id, service: service)
        }
    }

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
