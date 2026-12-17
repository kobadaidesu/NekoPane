import Foundation
import Testing

@testable import NekoCore

private func parse(_ chunks: [String]) -> [MarkdownLine] {
    var stream = MarkdownStream()
    var lines: [MarkdownLine] = []
    for chunk in chunks {
        if case .render(let completed, _) = stream.append(chunk) {
            lines += completed
        }
    }
    if case .render(let completed, let preview) = stream.finish() {
        lines += completed
        #expect(preview == nil)
    }
    return lines
}

private func styledText(_ line: MarkdownLine, _ style: MarkdownSpan.Style) -> [String] {
    line.spans.filter { $0.style == style }.map { (line.text as NSString).substring(with: $0.range) }
}

@Test func boundariesNeverMixCodeAndProse() {
    let source = "## 使い方\r\n\n````go example\n  defer speak(\"猫\")\n```\n~~~\n````   \r\n- **Done**!"
    let lines = parse([source])
    #expect(
        lines.map(\.kind) == [.heading(2), .paragraph, .codeHeader("go"), .code, .code, .code, .codeEnd, .list])
    #expect(lines.map(\.text) == ["使い方", "", "", "  defer speak(\"猫\")", "```", "~~~", "", "• Done!"])
    #expect(styledText(lines[3], .keyword) == ["defer"])
    #expect(styledText(lines[3], .string) == ["\"猫\""])
    #expect(styledText(lines[7], .strong) == ["Done"])
    let scalars = source.unicodeScalars.map(String.init)
    #expect(parse(scalars) == lines)
    for boundary in scalars.indices {
        #expect(parse([scalars[..<boundary].joined(), scalars[boundary...].joined()]) == lines)
    }
}

@Test func anUnterminatedFenceStillDisplaysItsLastLine() {
    let lines = parse(["~~", "~py\n", "print('😀') # 🐈\r", "\n**literal**"])
    #expect(lines.map(\.kind) == [.codeHeader("py"), .code, .code])
    #expect(lines.last?.text == "**literal**")
    #expect(styledText(lines[1], .comment) == ["# 🐈"])
}

@Test func inlineRangesAreUTF16AndDoNotReplaceUnclosedMarkup() {
    let line = parse(["👩🏽‍💻 **設定** e\u{301} `x*y` と *語* ~~old~~ snake_case_2 **incomplete"])[0]
    #expect(line.text == "👩🏽‍💻 設定 e\u{301} x*y と 語 old snake_case_2 **incomplete")
    #expect(styledText(line, .strong) == ["設定"])
    #expect(styledText(line, .monospace) == ["x*y"])
    #expect(styledText(line, .emphasis) == ["語"])
    #expect(styledText(line, .strike) == ["old"])
}

@Test func onlyWebLinksBecomeInteractive() {
    let line = parse(["[docs](https://example.com) [app](file:///private) ![img](https://example.org)"])[0]
    #expect(line.text == "docs [app](file:///private) ![img](https://example.org)")
    #expect(line.spans.count == 1)
    #expect(line.spans.first?.style == .link("https://example.com"))
}

@Test func updateExposesUnfinishedRowsWithoutResendingSealedRows() {
    var stream = MarkdownStream()
    guard case .render(let rows, let tail) = stream.append("先頭\n後") else {
        Issue.record("The first line must be committed")
        return
    }
    #expect(rows.map(\.text) == ["先頭"])
    #expect(tail?.text == "後")
    guard case .render(let nextRows, let nextTail) = stream.append("半\n") else {
        Issue.record("The second line must be committed")
        return
    }
    #expect(nextRows.map(\.text) == ["後半"])
    #expect(nextTail == nil)
}

@Test func aHundredThousandCharactersSurviveSmallChunks() {
    var stream = MarkdownStream()
    let chunk = String(repeating: "あ", count: 10)
    var visible = ""
    var work = 0
    for _ in 0..<10_000 {
        switch stream.append(chunk) {
        case .render(let completed, let preview):
            #expect(completed.isEmpty)
            visible = preview?.text ?? ""
            work += visible.utf8.count
        case .extend(let text):
            visible += text
            work += text.utf8.count
        }
    }
    #expect(visible == String(repeating: "あ", count: 100_000))
    #expect(work < visible.utf8.count * 2)
    guard case .render(let rows, _) = stream.finish() else {
        Issue.record("Missing final paragraph")
        return
    }
    #expect(rows.map(\.text) == [visible])
}

@Test func ordinaryCodeCannotCloseAnActiveFence() {
    let lines = parse(["~~~go\n    ~~~\n~~~extra\n", "var x = 12 // return\n~~~\n1. read\n> tip\n---\n"])
    #expect(lines.map(\.kind) == [.codeHeader("go"), .code, .code, .code, .codeEnd, .list, .quote, .rule])
    #expect(styledText(lines[3], .keyword) == ["var"])
    #expect(styledText(lines[3], .number) == ["12"])
    #expect(styledText(lines[3], .comment) == ["// return"])
}

@Test func sealsLongPreviewsOnceAndKeepsAllInlineText() {
    let longLine = String(repeating: "**猫**", count: 20_000)
    let lines = parse([String(longLine.prefix(5_000)), String(longLine.dropFirst(5_000)), "\r", "\nlast"])
    #expect(lines.count == 2)
    #expect(lines.first?.text == String(repeating: "猫", count: 20_000))
    #expect(lines.first?.spans.last?.range == NSRange(location: 19_999, length: 1))
    #expect(lines.last?.text == "last")
}

@Test func codeCommentsKeepUnicodeRangesAndRespectTheFenceLanguage() {
    let lines = parse([
        "~~~go\nif(_run2(42)) // 変数 👩🏽‍💻\n~~~\n~~~Py\nreturn n // 2 # 猫 🐈\n~~~\n"
    ])
    #expect(styledText(lines[1], .keyword) == ["if"])
    #expect(styledText(lines[1], .function) == ["_run2"])
    #expect(styledText(lines[1], .number) == ["42"])
    #expect(styledText(lines[1], .comment) == ["// 変数 👩🏽‍💻"])
    #expect(styledText(lines[4], .keyword) == ["return"])
    #expect(styledText(lines[4], .number) == ["2"])
    #expect(styledText(lines[4], .comment) == ["# 猫 🐈"])
}

@Test func codeRespectsQuotedMarkersAndNumberBoundaries() {
    let lines = parse([
        "~~~swift\nlet x = f(12.34, 0xff, 2x, 7_8)\ncafe\u{301}(9)\n\"//\" /* 99 */ // 🐈\n~~~"
    ])
    #expect(styledText(lines[1], .number) == ["12.34"])
    #expect(styledText(lines[2], .function) == ["cafe\u{301}"])
    #expect(styledText(lines[3], .string) == ["\"//\""])
    #expect(styledText(lines[3], .comment) == ["/* 99 */", "// 🐈"])
}

@Test func longCodeKeepsTheFinalCallAndItsComment() throws {
    let identifier = String(repeating: "a", count: 100_000)
    let lines = parse(["~~~swift\n", identifier, "(\"猫\", 1.5) // 🐈\n~~~\n"])
    let code = try #require(lines.first { $0.kind == .code })
    #expect(code.spans.first?.style == .function)
    #expect(code.spans.first?.range == NSRange(location: 0, length: identifier.utf16.count))
    #expect(styledText(code, .string) == ["\"猫\""])
    #expect(styledText(code, .number) == ["1.5"])
    #expect(styledText(code, .comment) == ["// 🐈"])
}
