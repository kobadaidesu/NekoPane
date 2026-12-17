import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum PetState: Int, CaseIterable, Sendable {
    case idle, sleeping, listening, thinking, responding, completed, error
}

public struct PetSheetLayout: Sendable {
    private let cellWidth: Int
    private let cellHeight: Int
    public let columns: Int

    public init?(width: Int, height: Int) {
        let rows = PetState.allCases.count
        guard (64...4_096).contains(width), (36 * rows...288 * rows).contains(height),
              width * height <= 4_194_304, height.isMultiple(of: rows * 9) else { return nil }
        cellHeight = height / rows
        cellWidth = cellHeight / 9 * 16
        columns = width / cellWidth
        guard (1...8).contains(columns), width.isMultiple(of: cellWidth) else { return nil }
    }

    public func rect(for state: PetState, column: Int) -> CGRect? {
        guard (0..<columns).contains(column) else { return nil }
        return CGRect(x: column * cellWidth, y: state.rawValue * cellHeight,
                      width: cellWidth, height: cellHeight)
    }
}
