#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin
import QuartzCore

@MainActor
final class ScrollProfile {
    enum Variant: String {
        case sampled, full, noBackdrop, singleStyle
        case paintRounded, paintRect, paintCheck
        case paintInterior, paintLayer, paintBacking
    }
    static var active: ScrollProfile?
    let variant: Variant
    var comparing: Bool { [.paintRounded, .paintRect, .paintLayer, .paintInterior, .paintBacking].contains(variant) }
    private(set) var setup: [String: Any]?
    var fragments = 0
    var interiors = 0
    var rectangles = 0
    var rounded = 0
    var edges = [[Double]]()
    var adjacent = 0
    var matching = 0
    var laidOut = 0
    var contiguous = 0
    var layers = 0
    private var tint: CALayer?
    private var layerFills = 0
    private var container: CALayer?
    private var background = [Double]()

    init(_ variant: Variant) {
        self.variant = variant
    }

    func install(on view: NSView) throws {
        if variant == .paintBacking || variant == .paintLayer { view.wantsLayer = true }
        guard variant == .paintLayer else { return }
        guard let root = view.layer else { throw PanelPerformance.Failure("Missing transcript layer") }
        let mask = CALayer()
        mask.masksToBounds = true
        mask.zPosition = -1
        let tile = CALayer()
        tile.cornerRadius = 8
        mask.addSublayer(tile)
        root.insertSublayer(mask, at: 0)
        container = mask
        tint = tile
    }

    func fillLayer(_ rect: CGRect, in bounds: CGRect) {
        container?.frame = bounds
        tint?.frame = rect
        tint?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055).cgColor
        tint?.isHidden = false
        layerFills += 1
        layers += 1
    }

    func checkLayer(in view: NSView) throws {
        guard variant == .paintLayer else { return }
        guard let tile = tint, let mask = container, let root = view.layer,
              mask.superlayer === root, tile.superlayer === mask, !tile.isHidden,
              mask.frame == view.bounds, tile.frame.contains(CGPoint(x: view.bounds.midX, y: view.bounds.midY)),
              tile.frame.minX > 0, tile.frame.maxX < view.bounds.maxX, tile.cornerRadius == 8,
              let color = tile.backgroundColor, color.alpha > 0, color.alpha < 0.1
        else { throw PanelPerformance.Failure("Inactive or mispositioned layer") }
        let width = Int(view.bounds.width)
        let height = Int(view.bounds.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
        else { throw PanelPerformance.Failure("Missing layer bitmap") }
        context.clear(mask.bounds)
        mask.render(in: context)
        let left = height / 2 * width * 4 + 3
        guard bytes[left] == 0, bytes[left + width / 2 * 4] > 0 else {
            throw PanelPerformance.Failure("Unexpected layer pixels")
        }
    }

    func beginScroll() {
        if comparing, setup == nil { setup = report() }
        fragments = 0
        interiors = 0
        rectangles = 0
        rounded = 0
        layers = 0
        edges.removeAll(keepingCapacity: true)
        adjacent = 0
        matching = 0
        laidOut = 0
        contiguous = 0
        background.removeAll(keepingCapacity: true)
    }

    func measure(_ draw: () -> Void) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if variant == .paintLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layerFills = 0
        }
        if variant != .noBackdrop && variant != .singleStyle { draw() }
        if variant == .paintLayer {
            if layerFills == 0 { tint?.isHidden = true }
            CATransaction.commit()
        }
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        background.append(Double(end - start) / 1e6)
    }

    func report() -> [String: Any] {
        var values: [String: Any] = ["fragments": fragments, "draws": background.count]
        if comparing {
            values["interiors"] = interiors
            values["rectangles"] = rectangles
            values["rounded"] = rounded
            values["layers"] = layers
            values["edges"] = edges
            values["adjacent"] = adjacent
            values["matching"] = matching
            values["laidOut"] = laidOut
            values["contiguous"] = contiguous
        }
        if !background.isEmpty {
            values["backgroundCPUms"] = PanelPerformance.summary(background)
        }
        return values
    }
}
#endif
