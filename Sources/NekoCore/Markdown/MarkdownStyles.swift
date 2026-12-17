import Foundation

enum MarkdownStyles {
    private static let inlinePattern = try! NSRegularExpression(
        pattern:
            #"\\([\\`*_~\[\]])|`([^`]+)`|\*\*([^*]+)\*\*|(?<!\w)__([^_]+)__(?!\w)|(?<!\*)\*([^*\s][^*]*)\*(?!\*)|(?<!\w)_([^_\s][^_]*)_(?!\w)|~~([^~]+)~~|(?<!!)\[([^\]]{1,512})\]\((https?://[^()\s]{1,2048})\)"#
    )

    static func inline(_ text: String, kind: MarkdownLine.Kind) -> MarkdownLine {
        guard text.utf8.contains(where: { [42, 91, 92, 95, 96, 126].contains($0) }) else {
            return MarkdownLine(kind, text)
        }
        let source = text as NSString
        let range = NSRange(location: 0, length: source.length)
        var spans: [MarkdownSpan] = []
        var result = ""
        var cursor = 0
        var removed = 0
        for match in inlinePattern.matches(in: text, range: range) {
            guard let group = (1...8).first(where: { match.range(at: $0).location != NSNotFound }) else { continue }
            let style: MarkdownSpan.Style?
            switch group {
            case 1: style = nil
            case 2: style = .monospace
            case 3, 4: style = .strong
            case 5, 6: style = .emphasis
            case 7: style = .strike
            default:
                let link = source.substring(with: match.range(at: 9))
                guard let url = URL(string: link), url.host?.isEmpty == false, url.user == nil, url.password == nil
                else { continue }
                style = .link(link)
            }
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let content = match.range(at: group)
            if let style {
                spans.append(
                    MarkdownSpan(
                        range: NSRange(location: match.range.location - removed, length: content.length),
                        style: style))
            }
            result += source.substring(with: content)
            cursor = NSMaxRange(match.range)
            removed += match.range.length - content.length
        }
        guard cursor != 0 else { return MarkdownLine(kind, text) }
        result += source.substring(from: cursor)
        return MarkdownLine(kind, result, spans: spans)
    }

    private static let keywords: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "def", "default",
        "defer", "do", "else", "enum", "export", "false", "final", "fn", "for", "from", "func", "function",
        "go", "guard", "if", "import", "in", "interface", "is", "let", "match", "mut", "new", "nil", "null",
        "package", "private", "pub", "public", "range", "return", "self", "static", "struct", "switch", "throw",
        "throws", "true", "try", "type", "var", "while", "with", "yield",
    ]

    private static let hashComments: Set<String> = [
        "python", "py", "ruby", "rb", "sh", "bash", "zsh", "yaml", "toml",
    ]
    private static let tokenPattern =
        #"("(?:\\.|[^"\\])*+"?|'(?:\\.|[^'\\])*+'?|`[^`]*`?)|\b([0-9]+(?:\.[0-9]+)?)\b|\b([A-Za-z_]\w*)(\()?"#
    private static let slashTokens = try! NSRegularExpression(pattern: #"(//.*|/\*.*?(?:\*/|$))|"# + tokenPattern)
    private static let hashTokens = try! NSRegularExpression(pattern: #"(#.*)|"# + tokenPattern)

    static func code(_ text: String, language: String) -> [MarkdownSpan] {
        let pattern = hashComments.contains(language.lowercased()) ? hashTokens : slashTokens
        let source = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            if match.range(at: 1).location != NSNotFound {
                return MarkdownSpan(range: match.range, style: .comment)
            }
            if match.range(at: 2).location != NSNotFound { return MarkdownSpan(range: match.range, style: .string) }
            if match.range(at: 3).location != NSNotFound { return MarkdownSpan(range: match.range, style: .number) }
            let word = match.range(at: 4)
            if keywords.contains(source.substring(with: word)) { return MarkdownSpan(range: word, style: .keyword) }
            if match.range(at: 5).location != NSNotFound { return MarkdownSpan(range: word, style: .function) }
            return nil
        }
    }
}
