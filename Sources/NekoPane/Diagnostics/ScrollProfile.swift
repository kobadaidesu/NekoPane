#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin

@MainActor
final class ScrollProfile {
    static var active: ScrollProfile?
    var backgrounds = true
    var fragments = 0
    private var background = [Double]()
    private var glyphs = [Double]()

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
