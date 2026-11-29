import Foundation
import Testing
import MadoCore
@testable import MadoApplication

// #875 WI-2: editing in the Recognise Table result (spec #866 stories 42, 45, 49, 50; state 41 `edited`, `more`).
// An edit changes the table every copy format reads: Copy Table (HTML and tab-separated text on one item), Copy
// Markdown, and Copy for Spreadsheet (tab-separated text only). Undo goes back one committed change at a time; the
// changed count is cells that differ from the recognised text. Edit Markdown… replaces the cells only with the same
// rows and columns. The real flow and service run on the #869 fakes.

@MainActor private final class Clipboard875: TableClipboardWriting {
    private(set) var tables: [(html: String, tabSeparated: String)] = []
    private(set) var texts: [String] = []
    var accepts = true
    func writeTable(html: String, tabSeparated: String) -> Bool {
        guard accepts else { return false }
        tables.append((html, tabSeparated))
        return true
    }
    func writeText(_ text: String) -> Bool {
        guard accepts else { return false }
        texts.append(text)
        return true
    }
}

private let reply875 = "| 公司名称 | 主要产品 |\n|---|---|\n| Sensoror | MEMS <陀螺仪> |\n| ADI | 数据转换器 |"

@MainActor private struct Rig875 {
    let clipboard = Clipboard875()
    let flow: RecogniseTableFlow
    let transport: RecordingTransport869

    init() {
        transport = RecordingTransport869(fallback: .response(HTTPResponse(statusCode: 200,
                                                                         body: chatReply869(content: reply875))))
        flow = RecogniseTableFlow(settings: FakeTableSettings869(.default869), credentials: FakeTableKeys869(),
                                  transport: transport, clipboard: clipboard, recordConsent: { _ in },
                                  report: { _ in })
    }

    func recognise() async throws -> RecognisedTableResult {
        await flow.start(image: { makePNG869(4, 3) }).value
        guard case .result(let result) = flow.state else {
            Issue.record("expected a result, got \(flow.state)")
            throw CancellationError()
        }
        return result
    }

