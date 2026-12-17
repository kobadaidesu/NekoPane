import AppKit
import NekoCore

@MainActor
enum TranscriptStyle {
    typealias Attributes = [NSAttributedString.Key: Any]
    static let codeGroup = NSAttributedString.Key("NekoPane.codeGroup")
    static let margin = NSSize(width: 18, height: 10)
    static let japanese = Locale.preferredLanguages.first?.hasPrefix("ja") == true

    private static let bodyFont = NSFont.systemFont(ofSize: 14.5)
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let emphasisFont = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
    private static let strongFont = NSFont.systemFont(ofSize: 14.5, weight: .semibold)

    private static func attributes(
        _ font: NSFont, color: NSColor = .labelColor, left: CGFloat = 0, after: CGFloat = 3, spacing: CGFloat = 2.5
    ) -> Attributes {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        style.firstLineHeadIndent = left
        style.headIndent = left
        style.tailIndent = -left
        style.paragraphSpacing = after
        return [.font: font, .foregroundColor: color, .paragraphStyle: style]
    }

    private static let body = attributes(bodyFont)
    private static let blank = attributes(.systemFont(ofSize: 5), after: 1, spacing: 0)
    private static let title = attributes(.systemFont(ofSize: 17, weight: .semibold), after: 6)
    private static let subtitle = attributes(.systemFont(ofSize: 15, weight: .semibold), after: 5)
    private static let quote = attributes(bodyFont, color: .secondaryLabelColor, left: 12)
    private static let list: Attributes = {
        var style = body
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2.5
        paragraph.paragraphSpacing = 3
        paragraph.headIndent = 15
        style[.paragraphStyle] = paragraph
        return style
    }()
    private static let code = attributes(codeFont, left: 12, after: 0, spacing: 1.5)
    private static let codeHeading = attributes(
        .systemFont(ofSize: 11.5, weight: .medium), color: .secondaryLabelColor, left: 12, after: 5
    )

    static func question(_ text: String, first: Bool) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.paragraphSpacingBefore = first ? 0 : 16
        style.paragraphSpacing = 10
        return NSAttributedString(
            string: text + "\n",
            attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
            ]
        )
    }

    static func extensionText(_ suffix: String, group: String?) -> NSAttributedString {
        var style = group == nil ? body : code
        if let group { style[codeGroup] = group }
        return NSAttributedString(string: suffix, attributes: style)
    }

    static func append(
        _ line: MarkdownLine, to output: NSMutableAttributedString, group: inout String?, sealed: Bool
    ) {
        var style: Attributes
        var content = line.text
        var copyRange: NSRange?
        switch line.kind {
        case .heading(let level): style = level <= 2 ? title : subtitle
        case .paragraph: style = line.text.isEmpty ? blank : body
        case .quote: style = quote
        case .list: style = list
        case .rule:
            style = attributes(.systemFont(ofSize: 11), color: .separatorColor)
            content = "────────────"
        case .codeHeader(let language):
            style = codeHeading
            group = UUID().uuidString
            content = language.isEmpty ? (japanese ? "コード" : "Code") : language
            if sealed {
                let copy = japanese ? "コードをコピー" : "Copy code"
                content += "     "
                copyRange = NSRange(location: output.length + content.utf16.count, length: copy.utf16.count)
                content += copy
            }
        case .code: style = code
        case .codeEnd:
            group = nil
            return
        }
        if let group { style[codeGroup] = group }
        let start = output.length
        output.append(NSAttributedString(string: content + (sealed ? "\n" : ""), attributes: style))
        if let copyRange {
            output.addAttribute(.link, value: "nekopane:copy-code", range: copyRange)
        }
        for span in line.spans {
            let range = NSRange(location: start + span.range.location, length: span.range.length)
            output.addAttributes(attributes(for: span.style), range: range)
        }
    }

    private static func attributes(for style: MarkdownSpan.Style) -> Attributes {
        switch style {
        case .strong: return [.font: strongFont]
        case .emphasis: return [.font: emphasisFont]
        case .monospace:
            return [.font: codeFont, .backgroundColor: NSColor.labelColor.withAlphaComponent(0.07)]
        case .strike: return [.strikethroughStyle: NSUnderlineStyle.single.rawValue]
        case .link(let link): return [.link: link]
        case .keyword: return [.foregroundColor: NSColor.systemPurple]
        case .number: return [.foregroundColor: NSColor.systemBlue]
        case .string: return [.foregroundColor: NSColor.systemRed]
        case .comment: return [.foregroundColor: NSColor.secondaryLabelColor]
        case .function: return [.foregroundColor: NSColor.systemTeal]
        }
    }
}
