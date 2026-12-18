import Foundation

public struct ChatRequest: Sendable {
    public let id: UUID
    public let threadID: String?
    public let temporary: Bool
    public let text: String
    public let model: String?
    public let history: [Exchange]

    public init(
        id: UUID, threadID: String?, temporary: Bool, text: String, model: String? = nil, history: [Exchange] = []
    ) {
        self.id = id
        self.threadID = threadID
        self.temporary = temporary
        self.text = text
        self.model = model
        self.history = history
    }
}

public enum ChatEvent: Equatable, Sendable {
    case thread(String)
    case delta(String)
    case replace(String)
}

public enum ChatFailure: Error, Equatable, Sendable {
    case cancelled
    case authentication
    case network
    case rateLimited
    case processExited
    case unavailable
    case resumeFailed
    case busy
    case protocolError
    case timeout
    case unknown
}

typealias RPCObject = [String: Any]

extension ChatFailure {
    init(server error: RPCObject) {
        let data = error["data"] as? RPCObject
        let info = error["codexErrorInfo"] ?? data?["codexErrorInfo"]
        let details = info as? RPCObject
        let kind = (info as? String) ?? details?.keys.first ?? ""
        let status = (details?[kind] as? RPCObject)?["httpStatusCode"] as? Int
        let code = error["code"] as? Int ?? 0
        let message = (error["message"] as? String ?? "").lowercased()

        switch status ?? code {
        case 401, 403: self = .authentication
        case 429: self = .rateLimited
        case 500...599: self = .network
        default:
            switch kind {
            case "unauthorized":
                self = .authentication
            case "usageLimitExceeded", "rateLimitExceeded", "sessionBudgetExceeded",
                 "apiKeySpendLimitExceeded", "projectSpendLimitExceeded", "organizationSpendLimitExceeded":
                self = .rateLimited
            case "httpConnectionFailed", "responseStreamConnectionFailed", "responseStreamDisconnected",
                 "responseTooManyFailedAttempts", "internalServerError":
                self = .network
            case "activeTurnNotSteerable", "serverOverloaded":
                self = .busy
            case "modelNotFound":
                self = .unavailable
            default:
                if message.contains("unauthorized") || message.contains("not logged in")
                    || message.contains("authentication") || message.contains("401") {
                    self = .authentication
                } else if message.contains("rate limit") || message.contains("usage limit") || message.contains("429") {
                    self = .rateLimited
                } else if message.contains("network") || message.contains("connection") || message.contains("stream disconnected") {
                    self = .network
                } else if message.contains("timeout") || message.contains("timed out") {
                    self = .timeout
                } else if code == -32601 || code == -32602 {
                    self = .protocolError
                } else {
                    self = .unknown
                }
            }
        }
    }
}