    var result: RecognisedTableResult? {
        if case .result(let result) = flow.state { return result }
        return nil
    }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowEditedCellIsInCopyTableHTMLAndTabSeparatedText() async throws {
    let rig = Rig875()
    _ = try await rig.recognise()
    #expect(rig.flow.editCell(row: 1, column: 0, to: "Sensonor"))
    #expect(rig.flow.copyTable())
    let write = try #require(rig.clipboard.tables.last)
    #expect(rig.clipboard.tables.count == 1)
    #expect(write.tabSeparated == "公司名称\t主要产品\nSensonor\tMEMS <陀螺仪>\nADI\t数据转换器")
    #expect(write.html.contains("<td style=\"white-space: pre-wrap\">Sensonor</td>"))
    #expect(!write.html.contains("Sensoror"), "the clipboard never has the pre-edit text")
    #expect(rig.clipboard.texts.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowEditedCellIsInCopyMarkdown() async throws {
    let rig = Rig875()
    _ = try await rig.recognise()
    rig.flow.editCell(row: 1, column: 0, to: "Sensonor")
    rig.flow.editCell(row: 2, column: 1, to: "转换器 | 放大器")
    #expect(rig.flow.copyMarkdown())
    #expect(rig.clipboard.texts == [
        "| 公司名称 | 主要产品 |\n| --- | --- |\n| Sensonor | MEMS &lt;陀螺仪&gt; |\n| ADI | 转换器 \\| 放大器 |",
    ])
    #expect(rig.clipboard.tables.isEmpty, "Markdown is copied only as text, on request")
    #expect(rig.result?.copied == true)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowEditedCellIsInCopyForSpreadsheetAsTabSeparatedTextOnly() async throws {
    let rig = Rig875()
    _ = try await rig.recognise()
    rig.flow.editCell(row: 1, column: 0, to: "Sensonor")
    rig.flow.editCell(row: 2, column: 1, to: "数据\n转换器")
    #expect(rig.flow.copyForSpreadsheet())
    #expect(rig.clipboard.texts == ["公司名称\t主要产品\nSensonor\tMEMS <陀螺仪>\nADI\t\"数据\n转换器\""])
    #expect(rig.clipboard.tables.isEmpty, "no HTML: tab-separated text only")
    #expect(rig.result?.copied == true)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowUndoRestoresThePreviousTextAndTheCountFollowsTheRecognisedText() async throws {
    let rig = Rig875()
    let recognised = try await rig.recognise()
    #expect(recognised.changedCellCount == 0 && !recognised.canUndo)
    rig.flow.editCell(row: 1, column: 0, to: "Senso")
    rig.flow.editCell(row: 1, column: 0, to: "Sensonor")
    rig.flow.editCell(row: 2, column: 0, to: "ADI Inc.")
    #expect(rig.result?.changedCellCount == 2)
    #expect(rig.flow.undoEdit())
    #expect(rig.result?.table.rows[2][0] == "ADI" && rig.result?.changedCellCount == 1)
    #expect(rig.flow.undoEdit())
    #expect(rig.result?.table.rows[1][0] == "Senso")
    #expect(rig.flow.undoEdit())
    #expect(rig.result?.table == recognised.table)
    #expect(rig.result?.changedCellCount == 0 && rig.result?.canUndo == false)
    #expect(!rig.flow.undoEdit())
    // Typing the recognised text back lowers the count.
    rig.flow.editCell(row: 1, column: 0, to: "Sensonor")
    rig.flow.editCell(row: 1, column: 0, to: "Sensoror")
    #expect(rig.result?.changedCellCount == 0 && rig.result?.canUndo == true)
    #expect(rig.result?.serviceName == "DeepSeek")
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowAnEditAfterCopyingNoLongerSaysCopied() async throws {
    let rig = Rig875()
    _ = try await rig.recognise()
    #expect(rig.flow.copyTable())
    #expect(rig.result?.copied == true)
    #expect(!rig.flow.editCell(row: 1, column: 0, to: "Sensoror"), "the same text is no edit")
    #expect(rig.result?.copied == true)
    #expect(rig.flow.editCell(row: 1, column: 0, to: "Sensonor"))
    #expect(rig.result?.copied == false, "the clipboard holds the text from before the edit")
    #expect(rig.flow.copyTable())
    #expect(rig.flow.undoEdit())
    #expect(rig.result?.copied == false)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowEditMarkdownReplacesTheCellsOnlyWithTheSameRowsAndColumns() async throws {
    let rig = Rig875()
    _ = try await rig.recognise()
    rig.flow.editCell(row: 1, column: 0, to: "Sensonor")
    let markdown = try #require(rig.flow.markdownForEditing)
    #expect(markdown.contains("| Sensonor |"), "the sheet shows the edited table")
    let changed = markdown.replacingOccurrences(of: "数据转换器", with: "数据转换器、放大器")
    #expect(rig.flow.replaceCells(fromMarkdown: changed) == .replaced)
    #expect(rig.result?.table.rows[2][1] == "数据转换器、放大器")
    #expect(rig.result?.table.rows[1][1] == "MEMS <陀螺仪>", "entities read back as text")
    #expect(rig.result?.changedCellCount == 2)
    #expect(rig.flow.replaceCells(fromMarkdown: changed) == .unchanged)

    let before = rig.result?.table
    let extraRow = changed + "\n| Colibrys | 惯性传感器 |"
    let extraColumn = "| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |"
    for text in [extraRow, extraColumn, "not a table", ""] {
        #expect(rig.flow.replaceCells(fromMarkdown: text) == .notTheSameShape, "\(text)")
        #expect(rig.result?.table == before, "the table is kept")
    }
    #expect(rig.flow.undoEdit(), "the replacement is one step")
    #expect(rig.result?.table.rows[2][1] == "数据转换器" && rig.result?.table.rows[1][0] == "Sensonor")
    #expect(rig.clipboard.tables.isEmpty && rig.clipboard.texts.isEmpty, "Edit Markdown… copies nothing")
}

