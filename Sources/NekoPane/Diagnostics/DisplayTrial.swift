#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin
import NekoCore
import QuartzCore

extension PanelPerformance {
    static func pacedTrials(
        _ controller: PanelController, scroll: NSScrollView, screen: NSScreen
    ) async throws -> [String: Any] {
        let movement = try await pacedScroll(scroll, screen: screen)
        controller.perform(.newChat)
        let reply = try await pacedReply(controller, scroll: scroll, screen: screen)
        controller.perform(.newChat)
        controller.hide(restore: false)
        let opening = try await pacedInvokes(controller, screen: screen)
        var comparisons = [[String: Any]]()
        if ProcessInfo.processInfo.environment["NEKOPANE_COMPARE_STREAM"] == "1" {
            guard let current = controller.session else { throw Failure("Lost the pacing session") }
            controller.open(current, screen: screen)
            defer {
                controller.probeSchedule = .deadline
                controller.hide(restore: false)
            }
            let orders: [[PanelController.ProbeSchedule]] = [
                [.relative, .deadline, .twoFrames], [.twoFrames, .deadline, .relative],
                [.deadline, .twoFrames, .relative], [.relative, .twoFrames, .deadline],
                [.twoFrames, .relative, .deadline], [.deadline, .relative, .twoFrames],
            ]
            for (index, order) in orders.enumerated() {
                for schedule in order {
                    controller.perform(.newChat)
                    controller.probeSchedule = schedule
                    var trial = try await pacedReply(controller, scroll: scroll, screen: screen)
                    trial["strategy"] = schedule.rawValue
                    trial["round"] = index
                    comparisons.append(trial)
                }
            }
        }
        return [
            "comparison": comparisons,
            "screenMaximumHz": screen.maximumFramesPerSecond, "scroll": movement, "warm": opening, "stream": reply,
            "method": "CADisplayLink on the main run loop. No forced drawing or CA flush. "
                + "Targets predict display opportunities. Window updates are independent notifications. "
                + "Skipped slots estimate gaps at the prior scheduled rate and can include rate changes. "
                + "No scanout measurement."
        ]
    }

    static func pacedScroll(_ scroll: NSScrollView, screen: NSScreen) async throws -> [String: Any] {
        let clip = scroll.contentView
        let origin: CGFloat = 4800
        clip.scroll(to: NSPoint(x: 0, y: origin))
        scroll.reflectScrolledClipView(clip)
        var warmup = 6
        var previous: (start: Double, target: Double, period: Double, cpu: UInt64)?
        var gaps = [Double](), intervalCPU = [Double](), periods = [Double]()
        var work = [Double](), workCPU = [Double]()
        var skipped = 0, lateStart = 0, lateFinish = 0
        var position = origin
        try await FrameDriver().run(on: screen) { link in
            if warmup > 0 { warmup -= 1; return false }
            if previous == nil { ScrollProfile.active?.reset() }
            let start = CACurrentMediaTime()
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let period = link.targetTimestamp - link.timestamp
            guard period > 0, scroll.window?.screen === screen, scroll.window?.isVisible == true,
                  abs(scroll.documentVisibleRect.minY - position) < 2 else {
                throw Failure("Paced scroll lost its display or expected position at \(position)")
            }
            if let prior = previous {
                gaps.append((start - prior.start) * 1000)
                intervalCPU.append(Double(cpu - prior.cpu) / 1e6)
                skipped += max(0, Int(((link.timestamp - prior.target) / prior.period).rounded()))
            }
            if work.count == 120 { return true }
            previous = (start, link.targetTimestamp, period, cpu)
            periods.append(period * 1000)
            position += work.count < 60 ? 48 : -48
            let before = CACurrentMediaTime()
            let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            clip.scroll(to: NSPoint(x: 0, y: position))
            scroll.reflectScrolledClipView(clip)
            scroll.window?.contentView?.layoutSubtreeIfNeeded()
            let spent = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart
            let prepared = CACurrentMediaTime()
            work.append((prepared - before) * 1000)
            workCPU.append(Double(spent) / 1e6)
            if start >= link.targetTimestamp { lateStart += 1 }
            if prepared >= link.targetTimestamp { lateFinish += 1 }
            return false
        }
        return [
            "startPt": Double(origin), "stepPt": 48, "steps": work.count,
            "callbackHz": 1000 * Double(gaps.count) / gaps.reduce(0, +),
            "scheduledPeriodMs": summary(periods), "callbackIntervalMs": summary(gaps),
            "mainThreadCPUPerIntervalMs": summary(intervalCPU), "scrollAndLayoutCPUms": summary(workCPU),
            "scrollAndLayoutWallMs": summary(work), "estimatedSkippedSlots": skipped,
            "startedPastTarget": lateStart, "preparedPastTarget": lateFinish,
        ]
    }

