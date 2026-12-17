import AppKit

private extension TranscriptStyle {
    static func appendDictionaryControl(_ rows: [MarkdownLine], to output: NSMutableAttributedString, group: String?) {
        let source = rows.map(\.text).joined(separator: "\n") + "\n"
        var start = output.length
        output.append(extensionText(source, group: group))
        for line in rows {
            for span in line.spans {
                let color: NSColor
                switch span.style {
                case .keyword: color = keyword
                case .number: color = number
                case .string: color = literal
                case .comment: color = comment
                case .function: color = function
                default: preconditionFailure("Expected a syntax token")
                }
                let range = NSRange(location: start + span.range.location, length: span.range.length)
                output.addAttributes([.foregroundColor: color], range: range)
            }
            start += line.text.utf16.count + 1
        }
    }
}

@main @MainActor
enum StyleBenchmark {
    enum Method: String, CaseIterable {
        case row, dictionary, batch
    }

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

    static func build(_ rows: [MarkdownLine], method: Method) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        var group: String? = "fixture"
        switch method {
        case .row:
            for row in rows { TranscriptStyle.append(row, to: result, group: &group, sealed: true) }
        case .dictionary:
            TranscriptStyle.appendDictionaryControl(rows, to: result, group: group)
        case .batch:
            TranscriptStyle.append(rows, to: result, group: &group)
        }
        return result
    }

    static func run(_ count: Int) {
        let (source, code) = fixture(count)
        let expectedRows = rows(source)
        let expected = build(expectedRows, method: .dictionary)
        let spans = expectedRows.reduce(0) { $0 + $1.spans.count }
        precondition(source.count == count && expected.string == code && spans > 0)
        let view = NSTextView(usingTextLayoutManager: true)
        view.frame = NSRect(x: 0, y: 0, width: 652, height: 400)
        view.isEditable = false
        view.isSelectable = true
        guard let target = view.textStorage else { fatalError("Missing text storage") }
        defer { withExtendedLifetime(view) {} }
        func trial(method: Method) -> Trial {
            target.setAttributedString(NSAttributedString(string: ""))
            let a = ms()
            let lines = rows(source)
            let b = ms()
            let styled = build(lines, method: method)
            let c = ms()
            target.replaceCharacters(in: NSRange(location: 0, length: 0), with: styled)
            let d = ms()
            precondition(lines == expectedRows && styled.isEqual(to: expected) && target.string == code)
            return Trial(parse: b - a, build: c - b, storage: d - c)
        }

        let methods = Method.allCases
        var samples: [Method: [Trial]] = [:]
        for i in -1..<21 {
            let offset = (i + 1) % methods.count
            for method in methods[offset...] + methods[..<offset] {
                let observation = autoreleasepool { trial(method: method) }
                if i >= 0 { samples[method, default: []].append(observation) }
            }
        }
        print("characters=\(count) syntaxSpans=\(spans) codeRows=\(expectedRows.count) verifiedRounds=21")
        for method in methods {
            let runs = samples[method, default: []]
            for (metric, items) in [("parse", runs.map(\.parse)), ("style", runs.map(\.build)),
                                    ("transfer", runs.map(\.storage)), ("total", runs.map(\.total))] {
                let ordered = items.sorted()
                let summary = String(
                    format: "ms p50=%.3f p95=%.3f min=%.3f max=%.3f", ordered[10], ordered[19], ordered[0], ordered[20])
                print(method.rawValue, metric, summary)
            }
        }
        let pairs = zip(samples[.dictionary, default: []], samples[.batch, default: []])
        for (name, metric) in [("style", \Trial.build), ("total", \Trial.total)] {
            let ratios = pairs.map { $1[keyPath: metric] / $0[keyPath: metric] }.sorted()
            let faster = ratios.filter { $0 < 1 }.count
            let quartiles = String(format: "p25=%.3f p50=%.3f p75=%.3f", ratios[5], ratios[10], ratios[15])
            print("batch/dictionary", name, quartiles, "faster=\(faster)/\(ratios.count)")
        }
    }

    static func main() {
        _ = NSApplication.shared
        for count in [256, 4096, 100_000] { run(count) }
    }
}