// #875 fix1 (audit i875-r1 gpt F1, opus L2): the sheet says to leave the header separator unchanged, so a
// separator that differs from the one the sheet was given (cell by cell, spaces around a cell ignored) is refused
// even when it is still a valid Markdown delimiter; so is a header row blanked into a data-first table of the same
// shape.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowEditMarkdownRefusesAChangedHeaderSeparator() async throws {
    let rig = Rig875()
    _ = try await rig.recognise()
    let markdown = try #require(rig.flow.markdownForEditing)
    #expect(markdown.contains("\n| --- | --- |\n"), "the sheet is given `| --- | --- |`")
    let edited = markdown.replacingOccurrences(of: "数据转换器", with: "放大器")
    let before = rig.result?.table
    for separator in ["| :--- | :--- |", "| --- | ---: |", "|:---:|---|", "| ---- | --- |"] {
        let text = edited.replacingOccurrences(of: "| --- | --- |", with: separator)
        #expect(text != edited)
        #expect(rig.flow.replaceCells(fromMarkdown: text) == .notTheSameShape, "\(separator)")
        #expect(rig.result?.table == before, "the table is kept: \(separator)")
    }
    #expect(rig.result?.changedCellCount == 0)

    let respaced = edited.replacingOccurrences(of: "| --- | --- |", with: "|---|  ---  |")
    #expect(rig.flow.replaceCells(fromMarkdown: respaced) == .replaced, "spaces around a separator cell are not a change")
    #expect(rig.result?.table.rows[2][1] == "放大器")
    #expect(rig.clipboard.tables.isEmpty && rig.clipboard.texts.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowEditMarkdownRefusesABlankedHeaderRowOfTheSameShape() async throws {
    let rig = Rig875()
    let result = try await rig.recognise()
    #expect(result.table.firstRowIsHeader && result.table.rowCount == 3 && result.table.columnCount == 2)
    // Three rows of two columns, but the header row is blanked: it reads back as a data-first table.
    let blanked = "|  |  |\n| --- | --- |\n| 公司名称 | 主要产品 |\n| Sensoror | 陀螺仪 |\n| ADI | 数据转换器 |"
    let parsed = try RecognisedTable.parseMarkdown(blanked)
    #expect(!parsed.firstRowIsHeader && parsed.rowCount == 3 && parsed.rows.allSatisfy { $0.count == 2 })
    #expect(rig.flow.replaceCells(fromMarkdown: blanked) == .notTheSameShape)
    #expect(rig.result?.table == result.table, "the table is kept")
    #expect(rig.result?.changedCellCount == 0)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowEditsAndCopiesNeedAResult() async {
    let rig = Rig875()
    #expect(!rig.flow.editCell(row: 0, column: 0, to: "x"))
    #expect(!rig.flow.undoEdit())
    #expect(!rig.flow.copyMarkdown() && !rig.flow.copyForSpreadsheet())
    #expect(rig.flow.markdownForEditing == nil)
    #expect(rig.flow.replaceCells(fromMarkdown: "| a |\n|---|\n| b |") == .notTheSameShape)
    #expect(rig.clipboard.tables.isEmpty && rig.clipboard.texts.isEmpty)
    #expect(rig.flow.state == .idle)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowAFailedTextWriteIsNotReportedAsCopied() async throws {
    let rig = Rig875()
    _ = try await rig.recognise()
    rig.clipboard.accepts = false
    #expect(!rig.flow.copyMarkdown())
    #expect(!rig.flow.copyForSpreadsheet())
    #expect(rig.result?.copied == false)
}

/// A writer from before #875 that only knows Copy Table.
@MainActor private final class TableOnlyClipboard875: TableClipboardWriting {
    private(set) var tables = 0
    func writeTable(html: String, tabSeparated: String) -> Bool { tables += 1; return true }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue875FlowAWriterWithoutPlainTextCopiesOnlyTheTable() async throws {
    let clipboard = TableOnlyClipboard875()
    let transport = RecordingTransport869(fallback: .response(HTTPResponse(statusCode: 200,
                                                                         body: chatReply869(content: reply875))))
    let flow = RecogniseTableFlow(settings: FakeTableSettings869(.default869), credentials: FakeTableKeys869(),
                                  transport: transport, clipboard: clipboard, recordConsent: { _ in }, report: { _ in })
    await flow.start(image: { makePNG869(4, 3) }).value
    #expect(!flow.copyMarkdown() && !flow.copyForSpreadsheet(), "no plain-text write, so not reported as copied")
    if case .result(let result) = flow.state { #expect(!result.copied) } else { Issue.record("no result") }
    #expect(flow.copyTable() && clipboard.tables == 1)
}
