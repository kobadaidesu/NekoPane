import Foundation

@main
enum MarkdownBenchmark {
    struct Sample {
        let elapsed: Double
        let steps: [Double]
        let bytes: Int
        let rows: Int
    }

    static func main() {
        let trials = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 11
        precondition(trials > 0)
        let unit = """
            ## Go の遅延実行
            **defer** runs just before the current function returns. 設定を変更する必要はありません。

            ```go
            func show() {
                defer fmt.Println("最後")
                fmt.Println("first") // visible now
            }
            ```

            - When do `defer` arguments get evaluated?
            - どの順番で呼び出されますか？ 🐈

            """
        let source = String(String(repeating: unit, count: 100_000 / unit.count + 1).prefix(100_000))
        var rest = source[...]
        var chunks: [String] = []
        while !rest.isEmpty {
            chunks.append(String(rest.prefix(256)))
            rest = rest.dropFirst(256)
        }
        var parser = MarkdownStream()
        guard case .render(let head, _) = parser.append(source),
            case .render(let tail, _) = parser.finish()
        else { fatalError("Invalid final result") }
        let expected = head + tail
        precondition(expected.first?.text == "Go の遅延実行")
        precondition(expected.contains { $0.kind == .code && $0.spans.contains { $0.style == .keyword } })
        print("characters=\(source.count) updates=\(chunks.count) finalRows=\(expected.count) trials=\(trials)")
        var full: [Sample] = []
        var incremental: [Sample] = []
        for index in 0..<trials {
            for replay in index.isMultiple(of: 2) ? [true, false] : [false, true] {
                let sample = run(chunks: chunks, replay: replay, expected: expected)
                if replay { full.append(sample) } else { incremental.append(sample) }
            }
        }
        report("full", full)
        report("incremental", incremental)
    }

    static func run(chunks: [String], replay: Bool, expected: [MarkdownLine]) -> Sample {
        var parser = MarkdownStream()
        var source = ""
        var rows: [MarkdownLine] = []
        var updates: [Double] = []
        var bytes = 0
        var work = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for chunk in chunks {
            let before = DispatchTime.now().uptimeNanoseconds
            if replay {
                parser = MarkdownStream()
                rows.removeAll(keepingCapacity: true)
                source += chunk
            }
            let input = replay ? source : chunk
            bytes += input.utf8.count
            switch parser.append(input) {
            case .render(let complete, let preview):
                rows += complete
                work += complete.count + (preview == nil ? 0 : 1)
            case .extend:
                work += 1
            }
            updates.append(milliseconds(since: before))
        }
        if case .render(let final, _) = parser.finish() {
            rows += final
            work += final.count
        }
        let elapsed = milliseconds(since: start)
        precondition(rows == expected && updates.count == chunks.count, "Mismatched output")
        return Sample(elapsed: elapsed, steps: updates, bytes: bytes, rows: work)
    }

    static func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    static func report(_ label: String, _ samples: [Sample]) {
        let totals = samples.map(\.elapsed).sorted()
        let steps = samples.flatMap(\.steps).sorted()
        func percentile(_ sorted: [Double], _ p: Double) -> Double {
            sorted[Int(ceil(p * Double(sorted.count))) - 1]
        }
        print(
            "\(label) verified=\(samples.count) inputBytesPerRun=\(samples[0].bytes) rowsEmittedPerRun=\(samples[0].rows)"
        )
        print(
            String(
                format: "total ms p50=%.3f p95=%.3f min=%.3f max=%.3f update p95=%.3f",
                percentile(totals, 0.50), percentile(totals, 0.95), totals[0], totals[totals.count - 1],
                percentile(steps, 0.95)))
    }
}
