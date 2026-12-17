#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin

@MainActor
final class ScrollProfile {
    enum Variant: String {
        case sampled, full, noBackdrop, singleStyle
        case paintRounded, paintRect, paintCheck
    }
    static var active: ScrollProfile?
    let variant: Variant
    var comparing: Bool { variant == .paintRounded || variant == .paintRect }
    private(set) var setup: [String: Any]?
    var fragments = 0
    var interiors = 0
    var rectangles = 0
    var rounded = 0
    var extensions = 0
    private var background = [Double]()

    init(_ variant: Variant) {
        self.variant = variant
    }

    func beginScroll() {
        if comparing, setup == nil { setup = report() }
        fragments = 0
        interiors = 0
        rectangles = 0
        rounded = 0
        extensions = 0
        background.removeAll(keepingCapacity: true)
    }

    func measure(_ draw: () -> Void) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if variant != .noBackdrop && variant != .singleStyle { draw() }
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        background.append(Double(end - start) / 1e6)
    }

    func report() -> [String: Any] {
        var values: [String: Any] = ["fragments": fragments, "draws": background.count]
        if comparing {
            values["interiors"] = interiors
            values["rectangles"] = rectangles
            values["rounded"] = rounded
            values["extensions"] = extensions
        }
        if !background.isEmpty {
            values["backgroundCPUms"] = PanelPerformance.summary(background)
        }
        return values
    }
}
#endif
