#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin

@MainActor
final class ScrollProfile {
    enum Variant: String { case sampled, full, noBackdrop, singleStyle }
    static var active: ScrollProfile?
    let backgrounds: Bool
    var walk = false
    var interiors = 0
    var fragments = 0
    private var background = [Double]()

    init(_ variant: Variant) {
        backgrounds = variant == .sampled || variant == .full
    }

    func reset() {
        fragments = 0
        interiors = 0
        background.removeAll(keepingCapacity: true)
    }

    func measure(_ draw: () -> Void) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if backgrounds { draw() }
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        background.append(Double(end - start) / 1e6)
    }

    func report() -> [String: Any] {
        var values: [String: Any] = ["fragments": fragments, "draws": background.count, "interiors": interiors]
        if !background.isEmpty {
            values["backgroundCPUms"] = PanelPerformance.summary(background)
        }
        return values
    }
}
#endif
