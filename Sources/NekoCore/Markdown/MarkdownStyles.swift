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

    // Every byte before the comment must be one UTF-16 unit. If token boundaries
    // need more than ASCII words and integers, let the regex handle the whole line.
    private static func simpleCode(_ text: String, comment: String) -> [MarkdownSpan]? {
        func digit(_ c: UInt8) -> Bool { ("0"..."9").contains(Unicode.Scalar(c)) }
        func word(_ c: UInt8) -> Bool {
            let s = Unicode.Scalar(c)
            return digit(c) || s == "_" || ("A"..."Z").contains(s) || ("a"..."z").contains(s)
        }

        var input = text
        return input.withUTF8 { bytes in
            let marker = comment.unicodeScalars.first
            let end = bytes.indices.first { i in
                let c = Unicode.Scalar(bytes[i])
                if c == ".", i + 1 < bytes.count, digit(bytes[i + 1]) { return true }
                return !c.isASCII || c == marker || c == "\"" || c == "'" || c == "`"
            } ?? bytes.endIndex
            var code = bytes[..<end]
            let tail = bytes[end...]
            if !tail.isEmpty {
                guard tail.starts(with: comment.utf8), !text.contains(where: \.isNewline) else { return nil }
            }
            var spans: [MarkdownSpan] = []
            while let start = code.firstIndex(where: word) {
                let token = code[start...].prefix(while: word)
                code = code[token.endIndex...]
                let style: MarkdownSpan.Style
                if digit(bytes[start]) {
                    guard token.allSatisfy(digit) else { return nil }
                    style = .number
                } else if keywords.contains(String(decoding: token, as: UTF8.self)) {
                    style = .keyword
                } else if code.first == UInt8(ascii: "(") {
                    style = .function
                } else { continue }
                let range = NSRange(location: start, length: token.count)
                spans.append(MarkdownSpan(range: range, style: style))
            }
            if !tail.isEmpty {
                let range = NSRange(location: tail.startIndex, length: text.utf16.count - tail.startIndex)
                spans.append(MarkdownSpan(range: range, style: .comment))
            }
            return spans
        }
    }

    static func code(_ text: String, language: String) -> [MarkdownSpan] {
        let hash = hashComments.contains(language.lowercased())
        #if NEKOPANE_DIAGNOSTICS
        let automatic = !MarkdownStream.referenceTokens
        #else
        let automatic = true
        #endif
        if automatic, let spans = simpleCode(text, comment: hash ? "#" : "//") { return spans }
        let pattern = hash ? hashTokens : slashTokens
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
