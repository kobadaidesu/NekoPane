import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
import NekoCore

@Test func sheetKeepsTheDocumentedRowOrderAndSize() throws {
    let grid = try #require(PetSheetLayout(width: 768, height: 1_008))
    #expect(grid.columns == 3)
    #expect(grid.rect(for: .idle, column: 0) == CGRect(x: 0, y: 0, width: 256, height: 144))
    #expect(grid.rect(for: .sleeping, column: 1)?.minY == 144)
    #expect(grid.rect(for: .listening, column: 1)?.minY == 288)
    #expect(grid.rect(for: .thinking, column: 1)?.minY == 432)
    #expect(grid.rect(for: .responding, column: 1)?.minY == 576)
    #expect(grid.rect(for: .completed, column: 1)?.minY == 720)
    #expect(grid.rect(for: .error, column: 2) == CGRect(x: 512, y: 864, width: 256, height: 144))
    #expect(grid.rect(for: .error, column: -1) == nil)
    #expect(grid.rect(for: .error, column: 3) == nil)
}

@Test func sheetAcceptsAStillOrUpToEightFrames() {
    #expect(PetSheetLayout(width: 64, height: 252)?.columns == 1)
    #expect(PetSheetLayout(width: 512, height: 252)?.columns == 8)
    #expect(PetSheetLayout(width: 512, height: 2_016)?.columns == 1)
}

@Test func sheetRejectsBadDimensionsBeforeDecodingPixels() {
    for (width, height) in [
        (0, 0), (-1, -1), (Int.max, Int.max), (Int.max, 252), (64, Int.max),
        (63, 252), (128, 503), (129, 504), (48, 189), (576, 252),
        (528, 2_079), (4_096, 2_016), (128, 511)
    ] {
        #expect(PetSheetLayout(width: width, height: height) == nil)
    }
}
