import AppKit
import Testing

@testable import NekoPaneKit

@MainActor
@Suite(.serialized)
struct TranscriptTests {
    private func makeView() -> TranscriptView {
        _ = NSApplication.shared
        return TranscriptView(frame: NSRect(x: 0, y: 0, width: 520, height: 220))
    }

    @Test func unfinishedTextAndFinalReplacementBelongToTheLastQuestion() {
        let transcript = makeView()
        transcript.beginTurn(question: "What runs first?")
        transcript.append("**Return**.")
        transcript.finish()
        transcript.beginTurn(question: "日本語で")
        transcript.append("仮の")
        transcript.append("返答")
        let partial = transcript.displayedText
        #expect(partial.contains("仮の返答"))
        transcript.replaceAnswer("関数が戻る直前に `defer` を実行します。")
        transcript.finish()
        let result = transcript.displayedText
        #expect(result.contains("What runs first?\nReturn.\n日本語で\n"))
        #expect(!result.contains("仮の"))
        #expect(result.contains("関数が戻る直前に defer を実行します。"))
        transcript.reset()
        #expect(transcript.displayedText.isEmpty)
        #expect(transcript.preferredHeight(width: 520, limit: 220) == 0)
    }

    @Test func copyIncludesOnlyTheSelectedBlockAndPreservesIndentation() {
        let transcript = makeView()
        transcript.beginTurn(question: "🐈")
        transcript.append("```go\n  defer f(\"一\")\n```\n\n`")
        transcript.append("``swift\nprint(\"二\")")
        transcript.finish()
        let visible = transcript.displayedText as NSString
        let first = visible.range(of: "go").location
        let second = visible.range(of: "swift").location
        #expect(transcript.code(at: first) == "  defer f(\"一\")\n")
        #expect(transcript.code(at: second) == "print(\"二\")\n")
        #expect(transcript.code(at: 0) == nil)
    }

    @Test func adjacentCodeBlocksKeepUnicodeColorsAndTheirOwnCopyRanges() throws {
        let view = makeView()
        let fence = String(repeating: "`", count: 3)
        let first = "let pet = \"🐈\"\n\n  print(42) // 猫\n"
        let second = "func f() {\n    println(\"二\")"
        view.beginTurn(question: "説明して")
        view.append("\(fence)swift\n\(first)\(fence)\n\(fence)go\n\(second)")
        let text = view.displayedText as NSString
        let number = text.range(of: "42").location
        let partial = text.range(of: "二").location
        try #require(number != NSNotFound && partial != NSNotFound)
        #expect(view.code(at: number) == first)
        #expect(view.code(at: partial) == second)
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let storage = try #require((scroll.documentView as? NSTextView)?.textStorage)
        var colored = NSRange()
        let color = storage.attribute(.foregroundColor, at: number, effectiveRange: &colored) as? NSColor
        #expect(color == TranscriptStyle.link)
        #expect(colored == text.range(of: "42"))
        view.append("\n}\n\(fence)\n終端")
        view.finish()
        #expect(view.code(at: number) == first)
        #expect(view.code(at: partial) == second + "\n}\n")
        let end = (view.displayedText as NSString).range(of: "終端").location
        try #require(end != NSNotFound)
        #expect(view.code(at: end) == nil)
    }

