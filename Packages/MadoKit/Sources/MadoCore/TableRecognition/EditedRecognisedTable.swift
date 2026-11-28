/// A recognised table with the user's cell edits laid over it (#875, spec #866 story 42). The recognised cells are
/// kept as they came; `table` is what every copy format reads. Each committed change (one cell, or one whole
/// replacement from Edit Markdown…) is one undo step, back to the recognised table.
public struct EditedRecognisedTable: Equatable, Sendable {
    public let original: RecognisedTable
    public private(set) var table: RecognisedTable
    /// The cells before each committed change, oldest first.
    private var history: [[[String]]] = []

    public init(_ original: RecognisedTable) {
        self.original = original
        table = original
    }

    public var canUndo: Bool { !history.isEmpty }

    /// Cells whose text differs from the recognised text; typing the recognised text back is not a change.
    public var changedCellCount: Int {
        var count = 0
        for (row, cells) in table.rows.enumerated() {
            for column in cells.indices {
                guard isChanged(row: row, column: column) else { continue }
                count += 1
            }
        }
        return count
    }

    public func isChanged(row: Int, column: Int) -> Bool {
        guard let now = cell(table.rows, row, column), let was = cell(original.rows, row, column) else { return false }
        return now != was
    }

    /// False for a cell outside the table or the text it already has: neither is a step to undo.
    @discardableResult public mutating func setCell(row: Int, column: Int, to text: String) -> Bool {
        guard let current = cell(table.rows, row, column), current != text else { return false }
        history.append(table.rows)
        table.rows[row][column] = text
        return true
    }

    /// Every cell at once (Edit Markdown…), only with the same rows and columns; one undo step.
    @discardableResult public mutating func replaceCells(with rows: [[String]]) -> Bool {
        guard rows.count == table.rowCount,
              rows.allSatisfy({ $0.count == table.columnCount }), rows != table.rows else { return false }
        history.append(table.rows)
        table.rows = rows
        return true
    }

    @discardableResult public mutating func undo() -> Bool {
        guard let previous = history.popLast() else { return false }
        table.rows = previous
        return true
    }

    private func cell(_ rows: [[String]], _ row: Int, _ column: Int) -> String? {
        guard rows.indices.contains(row), rows[row].indices.contains(column) else { return nil }
        return rows[row][column]
    }
}
