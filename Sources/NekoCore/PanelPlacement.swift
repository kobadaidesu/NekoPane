import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public struct PanelPlacement: Sendable {
    public let area: CGRect
    public let top: CGFloat
    public let width: CGFloat
    public let leading: CGFloat
    private let availableHeight: CGFloat

    public init(screen: CGRect, width: CGFloat, prior: CGRect?, petHeight: CGFloat) {
        let area = screen.insetBy(dx: 12, dy: 12)
        self.area = area
        availableHeight = max(0, area.height - petHeight)
        self.width = min(width, area.width)
        let preferred = prior?.minX ?? (area.midX - self.width / 2)
        leading = min(max(area.minX, preferred), area.maxX - self.width).rounded()
        let ceiling = area.maxY - petHeight
        let preferredTop = prior?.maxY ?? (area.maxY - min(205, area.height * 0.22))
        top = min(ceiling, max(area.minY + 70, preferredTop)).rounded()
    }

    public var heightLimit: CGFloat {
        min(availableHeight, 820, max(320, top - area.minY))
    }

    public func rect(height: CGFloat) -> CGRect {
        let h = min(availableHeight, height.rounded(.up))
        return CGRect(x: leading, y: max(area.minY, top - h), width: width, height: h)
    }
}
