import AppKit

@MainActor
enum IconSet {
    static func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let icon = PetView.applicationIcon(size: CGFloat(points * scale))
                guard let bitmap = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let data = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                let suffix = scale == 2 ? "@2x" : ""
                let url = folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
                try data.write(to: url, options: .withoutOverwriting)
            }
        }
    }
}
