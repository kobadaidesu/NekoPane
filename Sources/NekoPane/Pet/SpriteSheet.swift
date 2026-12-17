import CoreGraphics
import Foundation
import ImageIO
import NekoCore
import UniformTypeIdentifiers

struct SpriteSheet: Sendable {
    let image: CGImage
    let layout: PetSheetLayout

    enum Failure: LocalizedError {
        case invalidPNG, invalidGrid

        var errorDescription: String? {
            switch self {
            case .invalidPNG:
                localized("Choose a local, single-image PNG file up to 8 MiB.",
                          "この Mac に保存した 8 MiB 以下の静止画 PNG を選んでください。")
            case .invalidGrid:
                localized("Use 7 rows and 1 to 8 columns of 16:9 frames, 64 to 512 pixels wide. Limit the sheet to 4,194,304 pixels.",
                          "幅 64〜512 ピクセルの 16:9 のコマを 7 行・1〜8 列に並べ、全体を 4,194,304 画素以下にしてください。")
            }
        }
    }

    init(url: URL, persistingTo destination: URL? = nil) throws {
        let limit = 8 * 1_024 * 1_024
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else { throw Failure.invalidPNG }
        let file = try url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .volumeIsLocalKey, .fileSizeKey
        ])
        guard file.volumeIsLocal == true, file.isRegularFile == true, file.isSymbolicLink == false,
              let bytes = file.fileSize,
              (1...limit).contains(bytes) else { throw Failure.invalidPNG }

        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        guard let data = try stream.read(upToCount: limit + 1), data.count == bytes,
              data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else { throw Failure.invalidPNG }
        guard let layout = PetSheetLayout(width: width, height: height) else { throw Failure.invalidGrid }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == width, image.height == height else { throw Failure.invalidPNG }
        if let destination { try data.write(to: destination, options: .withoutOverwriting) }
        self.image = image
        self.layout = layout
    }

    func frames(for state: PetState) -> [CGImage] {
        (0..<layout.columns).compactMap { column in
            guard let rect = layout.rect(for: state, column: column) else { return nil }
            return image.cropping(to: rect)
        }
    }
}
