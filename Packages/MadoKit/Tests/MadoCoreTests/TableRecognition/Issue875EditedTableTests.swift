import MadoCore
import Testing

// #875 WI-1: the edit layer over a recognised table (spec #866 stories 42, 50). The recognised cells stay as they
// came; edits lie over them; undo goes back one committed change at a time, to the original; the changed count is the
// number of cells whose text differs from the recognised text.

private let sample875 = RecognisedTable(rows: [
    ["公司名称", "主要产品"],
    ["Sensoror", "MEMS 陀螺仪传感器"],
    ["ADI", "数据转换器"],
])

@Test func issue875EditingACellChangesTheTableButKeepsTheOriginal() {
    var edited = EditedRecognisedTable(sample875)
    #expect(edited.table == sample875)
    #expect(edited.changedCellCount == 0 && !edited.canUndo)
    do { let changed = edited.setCell(row: 1, column: 0, to: "Sensonor"); #expect(changed) }
    #expect(edited.table.rows[1][0] == "Sensonor")
    #expect(edited.table.rows[1][1] == "MEMS 陀螺仪传感器", "other cells unchanged")
    #expect(edited.table.firstRowIsHeader == sample875.firstRowIsHeader)
    #expect(edited.original == sample875, "the recognised cells are kept")
    #expect(edited.changedCellCount == 1)
    #expect(edited.isChanged(row: 1, column: 0) && !edited.isChanged(row: 1, column: 1))
    #expect(edited.canUndo)
}

@Test func issue875SettingTheSameTextOrAnOutOfRangeCellIsNoChange() {
    var edited = EditedRecognisedTable(sample875)
    do { let changed = edited.setCell(row: 1, column: 0, to: "Sensoror"); #expect(!changed, "same text: nothing to undo") }
    #expect(!edited.canUndo)
    do { let changed = edited.setCell(row: 3, column: 0, to: "x"); #expect(!changed) }
    do { let changed = edited.setCell(row: 0, column: 2, to: "x"); #expect(!changed) }
    do { let changed = edited.setCell(row: -1, column: 0, to: "x"); #expect(!changed) }
    #expect(edited.table == sample875 && !edited.canUndo && edited.changedCellCount == 0)
    #expect(!edited.isChanged(row: 9, column: 9))
}

@Test func issue875UndoRestoresThePreviousTextStepByStepBackToTheOriginal() {
    var edited = EditedRecognisedTable(sample875)
    edited.setCell(row: 1, column: 0, to: "Senso")
    edited.setCell(row: 1, column: 0, to: "Sensonor")
    edited.setCell(row: 2, column: 1, to: "数据转换器、放大器")
    #expect(edited.changedCellCount == 2)
    do { let changed = edited.undo(); #expect(changed) }
    #expect(edited.table.rows[2][1] == "数据转换器" && edited.table.rows[1][0] == "Sensonor")
    #expect(edited.changedCellCount == 1)
    do { let changed = edited.undo(); #expect(changed) }
    #expect(edited.table.rows[1][0] == "Senso", "one committed change at a time")
    do { let changed = edited.undo(); #expect(changed) }
    #expect(edited.table == sample875 && edited.changedCellCount == 0)
    #expect(!edited.canUndo)
    do { let changed = edited.undo(); #expect(!changed, "nothing before the original") }
    #expect(edited.table == sample875)
}

@Test func issue875TheCountIsCellsThatDifferFromTheRecognisedText() {
    var edited = EditedRecognisedTable(sample875)
    edited.setCell(row: 1, column: 0, to: "Sensonor")
    edited.setCell(row: 2, column: 0, to: "ADI Inc.")
    #expect(edited.changedCellCount == 2)
    // Typing the recognised text back is not a change any more, though it is a step undo can take back.
    edited.setCell(row: 2, column: 0, to: "ADI")
    #expect(edited.changedCellCount == 1)
    #expect(!edited.isChanged(row: 2, column: 0))
    #expect(edited.canUndo)
    // Edge spaces and line breaks are text: a cell differs when its text differs at all.
    edited.setCell(row: 0, column: 1, to: "主要产品 ")
    edited.setCell(row: 2, column: 1, to: "数据\n转换器")
    #expect(edited.changedCellCount == 3)
}

@Test func issue875ReplacingAllCellsNeedsTheSameShapeAndIsOneUndoStep() {
    var edited = EditedRecognisedTable(sample875)
    edited.setCell(row: 0, column: 0, to: "公司")
    let replaced = [["公司名称", "产品"], ["Sensonor", "MEMS 陀螺仪传感器"], ["ADI", "数据转换器"]]
    do { let changed = edited.replaceCells(with: replaced); #expect(changed) }
    #expect(edited.table.rows == replaced)
    #expect(edited.changedCellCount == 2, "公司名称 is back to the original; 产品 and Sensonor differ")
    do { let changed = edited.undo(); #expect(changed) }
    #expect(edited.table.rows[0] == ["公司", "主要产品"], "the whole replacement is one step")
    #expect(edited.table.rows[1][0] == "Sensoror")

    let before = edited.table
    do { let changed = edited.replaceCells(with: [["a", "b"], ["c", "d"]]); #expect(!changed, "fewer rows") }
    do { let changed = edited.replaceCells(with: [["a"], ["b"], ["c"]]); #expect(!changed, "fewer columns") }
    do { let changed = edited.replaceCells(with: [["a", "b"], ["c", "d"], ["e"]]); #expect(!changed, "ragged") }
    do { let changed = edited.replaceCells(with: before.rows); #expect(!changed, "identical: no step") }
    #expect(edited.table == before)
    do { let changed = edited.undo(); #expect(changed && edited.table == sample875 && !edited.canUndo) }
}
