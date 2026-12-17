import CoreGraphics
import NekoCore

struct Calico {
    enum Piece: CaseIterable {
        case tail, body, ears, face, eyes, paws

        var pivot: CGPoint {
            switch self {
            case .body: CGPoint(x: 80, y: 63)
            case .tail: CGPoint(x: 103, y: 59)
            case .ears: CGPoint(x: 40, y: 31)
            case .face: CGPoint(x: 40, y: 59)
            case .eyes: CGPoint(x: 40, y: 43)
            case .paws: CGPoint(x: 40, y: 64)
            }
        }
    }

    private enum Ink: UInt32 {
        case outline = 0x4D3734, pupil = 0x32272B
        case jade = 0x307572, mint = 0xD9F1E8
        case cream = 0xFFF8E9, white = 0xFFFEFC, warm = 0xF2D8BD
        case ginger = 0xF7AD57, caramel = 0xD47D43
        case charcoal = 0x655962, slate = 0x827880
        case blush = 0xFFB799, rose = 0xE18077, amber = 0xC0804F

        var color: CGColor {
            CGColor(srgbRed: CGFloat(rawValue >> 16) / 255,
                    green: CGFloat((rawValue >> 8) & 255) / 255,
                    blue: CGFloat(rawValue & 255) / 255, alpha: 1)
        }
    }

    private enum Segment {
        case line(CGFloat, CGFloat)
        case curve(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
    }

    let context: CGContext
    let state: PetState

    func draw(_ piece: Piece) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch piece {
        case .body: body()
        case .tail: tail()
        case .ears: ears()
        case .face: face()
        case .eyes: eyes()
        case .paws: paws()
        }
    }

    func drawIcon() {
        path(34, 9, .line(66, 9), .curve(84, 9, 91, 16, 91, 34), .line(91, 66),
             .curve(91, 84, 84, 91, 66, 91), .line(34, 91), .curve(16, 91, 9, 84, 9, 66),
             .line(9, 34), .curve(9, 16, 16, 9, 34, 9), fill: .jade, width: 0)
        path(23, 64, .line(77, 64), .curve(87, 64, 87, 80, 77, 80), .line(43, 80),
             .line(36, 85), .curve(35, 86, 34, 85.5, 34, 84), .line(34, 80),
             .line(23, 80), .curve(13, 80, 13, 64, 23, 64), fill: .mint, width: 0)
        context.saveGState()
        context.translateBy(x: 10, y: 9)
        for part in [Piece.ears, .face, .eyes, .paws] { draw(part) }
        context.restoreGState()
    }

