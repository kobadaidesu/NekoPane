import AppKit
import Darwin
import NekoCore
import QuartzCore

@MainActor
final class PetView: NSView {
    private var state: PetState?
    private var animate = false
    private var spriteSheet: SpriteSheet?
    private var importID = UUID()
    private var artwork: (pose: PetState, size: CGSize, layers: [CGImage?])?
    var hasCustomSheet: Bool { spriteSheet != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(motionPreferenceChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ state: PetState, animated: Bool = true) {
        guard self.state != state || animate != animated else { return }
        self.state = state
        animate = animated
        render()
    }

    func stop() {
        state = nil
        removeArtwork()
    }

    func unload() {
        importID = UUID()
        stop()
        spriteSheet = nil
        artwork = nil
    }

    func setSpriteSheet(_ url: URL?, persistingTo destination: URL? = nil) async throws {
        let currentID = UUID()
        importID = currentID
        try Task.checkCancellation()
        let staging = url == nil ? nil : destination?.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        var committed = false
        defer {
            if let staging, !committed { try? FileManager.default.removeItem(at: staging) }
        }
        var sheet: SpriteSheet?
        if let url {
            sheet = try await Task.detached(priority: .userInitiated) {
                try SpriteSheet(url: url, persistingTo: staging)
            }.value
        }
        try Task.checkCancellation()
        guard importID == currentID else { throw CancellationError() }
        if let staging, let destination {
            // Only the current import may atomically replace the last known-good sheet.
            guard rename(staging.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            committed = true
        }
        spriteSheet = sheet
        artwork = nil
        render()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { render() }
    }

    @objc private func motionPreferenceChanged(_ notification: Notification) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.sublayers?.forEach { $0.removeAllAnimations() }
        }
    }

    private func removeArtwork() {
        for part in layer?.sublayers ?? [] {
            part.removeAllAnimations()
            part.removeFromSuperlayer()
        }
    }

    private func render() {
        guard let state, let layer, !bounds.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        removeArtwork()
        let motion = animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let frames = spriteSheet?.frames(for: state), let first = frames.first {
            let sprite = CALayer()
            sprite.frame = bounds
            sprite.contents = first
            sprite.contentsGravity = .resizeAspect
            layer.addSublayer(sprite)
            if motion, frames.count > 1 {
                let cycle = CAKeyframeAnimation(keyPath: "contents")
                cycle.values = frames + [first]
                cycle.calculationMode = .discrete
                cycle.duration = Double(frames.count) / 8
                sprite.add(cycle, forKey: "pose")
            }
            return
        }

        let scale = window?.backingScaleFactor ?? 2
        let pixels = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if artwork?.pose != state || artwork?.size != pixels {
            let layers = Calico.Piece.allCases.map { piece in
                Self.bitmap(pixels: pixels, canvas: CGSize(width: 128, height: 72)) { context in
                    Calico(context: context, state: state).draw(piece)
                }
            }
            artwork = (state, pixels, layers)
        }
        guard let artwork else { return }
        for (piece, bitmap) in zip(Calico.Piece.allCases, artwork.layers) {
            let part = CALayer()
            part.anchorPoint = CGPoint(x: piece.pivot.x / 128, y: 1 - piece.pivot.y / 72)
            part.frame = bounds
            part.contentsScale = scale
            part.contents = bitmap
            layer.addSublayer(part)
            if motion { addGesture(to: part, piece: piece, state: state) }
        }
    }

    private func addGesture(to part: CALayer, piece: Calico.Piece, state: PetState) {
        func play(_ key: String, _ values: [Double], duration: TimeInterval, delay: TimeInterval = 0) {
            let gesture = CAKeyframeAnimation(keyPath: key)
            gesture.values = values
            gesture.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut),
                                            count: values.count - 1)
            gesture.duration = duration
            gesture.beginTime = part.convertTime(CACurrentMediaTime(), from: nil) + delay
            part.add(gesture, forKey: "pose")
        }

        switch piece {
        case .body:
            play("transform.scale.y", [1, 1.035, 1], duration: state == .sleeping ? 3.8 : 2.6)
        case .tail where state == .thinking || state == .responding:
            play("transform.rotation.z", [0, 0.12, 0], duration: 1.2, delay: state == .thinking ? 0.1 : 0.9)
        case .ears where state == .listening || state == .thinking:
            play("transform.rotation.z", [0, -0.045, 0.04, 0], duration: 0.4)
        case .eyes where state != .sleeping && state != .completed:
            play("transform.scale.y", [1, 0.12, 1], duration: 0.17, delay: 1.5)
        case .paws where state == .completed:
            play("transform.translation.y", [0, 1.5, 0], duration: 0.32, delay: 0.1)
        default:
            break
        }
    }

    static func applicationIcon(size: CGFloat = 1_024) -> NSImage {
        let pixels = CGSize(width: size, height: size)
        let image = bitmap(pixels: pixels, canvas: CGSize(width: 100, height: 100)) { context in
            Calico(context: context, state: .listening).drawIcon()
        }
        guard let image else { return NSImage(size: pixels) }
        return NSImage(cgImage: image, size: pixels)
    }

    private static func bitmap(pixels: CGSize, canvas: CGSize, draw: (CGContext) -> Void) -> CGImage? {
        let width = Int(pixels.width.rounded(.up))
        let height = Int(pixels.height.rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / canvas.width, y: -CGFloat(height) / canvas.height)
        draw(context)
        return context.makeImage()
    }
}
