import AppKit

@main @MainActor
enum StyleBenchmark {
    struct Trial {
        let parse: Double
        let build: Double
        let storage: Double
        var total: Double { parse + build + storage }
    }

    static func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    static func fixture(_ count: Int) -> (String, String) {
        let fence = String(repeating: "`", count: 3)
        let head = "開始\n\n\(fence)swift\n"
        let tail = "\n\(fence)\n\n終端\n"
        func line(_ index: Int) -> String { "let v\(index + 1000) = 42  // 日本語 🐈\n" }
        let width = line(0).count
        let size = count - head.count - tail.count
        let body = (0..<(size / width)).map(line).joined() + String(repeating: "x", count: size % width)
        return (head + body + tail, body + "\n")
    }

    static func rows(_ source: String) -> [MarkdownLine] {
        var stream = MarkdownStream()
        guard case .render(let complete, nil) = stream.append(source) else { fatalError("Incomplete fixture") }
        return complete.filter { $0.kind == .code }
    }

    static func build(_ rows: [MarkdownLine], batch: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        var group: String? = "fixture"
        if batch {
            TranscriptStyle.append(rows, to: result, group: &group)
        } else {
            for row in rows { TranscriptStyle.append(row, to: result, group: &group, sealed: true) }
        }
        return result
    }

    static func run(_ count: Int) {
        let (source, code) = fixture(count)
        let expectedRows = rows(source)
        let expected = build(expectedRows, batch: false)
        let spans = expectedRows.reduce(0) { $0 + $1.spans.count }
        precondition(source.count == count && expected.string == code && spans > 0)
        let view = NSTextView(usingTextLayoutManager: true)
        view.frame = NSRect(x: 0, y: 0, width: 652, height: 400)
        view.isEditable = false
        view.isSelectable = true
        guard let target = view.textStorage else { fatalError("Missing text storage") }
        defer { withExtendedLifetime(view) {} }
        func trial(batch: Bool) -> Trial {
            target.setAttributedString(NSAttributedString(string: ""))
            let a = ms()
            let lines = rows(source)
            let b = ms()
            let styled = build(lines, batch: batch)
            let c = ms()
            target.replaceCharacters(in: NSRange(location: 0, length: 0), with: styled)
            let d = ms()
            precondition(lines == expectedRows && styled.isEqual(to: expected) && target.string == code)
            return Trial(parse: b - a, build: c - b, storage: d - c)
        }

        var samples = [[Trial]](repeating: [], count: 2)
        for i in -1..<21 {
            for key in (i.isMultiple(of: 2) ? [0, 1] : [1, 0]) {
                let observation = autoreleasepool { trial(batch: key == 1) }
                if i >= 0 { samples[key].append(observation) }
            }
        }
        print("characters=\(count) syntaxSpans=\(spans) codeRows=\(expectedRows.count) verifiedPairs=21")
        for (key, label) in ["row", "batch"].enumerated() {
            for (metric, items) in [("parse", samples[key].map(\.parse)), ("style", samples[key].map(\.build)),
                                    ("transfer", samples[key].map(\.storage)), ("total", samples[key].map(\.total))] {
                let ordered = items.sorted()
                print(label, metric, String(format: "ms p50=%.3f p95=%.3f min=%.3f max=%.3f", ordered[10], ordered[19], ordered[0], ordered[20]))
            }
        }
    }

    static func main() {
        _ = NSApplication.shared
        for count in [256, 4096, 100_000] { run(count) }
    }
}
