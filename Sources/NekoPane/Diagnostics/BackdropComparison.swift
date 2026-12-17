#if NEKOPANE_DIAGNOSTICS
import AppKit

extension PanelPerformance {
    static func compareBackdrops(output: URL) throws {
        let view = TranscriptView(frame: NSRect(x: 0, y: 0, width: 635, height: 300))
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        defer { window.close() }

        let prose = String(repeating: "Plain text 🐈\n", count: 20)
        let wrap = String(repeating: "let name = \"日本語 🐈\"; ", count: 12)
        let first = String(repeating: "let short = 42\n\(wrap)\n", count: 12)
        let second = String(repeating: "func next() {}\n\n\(wrap)\n", count: 12)
        let fence = String(repeating: "`", count: 3)
        view.beginTurn(question: "Compare backgrounds")
        view.append(prose + "\(fence)swift\n\(first)\(fence)\n\(fence)go\n\(second)\(fence)\n" + prose)
        view.finish()
        view.scrollToEnd()
        let original = view.displayedText as NSString
        guard let scroll = view.subviews.compactMap({ $0 as? NSScrollView }).first,
              let text = scroll.documentView as? NSTextView, let manager = text.textLayoutManager,
              view.code(at: original.range(of: "swift").location) == first,
              view.code(at: original.range(of: "go").location) == second
        else { throw Failure("Expected two independently copyable code blocks") }

        func drawWholeBlocks() throws {
            var blocks = [String: CGRect]()
            let origin = text.textContainerOrigin
            let width = text.bounds.width - 2 * origin.x
            _ = manager.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { part in
                guard let paragraph = part.textElement as? NSTextParagraph else { return true }
                let line = paragraph.attributedString
                guard line.length > 0, let id = line.attribute(TranscriptStyle.codeGroup, at: 0,
                    effectiveRange: nil) as? String else { return true }
                let frame = part.layoutFragmentFrame
                let full = CGRect(x: origin.x, y: frame.minY + origin.y, width: width, height: frame.height)
                blocks[id] = (blocks[id] ?? .null).union(full)
                return true
            }
            guard blocks.count == 2 else { throw Failure("Missing reference code block") }
            NSColor.labelColor.withAlphaComponent(0.055).setFill()
            for box in blocks.values.sorted(by: { $0.minY < $1.minY }) {
                let frame = view.convert(box, from: text).insetBy(dx: 0, dy: -3)
                NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8).fill()
            }
        }

        func pixels(_ probe: ScrollProfile?, scale: Int) throws -> Data {
            let box = view.bounds
            let w = Int(box.width) * scale, h = Int(box.height) * scale
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32),
                let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
            else { throw Failure("No backdrop bitmap") }
            NSGraphicsContext.saveGraphicsState()
            ScrollProfile.active = probe
            defer {
                ScrollProfile.active = nil
                NSGraphicsContext.restoreGraphicsState()
            }
            NSGraphicsContext.current = graphics
            graphics.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            graphics.cgContext.clear(box)
            var referenceError: Error?
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                if probe != nil {
                    view.draw(box)
                } else {
                    do { try drawWholeBlocks() }
                    catch { referenceError = error }
                }
            }
            if let referenceError { throw referenceError }
            guard let bytes = bitmap.bitmapData else { throw Failure("Missing backdrop pixels") }
            return Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }

        var reports = [[String: Any]]()
        let stops = Array(0...24) + Array((0..<24).reversed()) + [19, 4, 23, 1, 12, 0]
        for (width, height, scale) in [(635, 300, 1), (409, 260, 2)] {
            let size = NSSize(width: CGFloat(width), height: CGFloat(height))
            window.setContentSize(size)
            var light: Data?
            for dark in [false, true] {
                let name: NSAppearance.Name = dark ? .darkAqua : .aqua
                window.appearance = NSAppearance(named: name)
                view.scrollToEnd()
                window.displayIfNeeded()
                guard view.bounds.size == size, view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name
                else { throw Failure("Wrong backdrop size or appearance") }
                var interior = 0, boundary = 0, clear = 0
                var oldErrors = 0, newErrors = 0, extended = 0
                var differences = [[Int]]()
                _ = try pixels(nil, scale: scale)
                var wrapped = false, jumped = false
                var ink: Data?
                for (step, stop) in stops.enumerated() {
                    try autoreleasepool {
                        let before = scroll.documentVisibleRect.minY
                        let y = floor((text.bounds.height - scroll.contentSize.height) * CGFloat(stop) / 24)
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        view.layoutSubtreeIfNeeded()
                        window.displayIfNeeded()
                        if step > 0, abs(scroll.documentVisibleRect.minY - before) > size.height { jumped = true }
                        if !wrapped, let range = manager.textViewportLayoutController.viewportRange {
                            _ = manager.enumerateTextLayoutFragments(from: range.location, options: []) { fragment in
                                guard fragment.rangeInElement.location.compare(range.endLocation) == .orderedAscending
                                else { return false }
                                wrapped = fragment.textLineFragments.count > 1
                                return !wrapped
                            }
                        }
                        let old = ScrollProfile(.paintRounded), new = ScrollProfile(.paintRect)
                        let originalPixels = try pixels(old, scale: scale)
                        let result = try pixels(new, scale: scale)
                        let reference = try pixels(nil, scale: scale)
                        if originalPixels != reference { oldErrors += 1 }
                        if result != reference {
                            newErrors += 1
                            let changed = result.indices.filter { result[$0] != reference[$0] }
                            let rows = changed.map { $0 / (width * scale * 4) }
                            differences.append([step, changed.count, rows.min() ?? -1, rows.max() ?? -1])
                        }
                        extended += new.extensions
                        guard old.rounded == new.rectangles + new.rounded,
                              old.rectangles == 0, new.rectangles == new.interiors else {
                            throw Failure("Backdrop mismatch at width \(width), dark \(dark), step \(step)")
                        }
                        if new.rectangles > 0 {
                            let center = ((height * scale / 2) * width * scale + width * scale / 2) * 4
                            let pixel = result.subdata(in: center..<(center + 4))
                            guard pixel.contains(where: { $0 != 0 }) else { throw Failure("Empty rectangle") }
                            ink = pixel
                            interior += 1
                        } else if result.contains(where: { $0 != 0 }) {
                            boundary += 1
                        } else {
                            clear += 1
                        }
                    }
                }
                guard let ink, wrapped, jumped, interior > 0, boundary > 0, clear > 0,
                      view.displayedText == original as String else { throw Failure("Incomplete mixed backdrop check") }
                if dark, ink == light { throw Failure("Backdrop did not change with appearance") }
                if !dark { light = ink }
                reports.append([
                    "width": width, "height": height, "bitmapScale": scale, "dark": dark,
                    "identical": stops.count - newErrors, "oldErrors": oldErrors,
                    "differences": differences, "extended": extended,
                    "interior": interior, "boundary": boundary, "clear": clear,
                    "wrapped": wrapped, "jumped": jumped,
                ])
            }
        }
        try JSONSerialization.data(withJSONObject: reports, options: [.sortedKeys, .prettyPrinted])
            .write(to: output, options: .atomic)
    }
}
#endif
