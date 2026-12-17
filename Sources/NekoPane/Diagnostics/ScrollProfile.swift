#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin

@MainActor
final class ScrollProfile {
    enum Variant: String {
        case sampled, full, noBackdrop, singleStyle
        case fillBoth, fillSetup, fillScroll, fillNeither
    }
    static var active: ScrollProfile?
    private let walk: Bool
    private let scrollFill: Bool?
    private var fill = true
    private var blocks = 0
    private var fills = 0
    private(set) var setup: [String: Any]?
    var comparing: Bool { scrollFill != nil }
    var fragments = 0
    private var background = [Double]()

    init(_ variant: Variant) {
        walk = variant != .noBackdrop && variant != .singleStyle
        switch variant {
        case .fillBoth, .fillSetup, .fillScroll, .fillNeither:
            fill = variant == .fillBoth || variant == .fillSetup
            scrollFill = variant == .fillBoth || variant == .fillScroll
        default:
            scrollFill = nil
        }
    }

    func beginScroll() {
        if let scrollFill, setup == nil {
            setup = report()
            fill = scrollFill
        }
        blocks = 0
        fills = 0
        fragments = 0
        background.removeAll(keepingCapacity: true)
    }

    func shouldFill() -> Bool {
        blocks += 1
        if fill { fills += 1 }
        return fill
    }

    func measure(_ draw: () -> Void) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if walk { draw() }
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        background.append(Double(end - start) / 1e6)
    }

    func report() -> [String: Any] {
        var values: [String: Any] = ["fragments": fragments, "draws": background.count]
        if comparing {
            values["fill"] = fill
            values["blocks"] = blocks
            values["fills"] = fills
        }
        if !background.isEmpty {
            values["backgroundCPUms"] = PanelPerformance.summary(background)
        }
        return values
    }
}
#endif
