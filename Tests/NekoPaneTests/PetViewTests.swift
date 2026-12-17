#if os(macOS)
import AppKit
import ImageIO
import NekoCore
import Testing
import UniformTypeIdentifiers
@testable import NekoPaneKit

@MainActor
struct PetViewTests {
    private func pixels(of pet: PetView) throws -> Data {
        let layer = try #require(pet.layer)
        let context = try bitmap(width: Int(pet.bounds.width), height: Int(pet.bounds.height))
        layer.render(in: context)
        let bytes = try #require(context.data)
        return Data(bytes: bytes, count: context.height * context.bytesPerRow)
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    @Test func allSevenPosesRemainDistinctWithoutMotion() throws {
        _ = NSApplication.shared
        let pet = PetView(frame: NSRect(x: 0, y: 0, width: 128, height: 72))
        var poses = Set<Data>()
        for state in PetState.allCases {
            pet.display(state, animated: false)
            let pixels = try pixels(of: pet)
            #expect(pixels.contains(255))
            #expect(pixels[3] == 0)
            poses.insert(pixels)
        }
        #expect(poses.count == 7)
        pet.display(.thinking)
        pet.stop()
        let hidden = try pixels(of: pet)
        #expect(hidden.allSatisfy { $0 == 0 })
        pet.setFrameSize(CGSize(width: 96, height: 54))
        pet.display(.idle, animated: false)
        let small = try pixels(of: pet)
        #expect(small.contains(255))
    }

    @Test func importedRowsAreTopToBottomAndInvalidImportsKeepTheCurrentPet() async throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let pet = PetView(frame: NSRect(x: 0, y: 0, width: 64, height: 36))
        let source = try bitmap(width: 64, height: 252)
        source.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        source.fill(CGRect(x: 0, y: 216, width: 64, height: 36))
        source.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        source.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let image = try #require(source.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))

        let saved = url.deletingPathExtension().appendingPathExtension("copy.png")
        defer { try? FileManager.default.removeItem(at: saved) }
        try await pet.setSpriteSheet(url, persistingTo: saved)
        let original = try Data(contentsOf: url)
        #expect(try Data(contentsOf: saved) == original)
        pet.display(.idle, animated: false)
        let firstRow = try pixels(of: pet)
        #expect(firstRow[0] > firstRow[2])
        pet.display(.error, animated: false)
        let lastRow = try pixels(of: pet)
        #expect(lastRow[2] > lastRow[0])

        source.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        source.fill(CGRect(x: 0, y: 0, width: 64, height: 252))
        let replacement = try #require(source.makeImage())
        let next = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(next, replacement, nil)
        try #require(CGImageDestinationFinalize(next))
        let replacementBytes = try Data(contentsOf: url)
        try #require(replacementBytes != original)
        let cancelled = Task { @MainActor in
            try await pet.setSpriteSheet(url, persistingTo: saved)
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try Data(contentsOf: saved) == original)
        try Data("not an image".utf8).write(to: url, options: .atomic)
        do {
            try await pet.setSpriteSheet(url, persistingTo: saved)
            Issue.record("Accepted a text file as a sprite sheet")
        } catch SpriteSheet.Failure.invalidPNG {
            let afterFailure = try pixels(of: pet)
            #expect(afterFailure == lastRow)
        }
        #expect(try Data(contentsOf: saved) == original)
        pet.unload()
        #expect(!pet.hasCustomSheet)
        try await pet.setSpriteSheet(nil)
        pet.display(.error, animated: false)
        let restored = try pixels(of: pet)
        #expect(restored[3] == 0)
        #expect(restored.contains(255))
    }

    @Test func iconHasTransparentMargins() throws {
        let icon = PetView.applicationIcon(size: 128)
        let image = try #require(icon.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(image.width == 128)
        #expect(image.height == 128)
        let context = try bitmap(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data)
        let bytes = Data(bytes: data, count: context.height * context.bytesPerRow)
        #expect(bytes[3] == 0)
        #expect(bytes[64 * context.bytesPerRow + 64 * 4 + 3] == 255)
    }
}
#endif
