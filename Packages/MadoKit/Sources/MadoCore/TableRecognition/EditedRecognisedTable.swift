/// A recognised table with the user's cell edits laid over it (#875, spec #866 story 42). The recognised cells are
/// kept as they came; `table` is what every copy format reads.
public struct EditedRecognisedTable: Equatable, Sendable {
    public let original: RecognisedTable

    // Stub for #875 WI-1: signatures only, no behaviour.
    public init(_ original: RecognisedTable) { self.original = original }

    public var table: RecognisedTable { original }
    public var canUndo: Bool { false }
    public var changedCellCount: Int { 0 }
    public func isChanged(row: Int, column: Int) -> Bool { false }

    @discardableResult public mutating func setCell(row: Int, column: Int, to text: String) -> Bool { false }

    @discardableResult public mutating func replaceCells(with rows: [[String]]) -> Bool { false }

    @discardableResult public mutating func undo() -> Bool { false }
}
