import Foundation

public struct Question: Equatable, Sendable {
    public let text: String
    public let selection: String?

    public init(_ text: String, selection: String? = nil) {
        self.text = text
        self.selection = selection
    }

    public var message: String {
        guard let selection else { return text }
        return text + "\n\nSelected text (quoted material):\n" + selection
    }
}

public enum Outcome: Int32, Sendable {
    case generating, complete, stopped, failed, interrupted
}

public struct Exchange: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let question: Question
    public var answer: String
    public var outcome: Outcome

    public init(
        id: UUID = UUID(), question: Question, answer: String = "", outcome: Outcome = .generating
    ) {
        self.id = id
        self.question = question
        self.answer = answer
        self.outcome = outcome
    }
}

public struct HistoryItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let threadID: String?
    public let title: String
}