    private struct Stream: AnswerProvider {
        let chunks: AsyncStream<String>

        func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
            guard request.temporary else { throw Failure("Expected a disposable stream") }
            for await chunk in chunks { await emit(.delta(chunk)) }
        }

        func interrupt(_ id: UUID) async {}
        func forget(threadID: String) async {}
    }

    private static func pacedReply(
        _ controller: PanelController, scroll: NSScrollView, screen: NSScreen
    ) async throws -> [String: Any] {
        let rows = (1000..<1240).map { "行 \($0) 返答の確認 🐈\n" }
        let units = rows[0].utf16.count
        let (queue, writer) = AsyncStream<String>.makeStream()
        defer { writer.finish() }
        guard let session = controller.session, session.exchanges.isEmpty,
              let text = scroll.documentView as? NSTextView, let storage = text.textStorage,
              let job = session.send(Question("Stream"), via: Stream(chunks: queue))
        else { throw Failure("Could not start a display-paced reply") }
        let question = text.string
        guard question == "Stream\n", rows.allSatisfy({ $0.utf16.count == units }) else {
            throw Failure("Unexpected initial transcript or row width")
        }
        var sent = [Double](), observed = [Double](), cpu = [Double](), gaps = [Double]()
        var priorCPU: UInt64?
        var peakPending = 0
        var warmed = 0
        try await FrameDriver().run(on: screen) { _ in
            guard controller.session === session, controller.panel.isVisible, controller.panel.screen === screen else {
                throw Failure("Lost the streaming panel")
            }
            if warmed < 6 { warmed += 1; return false }
            let now = CACurrentMediaTime()
            let current = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            if let priorCPU, let last = sent.last {
                cpu.append(Double(current - priorCPU) / 1e6)
                gaps.append((now - last) * 1000)
            }
            let length = storage.length - question.utf16.count
            let received = length / units
            guard length.isMultiple(of: units), received >= observed.count, received <= sent.count else {
                throw Failure("Incomplete or duplicated row in the transcript")
            }
            for index in observed.count..<received { observed.append((now - sent[index]) * 1000) }
            if sent.count == rows.count {
                priorCPU = nil
                if session.busy { return false }
                guard observed.count == rows.count else { throw Failure("Panel dropped final rows") }
                return true
            }
            priorCPU = current
            writer.yield(rows[sent.count])
            sent.append(now)
            peakPending = max(peakPending, sent.count - observed.count)
            if sent.count == rows.count { writer.finish() }
            return false
        }
        await job.value
        let answer = rows.joined()
        guard cpu.count == rows.count, session.phase == .ready, session.exchanges.last?.outcome == .complete,
              session.lastAnswer == answer,
              text.string == question + answer else { throw Failure("Display-paced answer did not round-trip") }
        let last = (text.string as NSString).range(of: "1239", options: .backwards)
        let frame = text.firstRect(forCharacterRange: last, actualRange: nil)
        let viewport = controller.panel.convertToScreen(text.convert(text.visibleRect, to: nil))
        guard !frame.isEmpty, viewport.insetBy(dx: -1, dy: -1).contains(frame) else {
            throw Failure("Streaming failed to follow the last line")
        }
        return [
            "totalCPUms": cpu.reduce(0, +), "chunks": rows.count, "answerCharacters": answer.count, "peakQueuedRows": peakPending,
            "firstRowObservedMs": observed[0], "enqueueToStorageObservationMs": summary(observed),
            "mainThreadCPUPerIntervalMs": summary(cpu), "callbackIntervalMs": summary(gaps),
            "method": "One fixed-width row per callback through ChatSession and the UI buffer. "
                + "Storage is inspected at subsequent callbacks. Timing includes the observation interval. "
                + "No CLI, disk history, network or inference. Last line in view verified separately."
        ]
    }

    private enum Phase { case invoke, waiting(Double), holding(start: Double, target: Double) }

    private static func pacedInvokes(_ controller: PanelController, screen: NSScreen) async throws -> [String: Any] {
        guard let session = controller.session, session.exchanges.isEmpty else {
            throw Failure("Expected an empty chat for warm invocations")
        }
        let panel = controller.panel
        let editor = controller.pane.composer.editor
        let driver = FrameDriver()
        NotificationCenter.default.addObserver(
            driver, selector: #selector(FrameDriver.updated), name: NSWindow.didUpdateNotification, object: panel)
        defer { NotificationCenter.default.removeObserver(driver) }
        var phase = Phase.invoke
        var updates = [Double](), callbacks = [Double](), targets = [Double]()
        try await driver.run(on: screen) { link in
            let now = CACurrentMediaTime()
            switch phase {
            case .invoke:
                driver.firstUpdate = nil
                phase = .waiting(now)
                controller.invoke()
            case .waiting(let start):
                guard now - start < 3 else { throw Failure("No visible key editor at a display opportunity") }
                guard panel.screen === screen, panel.isVisible, panel.isKeyWindow, panel.firstResponder === editor,
                      editor.isEditable, !editor.isHiddenOrHasHiddenAncestor, !editor.visibleRect.isEmpty,
                      link.targetTimestamp > now else { return false }
                callbacks.append((now - start) * 1000)
                targets.append((link.targetTimestamp - start) * 1000)
                phase = .holding(start: start, target: link.targetTimestamp)
            case .holding(let start, let target):
                guard now >= target else { return false }
                guard controller.session === session, panel.isVisible, panel.isKeyWindow else {
                    throw Failure("Panel lost its warm chat or focus before the target")
                }
                if let update = driver.firstUpdate { updates.append((update - start) * 1000) }
                controller.hide(restore: false)
                phase = .invoke
                return targets.count == 30
            }
            return false
        }
        var report: [String: Any] = [
            "trigger": "invoke() in a display-link callback on a warm empty temporary chat",
            "invokeToReadyCallbackMs": summary(callbacks), "invokeToReadyTargetMs": summary(targets),
            "withoutWindowUpdate": targets.count - updates.count,
        ]
        if !updates.isEmpty { report["invokeToFirstWindowDidUpdateMs"] = summary(updates) }
        return report
    }
}

@MainActor
private final class FrameDriver: NSObject {
    private var completion: CheckedContinuation<Void, Error>?
    private var frame: ((CADisplayLink) throws -> Bool)?
    var firstUpdate: Double?

    @objc func updated(_ notification: Notification) {
        if firstUpdate == nil, (notification.object as? NSWindow)?.isVisible == true {
            firstUpdate = CACurrentMediaTime()
        }
    }

    func run(on screen: NSScreen, step: @escaping (CADisplayLink) throws -> Bool) async throws {
        let link = screen.displayLink(target: self, selector: #selector(tick))
        let hz = Float(screen.maximumFramesPerSecond)
        if hz > 0 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: hz / 2, maximum: hz, preferred: hz)
        }
        frame = step
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            finish(.failure(PanelPerformance.Failure("Display-link trial timed out after 30s")))
        }
        defer {
            timeout.cancel()
            link.invalidate()
            frame = nil
        }
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            link.add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard completion != nil else { return }
        do {
            if try frame?(link) == true { finish(.success(())) }
        } catch { finish(.failure(error)) }
    }

    private func finish(_ result: Result<Void, Error>) {
        completion?.resume(with: result)
        completion = nil
    }
}
#endif
