#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin
import NekoCore
import QuartzCore

/// Requires a running app, isolated defaults and a WindowServer session.
@MainActor
enum PanelPerformance {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private struct Fixture: AnswerProvider {
        let source: String
        let code: String
        let chunks: [String]

        init() {
            let fence = "```"
            let head = "開始\n\n\(fence)swift\n"
            let tail = "\n\(fence)\n\n終端\n"
            // Distinct fixed-width lines catch skipped or reordered deltas.
            func line(_ index: Int) -> String { "let v\(index + 1000) = 42  // 日本語 🐈\n" }
            let width = line(0).count
            let size = 100_000 - head.count - tail.count
            let body = (0..<(size / width)).map(line).joined()
                + String(repeating: "x", count: size % width)
            code = body + "\n"
            source = head + body + tail
            let characters = Array(source)
            chunks = stride(from: 0, to: characters.count, by: 256).map {
                String(characters[$0..<min($0 + 256, characters.count)])
            }
        }

        func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
            for chunk in chunks { await emit(.delta(chunk)) }
        }
        func interrupt(_ id: UUID) async {}
        func forget(threadID: String) async {}
    }

    static func firstInvocation(_ app: NekoDelegate) async throws -> Double {
        let start = now()
        guard let controller = app.controller else { throw Failure("Missing panel") }
        _ = try await invoke(controller)
        let latency = ms(start)
        controller.hide(restore: false)
        return latency
    }

    static func profile(
        controller: PanelController, output: URL, variant: ScrollProfile.Variant
    ) async throws {
        controller.switchMode(.temporary)
        _ = try await invoke(controller)
        defer {
            ScrollProfile.active = nil
            controller.hide(restore: false)
        }
        let fixture = Fixture()
        let probe = ScrollProfile(variant)
        ScrollProfile.active = probe
        guard let job = controller.session?.send(Question("Fixture"), via: fixture),
              let screen = controller.panel.screen else { throw Failure("Could not start scroll profile") }
        await job.value
        try await Task.sleep(for: .milliseconds(180))
        flush(controller.panel)
        try verify(controller, fixture: fixture)
        let (scroll, text) = try document(controller.pane.transcript)
        let original = text.string
        if variant == .singleStyle {
            let style = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            text.textStorage?.setAttributedString(NSAttributedString(string: original, attributes: [.font: style]))
            flush(controller.panel)
        }
        if variant == .sampled {
            try Data().write(to: output.appendingPathExtension("ready"), options: .atomic)
        }
        let metrics = try await pacedScroll(scroll, screen: screen)
        guard original == text.string else { throw Failure("Text changed in profile") }
        let trial: [String: Any] = ["variant": variant.rawValue, "scroll": metrics, "drawing": probe.report()]
        try JSONSerialization.data(withJSONObject: trial, options: [.sortedKeys, .prettyPrinted])
            .write(to: output, options: .atomic)
    }

    static func renderAndHide(_ controller: PanelController) async throws -> Int {
        controller.switchMode(.temporary)
        _ = try await invoke(controller)
        if controller.session?.exchanges.isEmpty == false { controller.perform(.newChat) }
        let fixture = Fixture()
        guard let session = controller.session, let job = session.send(Question("Fixture"), via: fixture)
        else { throw Failure("Could not start reply") }
        await job.value
        try await Task.sleep(for: .milliseconds(180))
        flush(controller.panel)
        guard !session.busy, session.lastAnswer == fixture.source else { throw Failure("Missing text") }
        try verify(controller, fixture: fixture)
        controller.hide(restore: false)
        return fixture.source.count
    }

    static func run(_ controller: PanelController, output: URL) async throws {
        guard !controller.visible, controller.session == nil else { throw Failure("Requires a clean diagnostics app") }
        defer { controller.hide(restore: false) }
        controller.switchMode(.temporary)
        let process = ProcessInfo.processInfo
        let cycles = Int(process.environment["NEKOPANE_STRESS_CYCLES"] ?? "100")
        guard let cycles, (20...10_000).contains(cycles) else { throw Failure("Expected 20…10000 stress cycles") }
        let toggles = try await warmInvokes(controller, cycles: cycles)
        guard let screen = controller.panel.screen else { throw Failure("Panel is off screen") }
        let fixture = Fixture()
        guard fixture.source.count == 100_000, fixture.chunks.joined() == fixture.source else {
            throw Failure("Invalid stream fixture")
        }
        let replay = try await replayTrials(controller, fixture: fixture)
        let partialReplay = try await suffixTrials(controller, fixture: fixture)
        let stream = try await appendTrial(controller, fixture: fixture)
        let scrolling = try await scrollTrial(controller, fixture: fixture)
        var report: [String: Any] = [
            "os": process.operatingSystemVersionString, "logicalCPUs": process.activeProcessorCount,
            "screenMaximumHz": screen.maximumFramesPerSecond, "backingScale": screen.backingScaleFactor,
            "panelWidthPt": controller.panel.frame.width, "panelHeightPt": controller.panel.frame.height,
            "sourceCharacters": fixture.source.count, "sourceUTF8Bytes": fixture.source.utf8.count,
            "chunks": fixture.chunks.count, "warm": toggles, "reply": replay, "stream": stream,
            "partialReplay": partialReplay, "scroll": scrolling, "finalFootprintBytes": try footprint(),
            "method": "Monotonic wall ms, nearest-rank percentiles. AppKit displayIfNeeded + CA flush measure client submission only. No scanout, FPS, hardware input or network timing.",
        ]
        func writeReport() throws {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output, options: .atomic)
        }
        do {
            let (scroll, _) = try document(controller.pane.transcript)
            report["displayLink"] = try await pacedTrials(controller, scroll: scroll, screen: screen)
        } catch {
            report["displayLink"] = ["error": error.localizedDescription]
            try writeReport()
            throw error
        }
        try writeReport()
    }

    @TaskLocal static var replay: ReplayTrace?

    @MainActor
    final class ReplayTrace {
        enum Phase: String, CaseIterable {
            case resolveAndPlace, prepareAnswer, parse, style, storage
            case finishAndControls, resizeAndResponder, orderFront, untilKeyEditor
            case forcedLayout, forcedDisplay, caFlush
        }

        var start: UInt64 = 0
        private var marks: [(Phase, Double)] = []

        enum Strategy: String { case display, preSize, preSizeCap }
        let strategy: Strategy
        private(set) var provenHeight: CGFloat = 0
        var usedLineCap = false
        private var frames: [(target: NSRect, begin: Double, end: Double)] = []
        private var resizeEnd: Double?

        init(_ strategy: Strategy) {
            self.strategy = strategy
            marks.reserveCapacity(Phase.allCases.count)
        }

        func fillsPanel(_ answer: String, limit: CGFloat) -> Bool {
            // Only a closing fence omits a row, and two closers cannot be adjacent.
            // Count one point per guaranteed hard break, even for a blank paragraph.
            var remaining = 2 * Int(ceil(limit))
            for byte in answer.utf8 where byte == 10 {
                remaining -= 1
                if remaining == 0 {
                    provenHeight = limit
                    return true
                }
            }
            return false
        }

        func setFrame(_ target: NSRect, on panel: NSPanel) {
            let before = PanelPerformance.ms(start)
            panel.setFrame(target, display: true)
            frames.append((target, before, PanelPerformance.ms(start)))
        }

        func afterResize() { resizeEnd = PanelPerformance.ms(start) }

        func resizeDurations(presented: NSRect) throws -> [String: Double] {
            func time(_ phase: Phase) -> Double? { marks.first(where: { $0.0 == phase })?.1 }
            guard let resolved = time(.resolveAndPlace), let prepared = time(.prepareAnswer),
                  let begin = time(.finishAndControls), let end = time(.resizeAndResponder),
                  let resizeEnd, begin <= resizeEnd, resizeEnd <= end,
                  frames.count == 1, let frame = frames.first, frame.target == presented,
                  usedLineCap == (strategy == .preSizeCap) else { throw Failure("Unexpected hidden frame path") }
            let early = strategy != .display
            guard early == (provenHeight > 0),
                  frame.begin >= (early ? resolved : begin), frame.end <= (early ? prepared : resizeEnd)
            else { throw Failure("Frame set outside expected phase") }
            let duration = frame.end - frame.begin
            let late = early ? 0 : duration
            return [
                "earlyFrame": early ? duration : 0, "height": resizeEnd - begin - late,
                "setFrame": late, "responder": end - resizeEnd,
            ]
        }

        func end(_ phase: Phase, at elapsed: Double? = nil) {
            marks.append((phase, elapsed ?? PanelPerformance.ms(start)))
        }

        func durations() throws -> [String: Double] {
            guard marks.map(\.0) == Phase.allCases else { throw Failure("Unexpected replay phases \(marks)") }
            var previous = 0.0
            var result: [String: Double] = [:]
            for (phase, elapsed) in marks {
                result[phase.rawValue] = elapsed - previous
                previous = elapsed
            }
            return result
        }
    }

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func ms(_ start: UInt64) -> Double { Double(now() - start) / 1e6 }

    static func summary(_ values: [Double]) -> [String: Any] {
        let sorted = values.sorted()
        func percentile(_ p: Double) -> Double { sorted[Int(ceil(p * Double(sorted.count))) - 1] }
        return [
            "n": values.count, "min": sorted[0], "p50": percentile(0.50), "p95": percentile(0.95),
            "max": sorted[sorted.count - 1], "over8ms33": values.filter { $0 > 1000.0 / 120 }.count,
            "over50ms": values.filter { $0 > 50 }.count,
        ]
    }

    static func footprint() throws -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw Failure("Cannot read TASK_VM_INFO") }
        return info.phys_footprint
    }

    private static func flush(_ panel: NSPanel) {
        panel.contentView?.layoutSubtreeIfNeeded()
        replay?.end(.forcedLayout)
        panel.displayIfNeeded()
        replay?.end(.forcedDisplay)
        CATransaction.flush()
    }

    private static func editorReady(_ controller: PanelController) -> Bool {
        let panel = controller.panel
        let editor = controller.pane.composer.editor
        return controller.visible && panel.isKeyWindow && panel.firstResponder === editor && editor.window === panel
            && editor.isEditable && !editor.isHiddenOrHasHiddenAncestor && !editor.visibleRect.isEmpty
    }

    private static func invoke(_ controller: PanelController) async throws -> (key: Double, flush: Double) {
        let panel = controller.panel
        guard !controller.visible else { throw Failure("Panel did not hide") }
        let trace = replay
        let start = now()
        trace?.start = start
        controller.invoke()
        while !editorReady(controller) {
            guard ms(start) < 3000 else { throw Failure("Panel did not acquire keyboard focus in 3s") }
            await Task.yield()
        }
        let key = ms(start)
        trace?.end(.untilKeyEditor, at: key)
        flush(panel)
        let submitted = ms(start)
        trace?.end(.caFlush, at: submitted)
        guard editorReady(controller) else { throw Failure("Composer is unavailable") }
        return (key, submitted)
    }

    private static func warmInvokes(_ controller: PanelController, cycles: Int) async throws -> [String: Any] {
        for _ in 0..<5 {
            _ = try await invoke(controller)
            controller.hide(restore: false)
        }
        guard let session = controller.session else { throw Failure("Warmup did not open a session") }
        var keys = [Double](), submissions = [Double]()
        var bytes = [try footprint()]
        let quarter = cycles / 4
        for index in 1...cycles {
            let sample = try await invoke(controller)
            guard session === controller.session else { throw Failure("Warm context changed") }
            keys.append(sample.key)
            submissions.append(sample.flush)
            controller.hide(restore: false)
            await Task.yield()
            if index == cycles || index == quarter || index == cycles / 2 || index == cycles - quarter {
                bytes.append(try footprint())
            }
        }
        return [
            "warmupCycles": 5, "invokeToKeyEditorMs": summary(keys), "invokeToFlushMs": summary(submissions),
            "firstQuarterFlushMs": summary(Array(submissions.prefix(quarter))),
            "lastQuarterFlushMs": summary(Array(submissions.suffix(quarter))),
            "footprintBytesByQuarter": bytes, "footprintDeltaBytes": Int64(bytes[4]) - Int64(bytes[0]),
        ]
    }

    // Identical unpaced local streams through ChatSession, including production coalescing.
    private static func replayTrials(_ controller: PanelController, fixture: Fixture) async throws -> [String: Any] {
        _ = try await invoke(controller)
        var visible = [Double](), hidden = [Double]()
        var reopen: [(key: Double, flush: Double, phases: [String: Double], resize: [String: Double])] = []
        let view = controller.pane.transcript
        // All six orders, with ABBA order for display and preSize.
        let orders: [ReplayTrace.Strategy] = [
            .display, .preSize, .preSizeCap, .preSizeCap, .preSize, .display,
            .display, .preSizeCap, .preSize, .preSize, .preSizeCap, .display,
            .preSizeCap, .display, .preSize, .preSize, .display, .preSizeCap,
        ]
        var comparisons = [[String: Any]]()
        var expectedFrame: NSRect?
        for index in 0..<(20 + 4 * orders.count) {
            let comparing = index >= 20
            controller.perform(.newChat)
            guard let session = controller.session,
                  let job = session.send(Question("Fixture"), via: fixture) else { throw Failure("Send failed") }
            let inBackground = comparing || index.isMultiple(of: 2)
            if inBackground { controller.hide(restore: false) }
            let initial = view.displayedText
            let start = now()
            await job.value
            if !inBackground { flush(controller.panel) }
            let elapsed = ms(start)
            guard !session.busy, session.phase == .ready, session.lastAnswer == fixture.source else {
                throw Failure("Incomplete local reply")
            }
            if inBackground {
                guard !controller.visible, view.displayedText == initial else { throw Failure("Hidden UI changed") }
                let trace = ReplayTrace(comparing ? orders[(index - 20) % orders.count] : .display)
                let sample = try await $replay.withValue(trace) { try await invoke(controller) }
                guard controller.session === session else { throw Failure("Replay session changed") }
                try verify(controller, fixture: fixture)
                let frame = controller.panel.frame
                let phases = try trace.durations()
                let resize = try trace.resizeDurations(presented: frame)
                if comparing {
                    if let expectedFrame, expectedFrame != frame { throw Failure("Presented frame changed") }
                    expectedFrame = frame
                    comparisons.append([
                        "strategy": trace.strategy.rawValue, "invokeToKeyEditorMs": sample.key,
                        "invokeToFlushMs": sample.flush, "phaseMs": phases, "resizeMs": resize,
                    ])
                } else {
                    hidden.append(elapsed)
                    reopen.append((sample.key, sample.flush, phases, resize))
                }
            } else {
                visible.append(elapsed)
            }
            // Keep the 140 ms panel expansion from overlapping the next trial.
            try await Task.sleep(for: .milliseconds(180))
            flush(controller.panel)
            try verify(controller, fixture: fixture)
            guard controller.session === session, editorReady(controller) else {
                throw Failure("Replay lost the session or composer after settling")
            }
            if comparing, controller.panel.frame != expectedFrame { throw Failure("Settled frame changed") }
        }
        return [
            "visibleDeltasThroughFlushMs": summary(visible), "hiddenDeltasThroughCompletionMs": summary(hidden),
            "replayInvokeToKeyEditorMs": summary(reopen.map(\.key)),
            "replayInvokeToFlushMs": summary(reopen.map(\.flush)), "unchangedWhileHidden": true,
            "replayPhaseOrder": ReplayTrace.Phase.allCases.map(\.rawValue),
            "resizeComparison": comparisons,
            "replaySamples": reopen.map {
                ["invokeToKeyEditorMs": $0.key, "invokeToFlushMs": $0.flush,
                 "phaseMs": $0.phases, "resizeMs": $0.resize] as [String: Any]
            },
            "replayMethod": "Ordered wall intervals partition invoke through CA flush. "
                + "Early sizing is in prepareAnswer. AppKit may lay out or draw during any call. "
                + "Code and end marker checked after submission and again after settling.",
        ]
    }

    private static func suffixTrials(_ controller: PanelController, fixture: Fixture) async throws -> [String: Any] {
        struct GatedReply: AnswerProvider {
            let prefix, suffix: ArraySlice<String>
            let hide: @MainActor @Sendable () async throws -> Void
            func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
                for chunk in prefix { await emit(.delta(chunk)) }
                try await hide()
                for chunk in suffix { await emit(.delta(chunk)) }
            }
            func interrupt(_ id: UUID) async {}
            func forget(threadID: String) async {}
        }

        let first = fixture.chunks.prefix(380), last = fixture.chunks.dropFirst(first.count)
        let prefix = first.joined(), suffix = last.joined()
        guard last.count == 11, let header = prefix.range(of: "swift\n") else { throw Failure("Invalid replay split") }
        let code = String(prefix[header.upperBound...])
        let view = controller.pane.transcript
        var keys = [Double](), submissions = [Double]()
        for _ in 0..<21 {
            controller.perform(.newChat)
            guard let session = controller.session else { throw Failure("Missing replay session") }
            var visible = ""
            let reply = GatedReply(prefix: first, suffix: last) {
                try await Task.sleep(for: .milliseconds(180))
                flush(controller.panel)
                visible = view.displayedText
                let start = (visible as NSString).range(of: "swift").location
                guard controller.visible, session.lastAnswer == prefix, start != NSNotFound,
                      view.code(at: start) == code else { throw Failure("Incomplete visible prefix") }
                controller.hide(restore: false)
            }
            guard let job = session.send(Question("Fixture"), via: reply) else { throw Failure("Send failed") }
            await job.value
            guard !controller.visible, view.displayedText == visible, !session.busy, session.phase == .ready,
                  session.lastAnswer == fixture.source else { throw Failure("Invalid hidden continuation") }
            let sample = try await invoke(controller)
            guard controller.session === session else { throw Failure("Replay session changed") }
            try verify(controller, fixture: fixture)
            keys.append(sample.key)
            submissions.append(sample.flush)
        }
        return [
            "prefixChunks": first.count, "prefixCharacters": prefix.count, "prefixUTF8Bytes": prefix.utf8.count,
            "suffixChunks": last.count, "suffixCharacters": suffix.count, "suffixUTF8Bytes": suffix.utf8.count,
            "invokeToKeyEditorMs": summary(keys), "invokeToFlushMs": summary(submissions),
            "unchangedWhileHidden": true, "codeRoundTrip": true, "endMarkerVisible": true,
        ]
    }

    // Isolate each actual insert and layout from the timer that coalesces live replies.
    private static func appendTrial(_ controller: PanelController, fixture: Fixture) async throws -> [String: Any] {
        let view = controller.pane.transcript
        view.reset()
        view.beginTurn(question: "Fixture")
        controller.resize()
        flush(controller.panel)
        var inserts = [Double](), submissions = [Double]()
        var layout = [Double](), drawing = [Double](), commits = [Double]()
        for (index, chunk) in fixture.chunks.enumerated() {
            autoreleasepool {
                let start = now()
                view.append(chunk)
                if index == fixture.chunks.count - 1 { view.finish() }
                let inserted = ms(start)
                controller.resize()
                controller.panel.contentView?.layoutSubtreeIfNeeded()
                let laidOut = ms(start)
                controller.panel.displayIfNeeded()
                let drawn = ms(start)
                CATransaction.flush()
                let submitted = ms(start)
                inserts.append(inserted)
                layout.append(laidOut - inserted)
                drawing.append(drawn - laidOut)
                commits.append(submitted - drawn)
                submissions.append(submitted)
            }
            await Task.yield()
        }
        try verify(controller, fixture: fixture)
        return [
            "appendMs": summary(inserts), "appendResizeFlushMs": summary(submissions),
            "resizeAndLayoutMs": summary(layout), "displayMs": summary(drawing), "commitMs": summary(commits),
            "chunkCharactersMax": 256, "codeRoundTrip": true, "endMarkerVisible": true,
        ]
    }

    private static func document(_ view: TranscriptView) throws -> (NSScrollView, NSTextView) {
        guard let scroll = view.subviews.compactMap({ $0 as? NSScrollView }).first,
              let text = scroll.documentView as? NSTextView, text.textLayoutManager != nil,
              !text.isHiddenOrHasHiddenAncestor, !text.visibleRect.isEmpty else {
            throw Failure("Expected a visible TextKit 2 document")
        }
        return (scroll, text)
    }

    private static func verify(_ controller: PanelController, fixture: Fixture) throws {
        let view = controller.pane.transcript
        let (_, text) = try document(view)
        let string = view.displayedText as NSString
        let header = string.range(of: "swift")
        let end = string.range(of: "終端")
        guard header.location != NSNotFound, view.code(at: header.location) == fixture.code,
              end.location != NSNotFound, end.location > header.location else {
            throw Failure("Truncated or corrupted Markdown")
        }
        let viewport = controller.panel.convertToScreen(text.convert(text.visibleRect, to: nil))
        let marker = text.firstRect(forCharacterRange: end, actualRange: nil)
        guard !marker.isEmpty, viewport.insetBy(dx: -1, dy: -1).contains(marker) else {
            throw Failure("Last line clipped. Marker \(marker) viewport \(viewport)")
        }
    }

    private static func scrollTrial(_ controller: PanelController, fixture: Fixture) async throws -> [String: Any] {
        let view = controller.pane.transcript
        let (scroll, _) = try document(view)
        let clip = scroll.contentView
        var costs = [Double](), move = [Double](), display = [Double](), commit = [Double]()
        for step in 0...120 {
            let y = CGFloat(min(step, 120 - step)) * 48
            let start = now()
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            controller.panel.contentView?.layoutSubtreeIfNeeded()
            let moved = ms(start)
            controller.panel.displayIfNeeded()
            let drawn = ms(start)
            CATransaction.flush()
            let elapsed = ms(start)
            guard abs(scroll.documentVisibleRect.minY - y) < 2 else { throw Failure("Scroll did not move to \(y)") }
            if step > 0 {
                costs.append(elapsed)
                move.append(moved)
                display.append(drawn - moved)
                commit.append(elapsed - drawn)
            }
            await Task.yield()
        }
        let start = now()
        view.scrollToEnd()
        flush(controller.panel)
        let jump = ms(start)
        try verify(controller, fixture: fixture)
        return [
            "programmatic48ptToFlushMs": summary(costs), "jumpToEndMs": jump,
            "moveAndLayoutMs": summary(move), "displayMs": summary(display), "commitMs": summary(commit),
        ]
    }
}
#endif
