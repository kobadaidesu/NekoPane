import Foundation

public struct MarkdownLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph, heading(Int), list, quote, rule
        case codeHeader(String), code, codeEnd
    }

    public let kind: Kind
    public let text: String
    public let spans: [MarkdownSpan]

    init(_ kind: Kind, _ text: String = "", spans: [MarkdownSpan] = []) {
        self.kind = kind
        self.text = text
        self.spans = spans
    }
}

public struct MarkdownSpan: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        case strong, emphasis, monospace, strike, link(String)
        case keyword, number, string, comment, function
    }

    public let range: NSRange
    public let style: Style
}

public enum MarkdownChange: Sendable {
    /// Replace only the previous preview, then append the new preview.
    case render([MarkdownLine], preview: MarkdownLine?)
    /// Append to a long preview without scanning or copying the existing text.
    case extend(String)
}

public struct MarkdownStream: Sendable {
    #if NEKOPANE_DIAGNOSTICS
    @TaskLocal public static var referenceTokens = false
    #endif
    private var fence: Fence?
    private var pending = ""
    private var afterCR = false
    private static let previewBytes = 512

    public init() {}

    public mutating func append(_ chunk: String) -> MarkdownChange {
        var rows: [MarkdownLine] = []
        var bytes = chunk.utf8[...]
        while let end = bytes.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let byte = bytes[end]
            if !(afterCR && end == bytes.startIndex && byte == 10) {
                pending += String(decoding: bytes[..<end], as: UTF8.self)
                rows.append(Self.read(pending, fence: &fence))
                pending = ""
            }
            afterCR = byte == 13
            bytes = bytes[bytes.index(after: end)...]
        }
        if !bytes.isEmpty { afterCR = false }
        let extend = pending.utf8.count > Self.previewBytes
        let suffix = bytes.startIndex == chunk.startIndex ? chunk : String(decoding: bytes, as: UTF8.self)
        pending += suffix
        if extend { return .extend(suffix) }
        if pending.isEmpty { return .render(rows, preview: nil) }
        if pending.utf8.count > Self.previewBytes {
            return .render(rows, preview: MarkdownLine(fence == nil ? .paragraph : .code, pending))
        }
        var previewFence = fence
        return .render(rows, preview: Self.read(pending, fence: &previewFence))
    }

    public mutating func finish() -> MarkdownChange {
        let rows = pending.isEmpty ? [] : [Self.read(pending, fence: &fence)]
        self = Self()
        return .render(rows, preview: nil)
    }

    private static func read(_ line: String, fence: inout Fence?) -> MarkdownLine {
        let marker = Fence(line)
        if let open = fence {
            if let marker, marker.closes(open) {
                fence = nil
                return MarkdownLine(.codeEnd)
            }
            return MarkdownLine(.code, line, spans: MarkdownStyles.code(line, language: open.language))
        }
        if let marker {
            fence = marker
            return MarkdownLine(.codeHeader(marker.language))
        }
        let trimmed = line.drop(while: { $0 == " " })
        if trimmed.hasPrefix("#") {
            let level = trimmed.prefix(while: { $0 == "#" }).count
            let rest = trimmed.dropFirst(level)
            if level <= 6, rest.first?.isWhitespace == true {
                return MarkdownStyles.inline(String(rest.dropFirst()), kind: .heading(level))
            }
        }
        if trimmed == "---" || trimmed == "***" || trimmed == "___" {
            return MarkdownLine(.rule)
        }
        if trimmed.hasPrefix("> ") {
            return MarkdownStyles.inline(String(trimmed.dropFirst(2)), kind: .quote)
        }
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("+ ") || trimmed.hasPrefix("* ") {
            return MarkdownStyles.inline(line[..<trimmed.startIndex] + "• " + trimmed.dropFirst(2), kind: .list)
        }
        if trimmed.first?.isNumber == true {
            let rest = trimmed.drop(while: \.isNumber)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return MarkdownStyles.inline(line, kind: .list)
            }
        }
        return MarkdownStyles.inline(line, kind: .paragraph)
    }
}

private struct Fence: Sendable {
    let delimiter: Character
    let count: Int
    let language: String
    let bare: Bool

    init?(_ line: String) {
        let text = line.drop(while: { $0 == " " })
        guard let first = text.first, first == "`" || first == "~",
            line.distance(from: line.startIndex, to: text.startIndex) < 4
        else {
            return nil
        }
        delimiter = first
        count = text.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let info = text.dropFirst(count).drop(while: \.isWhitespace)
        if first == "`" && info.contains("`") { return nil }
        let name = info.prefix(while: { !$0.isWhitespace })
        language = name.utf8.count <= 48 ? String(name) : ""
        bare = info.isEmpty
    }

    func closes(_ open: Self) -> Bool {
        bare && delimiter == open.delimiter && count >= open.count
    }
}
