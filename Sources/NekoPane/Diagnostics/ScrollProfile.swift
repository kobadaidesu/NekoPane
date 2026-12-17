#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin

@MainActor
final class ScrollProfile {
    enum Variant: String { case sampled, full, noBackdrop, singleStyle }
    static var active: ScrollProfile?
    let backgrounds: Bool
    var fragments = 0
    private var background = [Double]()
    private var glyphs = [Double]()

    init(_ variant: Variant) {
        backgrounds = variant == .sampled || variant == .full
    }

    func reset() {
        fragments = 0
        background.removeAll(keepingCapacity: true)
        glyphs.removeAll(keepingCapacity: true)
    }

    func measure(_ draw: () -> Void, _ content: () -> Void) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if backgrounds { draw() }
        let middle = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        content()
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        background.append(Double(middle - start) / 1e6)
        glyphs.append(Double(end - middle) / 1e6)
    }

    func report() -> [String: Any] {
        var values: [String: Any] = ["fragments": fragments, "draws": glyphs.count]
        if !glyphs.isEmpty {
            values["backgroundCPUms"] = PanelPerformance.summary(background)
            values["glyphCPUms"] = PanelPerformance.summary(glyphs)
        }
        return values
    }
}
#endif