    private func path(_ x: CGFloat, _ y: CGFloat, _ segments: Segment...,
                      fill: Ink? = nil, width: CGFloat = 1.8, details: (() -> Void)? = nil) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: y))
        for segment in segments {
            switch segment {
            case .line(let x, let y): path.addLine(to: CGPoint(x: x, y: y))
            case let .curve(ax, ay, bx, by, x, y):
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: ax, y: ay),
                              control2: CGPoint(x: bx, y: by))
            }
        }
        if let fill {
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(fill.color)
            context.fillPath()
        }
        if let details {
            context.saveGState()
            context.addPath(path)
            context.clip()
            details()
            context.restoreGState()
        }
        if width > 0 {
            context.addPath(path)
            context.setLineWidth(width)
            context.setStrokeColor(Ink.outline.color)
            context.strokePath()
        }
    }

    private func oval(_ color: Ink, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        context.setFillColor(color.color)
        context.fillEllipse(in: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h))
    }

    private func body() {
        path(43, 48, .curve(49, 31, 68, 25, 85, 28), .curve(100, 30, 108, 42, 106, 52),
             .curve(104, 62, 98, 64, 86, 64), .line(48, 64), fill: .cream) {
            path(49, 23, .line(93, 23), .curve(87, 33, 89, 45, 78, 47),
                 .curve(69, 49, 61, 40, 49, 45), fill: .ginger, width: 0)
            path(68, 25, .line(74, 25), .curve(75, 43, 69, 40, 68, 25), fill: .caramel, width: 0)
            path(77, 24, .line(83, 24), .curve(81, 38, 76, 38, 77, 24), fill: .caramel, width: 0)
            oval(.charcoal, 99, 46, 25, 28)
            path(44, 49, .curve(72, 56, 95, 66, 112, 47), .line(110, 69),
                 .line(44, 69), fill: .warm, width: 0)
        }
    }

    private func tail() {
        path(92, 51, .curve(109, 57, 117, 45, 111, 35), .curve(105, 26, 115, 20, 121, 29),
             .curve(133, 47, 118, 66, 95, 64), .line(81, 62), fill: .ginger) {
            path(101, 27, .line(127, 17), .line(128, 31), .curve(124, 36, 119, 38, 110, 38),
                 fill: .cream, width: 0)
            path(111, 41, .curve(118, 41, 122, 38, 127, 36), .line(128, 43),
                 .curve(121, 46, 114, 46, 111, 44), fill: .caramel, width: 0)
            path(105, 49, .curve(112, 50, 120, 55, 119, 58), .line(112, 62),
                 .curve(112, 57, 108, 54, 105, 49), fill: .caramel, width: 0)
        }
    }

    private func ears() {
        let rise: CGFloat = switch state {
        case .listening, .thinking: 3
        case .sleeping, .error: -4
        default: 0
        }
        for right in [false, true] {
            context.saveGState()
            if right {
                context.translateBy(x: 80, y: 0)
                context.scaleBy(x: -1, y: 1)
            }
            path(13, 37, .curve(10, 29, 9, 15 - rise, 13, 11 - rise),
                 .curve(16, 8 - rise, 27, 16 - rise, 33, 23), .line(24, 36),
                 fill: right ? .ginger : .charcoal)
            path(16, 31, .curve(14, 27, 13, 17 - rise, 15, 16 - rise),
                 .curve(17, 15 - rise, 23, 20 - rise, 27, 24), fill: .blush, width: 0)
            context.restoreGState()
        }
    }

    private func face() {
        path(10, 44, .curve(10, 31, 22, 20, 40, 20), .curve(58, 20, 70, 31, 70, 44),
             .curve(70, 57, 57, 63, 40, 63), .curve(23, 63, 10, 57, 10, 44), fill: .cream) {
            path(6, 20, .line(38, 17), .curve(38, 29, 32, 35, 23, 36),
                 .curve(18, 37, 16, 43, 6, 43), fill: .charcoal, width: 0)
            path(11, 31, .line(24, 23), .curve(28, 23, 27, 30, 11, 31), fill: .slate, width: 0)
            path(43, 17, .line(72, 20), .line(73, 45), .curve(63, 45, 65, 37, 56, 36),
                 .curve(46, 35, 44, 29, 43, 17), fill: .ginger, width: 0)
            path(50, 19, .line(56, 21), .curve(57, 34, 51, 32, 50, 19), fill: .caramel, width: 0)
            path(60, 23, .line(66, 28), .curve(65, 35, 60, 32, 60, 23), fill: .caramel, width: 0)
            path(9, 46, .curve(21, 63, 58, 63, 71, 46), .line(73, 66), .line(7, 66),
                 fill: .warm, width: 0)
        }
        oval(.blush, 21, 49, 9, 4.5)
        oval(.blush, 59, 49, 9, 4.5)
        for side in [-1.0, 1.0] as [CGFloat] {
            path(40 + side * 23, 46, .line(40 + side * 35, 44), width: 1.2)
            path(40 + side * 23, 49, .line(40 + side * 33, 51), width: 1.2)
        }
        if state == .thinking {
            path(45, 33, .curve(47, 33, 49, 34, 50, 35), width: 1.4)
        }
        if state == .error {
            path(26, 38, .line(32, 35), width: 1.5)
            path(54, 38, .line(48, 35), width: 1.5)
            path(36, 52, .curve(38, 49, 42, 49, 44, 52), width: 1.4)
        } else {
            path(40, 48, .curve(40, 51, 36, 53, 34.5, 50), width: 1.4)
            path(40, 48, .curve(40, 51, 44, 53, 45.5, 50), width: 1.4)
        }
        path(38, 46, .curve(38.5, 45.5, 41.5, 45.5, 42, 46),
             .curve(43, 47, 41, 48.5, 40, 48.5), .curve(39, 48.5, 37, 47, 38, 46),
             fill: .rose, width: 1)
    }

    private func eyes() {
        for x in [29, 51] as [CGFloat] {
            switch state {
            case .sleeping:
                path(x - 4, 43, .curve(x - 2, 46.5, x + 2, 46.5, x + 4, 43), width: 2)
            case .completed:
                path(x - 4, 44, .curve(x - 2, 39, x + 2, 39, x + 4, 44), width: 2.2)
            default:
                let focus = x + (state == .thinking ? -2 : 0)
                let baseline: CGFloat = state == .thinking ? 41 : state == .responding ? 44 : 43
                let height: CGFloat = state == .listening ? 10 : state == .idle ? 6 : 8
                oval(.pupil, focus, baseline, height * 0.8, height)
                if state == .listening { oval(.amber, focus + 1, baseline + 3, 2.5, 1.5) }
                oval(.white, focus - height * 0.12, baseline - height * 0.24, height * 0.28, height * 0.28)
            }
        }
    }

    private func paws() {
        for x in [24, 56] as [CGFloat] {
            path(x - 9, 63, .curve(x - 9, 54, x + 8, 54, x + 9, 63),
                 .curve(x + 10, 72, x - 9, 72, x - 9, 63), fill: .cream) {
                oval(.warm, x, 70, 20, 7)
            }
            path(x - 3, 66, .line(x - 3, 68), width: 1.2)
            path(x + 2, 66, .line(x + 2, 68), width: 1.2)
        }
    }
}