    @Test func scrollingInsideOneCodeBlockKeepsBothEdgesFilled() throws {
        _ = NSApplication.shared
        let view = TranscriptView(frame: NSRect(x: 0, y: 0, width: 635, height: 416))
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        defer { window.close() }

        view.beginTurn(question: "Scroll")
        let code = String(repeating: "let item = 42 // 日本語 🐈\n", count: 400)
        view.append("~~~swift\n" + code + "~~~\n")
        view.finish()
        view.scrollToEnd()
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let width = Int(view.bounds.width), height = Int(view.bounds.height)
        let row = 4 * width
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: row, bitsPerPixel: 32))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        let bytes = try #require(bitmap.bitmapData)
        func backdropRow(_ y: Int) -> Data { Data(bytes: bytes.advanced(by: row * y), count: row) }

        for position in 1_800..<1_824 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(position)))
            scroll.reflectScrolledClipView(scroll.contentView)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try #require(abs(scroll.documentVisibleRect.minY - CGFloat(position)) < 1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.clear(view.bounds)
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
            let middle = backdropRow(height / 2)
            let center = (width / 2) * 4
            try #require(middle[center..<(center + 4)].contains { $0 != 0 })
            #expect(middle.prefix(4).allSatisfy { $0 == 0 })
            #expect(backdropRow(0) == middle, "First row changed at \(position)")
            #expect(backdropRow(height - 1) == middle, "Last row changed at \(position)")
        }
    }

    @Test func followingTheLastLinePausesWhileReadingAndResumesWithEnd() async throws {
        let transcript = makeView()
        let window = NSWindow(
            contentRect: transcript.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = transcript
        window.orderFront(nil)
        defer { window.close() }
        transcript.beginTurn(question: "Long answer")
        let initial = transcript.preferredHeight(width: 520, limit: 220)
        #expect(initial > 0 && initial < 220)
        transcript.append(String(repeating: "本文とサンプルコードを確認してください。\n", count: 5_000) + "途中👩🏽‍💻")
        #expect(transcript.preferredHeight(width: 520, limit: 220) == 220)
        let scroll = try #require(transcript.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView as? NSTextView)
        #expect(document.textLayoutManager != nil)
        #expect(document.isSelectable)

        func checkVisible(_ suffix: String) async throws {
            let range = (document.string as NSString).range(of: suffix)
            try #require(range.location != NSNotFound)
            func checkFrame() {
                transcript.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                let previous = document.visibleRect
                let visible = window.convertToScreen(document.convert(previous, to: nil))
                let rect = document.firstRect(forCharacterRange: range, actualRange: nil)
                let gap = document.bounds.maxY - previous.maxY
                #expect(!rect.isEmpty && visible.insetBy(dx: -1, dy: -1).contains(rect),
                        "Last marker \(rect), viewport \(visible), gap \(gap)")
            }
            checkFrame()
            try await Task.sleep(for: .milliseconds(80))
            checkFrame()
        }
        try await checkVisible("👩🏽‍💻")
        let bottom = scroll.documentVisibleRect.minY
        try #require(bottom > scroll.contentSize.height)
        let selection = NSRange(location: 0, length: 4)
        document.setSelectedRange(selection)
        transcript.movePage(up: true)
        let before = scroll.documentVisibleRect.minY
        try #require(before < bottom)
        transcript.append("\n" + String(repeating: "続き\n", count: 40) + "再開")
        transcript.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        #expect(abs(scroll.documentVisibleRect.minY - before) < 1)
        transcript.scrollToEnd()
        try await checkVisible("再開")
        transcript.append("\n" + String(repeating: "次\n", count: 40) + "最終行")
        transcript.finish()
        try await checkVisible("最終行")
        #expect(transcript.displayedText.hasSuffix("最終行\n"))
        #expect(document.selectedRange() == selection)
    }

    @Test func codeTintTracksTheVisibleRowsAcrossDistantJumps() throws {
        let view = makeView()
        let host = NSView(frame: NSRect(x: 0, y: 0, width: view.bounds.width, height: view.bounds.height + 80))
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        view.setFrameOrigin(NSPoint(x: 0, y: 40))
        host.addSubview(view)
        window.appearance = NSAppearance(named: .aqua)
        window.orderFront(nil)
        defer { window.close() }
        let prose = String(repeating: "short line\n", count: 350)
        let source = String(repeating: "let word = 42\n", count: 5_000)
        let fence = String(repeating: "`", count: 3)
        view.beginTurn(question: "Read the code")
        view.append(prose + fence + "swift\n" + source + fence + "\n" + prose)
        view.finish()
        view.scrollToEnd()
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try #require(scroll.documentView as? NSTextView)
        func pixel(at fraction: CGFloat) throws -> NSColor {
            let y = (text.bounds.height - scroll.bounds.height) * fraction
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let x = image.pixelsWide * 4 / 5
            for edge in [38, 262] {
                let outside = try #require(image.colorAt(x: x, y: image.pixelsHigh * edge / 300))
                let edgeColor = try #require(outside.usingColorSpace(.sRGB))
                #expect(ink(edgeColor) < 0.015)
            }
            let color = try #require(image.colorAt(x: x, y: image.pixelsHigh / 2))
            return try #require(color.usingColorSpace(.sRGB))
        }
        func ink(_ color: NSColor) -> CGFloat {
            (1 - color.redComponent) * color.alphaComponent
        }
        let before = try pixel(at: 0)
        let middle = try pixel(at: 0.5)
        let after = try pixel(at: 1)
        let restored = try pixel(at: 0.65)
        #expect(ink(middle) > ink(before) + 0.015)
        #expect(ink(restored) > ink(after) + 0.015)
        #expect(view.code(at: (view.displayedText as NSString).range(of: "let word").location) == source)
        #expect(text.isSelectable && text.textLayoutManager != nil)
    }

    @Test func syntaxHasReadableContrastInBothAppearances() throws {
        let transcript = makeView()
        transcript.beginTurn(question: "Sample")
        transcript.append("```go\nfunc main() { fmt.Println(\"Hello\", 42) // Go\n}\n```")
        transcript.finish()
        let scroll = try #require(transcript.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try #require(scroll.documentView as? NSTextView)
        let storage = try #require(text.textStorage)
        let string = storage.string as NSString
        func luminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
            func linear(_ x: CGFloat) -> CGFloat {
                x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            let gray: CGFloat = name == .aqua ? 0.94 : 0.16
            let background = luminance(gray, gray, gray)
            var colors = Set<String>()
            for token in ["func", "Println", "Hello", "42", "//"] {
                let offset = string.range(of: token).location
                try #require(offset != NSNotFound)
                let dynamic = try #require(storage.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor)
                var resolved: NSColor?
                appearance.performAsCurrentDrawingAppearance { resolved = dynamic.usingColorSpace(.sRGB) }
                let rgb = try #require(resolved)
                colors.insert(rgb.description)
                let ink = luminance(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
                let ratio = (max(ink, background) + 0.05) / (min(ink, background) + 0.05)
                #expect(ratio >= 4.5)
            }
            #expect(colors.count >= 4)
        }
    }
}
