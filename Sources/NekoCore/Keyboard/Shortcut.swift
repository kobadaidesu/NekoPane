import Foundation

public struct Shortcut: Hashable, Codable, Sendable {
    public struct Modifiers: OptionSet, Codable, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let control = Self(rawValue: 1)
        public static let option = Self(rawValue: 2)
        public static let shift = Self(rawValue: 4)
        public static let command = Self(rawValue: 8)
    }

    public let keyCode: UInt16
    public let modifiers: Modifiers

    public init(_ keyCode: UInt16, _ modifiers: Modifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

public enum Command: String, CaseIterable, Sendable {
    case toggle, attach, send, newline, hide, copyAndHide, newChat, pin, previous, next, palette, settings, stop
    case pageUp, pageDown, firstPage, lastPage
    case chatGPT, claude, ollama, chooseModel, askAnother

    public var isGlobal: Bool { self == .toggle || self == .attach }
    public var scrollsAnswer: Bool {
        self == .pageUp || self == .pageDown || self == .firstPage || self == .lastPage
    }

    public var title: String {
        switch self {
        case .toggle: "Show or hide NekoPane"
        case .attach: "Ask about selected text"
        case .send: "Send"
        case .newline: "Insert new line"
        case .hide: "Hide panel"
        case .copyAndHide: "Copy answer and hide"
        case .newChat: "New conversation"
        case .pin: "Toggle pin"
        case .previous: "Previous conversation"
        case .next: "Next conversation"
        case .palette: "Command palette"
        case .settings: "Settings"
        case .stop: "Stop generating"
        case .pageUp: "Scroll conversation up one page"
        case .pageDown: "Scroll conversation down one page"
        case .firstPage: "Scroll to the start of the conversation"
        case .lastPage: "Scroll to the latest reply"
        case .chatGPT: "Switch to ChatGPT"
        case .claude: "Switch to Claude"
        case .ollama: "Switch to Ollama"
        case .chooseModel: "Choose a model"
        case .askAnother: "Ask another AI or compare"
        }
    }

    fileprivate var defaultShortcut: Shortcut {
        switch self {
        case .toggle: Shortcut(49, .option)
        case .attach: Shortcut(49, [.shift, .option])
        case .send: Shortcut(36)
        case .newline: Shortcut(36, .shift)
        case .hide: Shortcut(53)
        case .copyAndHide: Shortcut(36, .command)
        case .newChat: Shortcut(45, .command)
        case .pin: Shortcut(35, .command)
        case .previous: Shortcut(126, .command)
        case .next: Shortcut(125, .command)
        case .palette: Shortcut(40, .command)
        case .settings: Shortcut(43, .command)
        case .stop: Shortcut(47, .command)
        case .pageUp: Shortcut(116)
        case .pageDown: Shortcut(121)
        case .firstPage: Shortcut(115)
        case .lastPage: Shortcut(119)
        case .chatGPT: Shortcut(18, .command)
        case .claude: Shortcut(19, .command)
        case .ollama: Shortcut(20, .command)
        case .chooseModel: Shortcut(46, [.command, .shift])
        case .askAnother: Shortcut(15, [.command, .shift])
        }
    }
}

public enum ShortcutError: Error, Equatable {
    case inUse(Command), modifierRequired, reserved, unsupported, unavailable
}

public struct ShortcutMap: Sendable {
    private var assignments: [String: Shortcut] = [:]

    public subscript(command: Command) -> Shortcut {
        assignments[command.rawValue] ?? command.defaultShortcut
    }

    public init(restoring data: Data? = nil) {
        guard let data, let decoded = try? JSONDecoder().decode([String: Shortcut].self, from: data) else { return }
        assignments = decoded
        let commands = Command.allCases
        // Preserve bindings that predate the service picker.
        for command in [Command.chatGPT, .claude, .ollama, .chooseModel, .askAnother]
        where assignments[command.rawValue] == nil {
            let used = Set(commands.filter { $0 != command }.map { self[$0] })
            if used.contains(command.defaultShortcut) {
                assignments[command.rawValue] = [Shortcut.Modifiers.option, .control, [.control, .option]]
                    .map { Shortcut(command.defaultShortcut.keyCode, [.command, $0]) }
                    .first { !used.contains($0) }
            }
        }
        if Set(commands.map { self[$0] }).count != commands.count ||
            commands.contains(where: { (try? Self.validate(self[$0], for: $0)) == nil }) {
            assignments = [:]
        }
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(assignments)
    }

    public mutating func set(_ shortcut: Shortcut, for command: Command) throws {
        try Self.validate(shortcut, for: command)
        if let existing = Command.allCases.first(where: { $0 != command && self[$0] == shortcut }) {
            throw ShortcutError.inUse(existing)
        }
        assignments[command.rawValue] = shortcut
    }

    public func localCommand(for shortcut: Shortcut, composing: Bool = false, repeating: Bool = false) -> Command? {
        guard !composing else { return nil }
        let match = Command.allCases.first { self[$0] == shortcut }
        if match == nil, shortcut.keyCode == 76 {
            return localCommand(for: Shortcut(36, shortcut.modifiers), composing: composing, repeating: repeating)
        }
        guard let match, !match.isGlobal else { return nil }
        if repeating && ![.previous, .next, .newline, .pageUp, .pageDown].contains(match) { return nil }
        return match
    }

    private static func validate(_ shortcut: Shortcut, for command: Command) throws {
        let code = shortcut.keyCode
        let modifiers = shortcut.modifiers
        guard code <= 126, !(54...63).contains(code),
              modifiers.isSubset(of: [.command, .shift, .control, .option]) else {
            throw ShortcutError.unsupported
        }
        if command.scrollsAnswer && modifiers.isEmpty && [115, 116, 119, 121].contains(code) { return }
        if modifiers.intersection([.command, .control, .option]).isEmpty,
           command.isGlobal || ![36, 53, 76].contains(code) {
            throw ShortcutError.modifierRequired
        }
        if modifiers == .command, [12, 48].contains(code) {
            throw ShortcutError.reserved
        }
    }
}
