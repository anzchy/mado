import AppKit
import CryptoKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #875 WI-3: the Recognise Table result panel with editable cells, Undo, the changed-cells hint and More (state 41
// `edited`, `copied`, `more`; `design/prototypes/picsee-browser/states/table-flow.html`, manifest sha256 pinned
// below). Cells are their own text views: typing, input methods and the row and column position belong to the cell,
// and nothing here needs a key window, a field editor or Full Keyboard Access (hosted CI is binding).

@MainActor private final class Motion875: ReduceMotionSource {
    var reduceMotion = false
    var onChange: (@MainActor () -> Void)?
}

private actor Settings875: TableRecognitionSettings {
    let current: TableRecognitionOptions
    init(_ options: TableRecognitionOptions) { current = options }
    func options() async -> TableRecognitionOptions { current }
}

private actor Keys875: TableRecognitionCredentialStore {
    func accessKey(for endpoint: TableRecognitionEndpoint) async -> String? { "sk-test-0875" }
}

private actor Transport875: HTTPTransport {
    private(set) var count = 0
    let reply: HTTPResponse
    init() {
        let content = "| 公司名称 | 主要产品 |\n|---|---|\n| Sensoror | MEMS <陀螺仪> |\n| ADI | 数据转换器 |"
        let body = try! JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "message": ["role": "assistant", "content": content], "finish_reason": "stop"]]])
        reply = HTTPResponse(statusCode: 200, body: body)
    }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        count += 1
        return reply
    }
}

/// A viewer window with a shown image whose Recognise Table run has reached the result panel, with consent already
/// given, the transport counted and the clipboard a private pasteboard.
@MainActor private final class Rig875App {
    let controller: CanvasWindowController
    let window: NSWindow
    let board = NSPasteboard(name: .init("mado.issue875.\(UUID().uuidString)"))
    let transport = Transport875()
    var textOnlyRuns = 0
    var sheets: [NSAlert] = []
    /// The answer each sheet gets, in order; `.alertSecondButtonReturn` is Cancel.
    var sheetAnswers: [NSApplication.ModalResponse] = []
    var adapter: ViewerRecogniseTableAdapter { controller.recogniseTableAdapter }

    init() throws {
        _ = NSApplication.shared
        let unavailable = Task<AccessServices, Error> { throw CancellationError() }
        controller = CanvasWindowController(pipeline: ImageIOPipeline(),
            preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
            motionPolicy: MotionPolicy(source: Motion875()))
        window = try #require(controller.window)
        board.clearContents()
        board.setString("before", forType: .string)
        let settings = Settings875(TableRecognitionOptions(cloudEnabled: true, endpoint: .deepSeek,
            consent: TableRecognitionConsentRecord(host: "api.deepseek.com", granted: true)))
        let transport = self.transport
        let adapter = controller.recogniseTableAdapter
        adapter.pasteboard = board
        adapter.makeFlow = { clipboard, onChange in
            RecogniseTableFlow(settings: settings, credentials: Keys875(), transport: transport, clipboard: clipboard,
                               recordConsent: { _ in }, report: { _ in }, onChange: onChange)
        }
        adapter.presentWorking = { _, _, _ in }
        adapter.dismissWorking = { _, _ in }
        adapter.presentFailure = { _, alert, _ in Issue.record("unexpected notice \(alert.messageText)") }
        adapter.recogniseTextOnly = { [weak self] controller in
            guard let self else { return }
            #expect(controller === self.controller)
            textOnlyRuns += 1
        }
        let context = try #require(CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 24,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        let image = DecodedImage(image: try #require(context.makeImage()), sourcePixelSize: CGSize(width: 6, height: 4))
        controller.installImage(image, fileURL: URL(fileURLWithPath: "/tmp/表格截图.png"))
    }

    /// Runs Recognise Table to its result panel and wires the panel's sheets to the recorded answers.
    func panel() async throws -> RecognisedTablePanel {
        adapter.start()
        var seen: Task<Void, Never>?
        while let task = adapter.runTask, task != seen {
            seen = task
            await task.value
        }
        let panel = try #require(adapter.panel)
        panel.presentSheet = { [weak self] _, alert, done in
            guard let self else { return }
            sheets.append(alert)
            done(sheetAnswers.isEmpty ? .alertSecondButtonReturn : sheetAnswers.removeFirst())
        }
        return panel
    }

    var result: RecognisedTableResult? {
        if case .result(let result) = adapter.flow?.state { return result }
        return nil
    }

    func close() {
        adapter.panel?.close()
        window.close()
        board.releaseGlobally()
    }
}

/// Replaces a cell's whole text the way typing does (through the text view's input path, not its storage).
@MainActor private func type875(_ text: String, into cell: NSTextView) {
    cell.setSelectedRange(NSRange(location: 0, length: (cell.string as NSString).length))
    cell.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
}

/// One cell, or a recorded failure (never a crash) when the panel has no such cell.
@MainActor private func cell875(_ panel: RecognisedTablePanel, _ row: Int, _ column: Int) throws -> TableCellEditor {
    try #require(panel.cells.indices.contains(row) && panel.cells[row].indices.contains(column), "no cell \(row),\(column)")
    return panel.cells[row][column]
}

/// The plain-text type and the legacy name AppKit reports with it.
private let plainText875: Set<NSPasteboard.PasteboardType> = [.string, NSPasteboard.PasteboardType("NSStringPboardType")]

@MainActor private func moreItem875(_ panel: RecognisedTablePanel, _ identifier: String) throws -> (NSMenu, Int) {
    let menu = try #require(panel.moreButton.menu)
    let index = try #require(menu.items.firstIndex { $0.identifier?.rawValue == identifier }, "no \(identifier)")
    return (menu, index)
}

private func catalogue875(_ key: String, _ language: String) throws -> String {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Resources/Localizable.xcstrings")
    let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let strings = try #require(root["strings"] as? [String: Any])
    let entry = try #require(strings[key] as? [String: Any], "missing catalogue key \(key)")
    let localizations = try #require(entry["localizations"] as? [String: Any])
    let localized = try #require(localizations[language] as? [String: Any], "\(key) has no \(language)")
    let unit = try #require(localized["stringUnit"] as? [String: Any])
    return try #require(unit["value"] as? String)
}

private func stateFile875() throws -> String {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("design/prototypes/picsee-browser/states/table-flow.html")
    let data = try Data(contentsOf: file)
    // manifest.json `table-flow` sha256: the rows below are read against this exact page.
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    #expect(digest == "897cf6c2a7c89977c8418b7c7f5b054550b0691e9366acb3dfe0cfbb1c8b99b3")
    return String(decoding: data, as: UTF8.self)
}

// MARK: - Cells

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelCellsAreEditableTextViewsThatReportTheirRowAndColumn() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    let rows = [["公司名称", "主要产品"], ["Sensoror", "MEMS <陀螺仪>"], ["ADI", "数据转换器"]]
    #expect(panel.cells.count == 3 && panel.cells.allSatisfy { $0.count == 2 })
    for (row, cells) in panel.cells.enumerated() {
        for (column, cell) in cells.enumerated() {
            #expect(cell.string == rows[row][column], "cell text is shown as text, never as markup")
            #expect(cell.isEditable && cell.isSelectable)
            #expect(!cell.isFieldEditor, "each cell is its own text view, not the shared field editor")
            #expect(!cell.isRichText, "plain text only")
            #expect(cell.row == row && cell.column == column)
            #expect(cell.accessibilityRowIndexRange() == NSRange(location: row, length: 1))
            #expect(cell.accessibilityColumnIndexRange() == NSRange(location: column, length: 1))
            #expect(cell.accessibilityLabel() == String(format: String(localized: "Row %lld, column %lld"),
                                                         row + 1, column + 1))
            #expect(cell.isDescendant(of: panel.tableScroll), "the cells are the table beside the original image")
        }
    }
    // State 41 `table`: 12 pt, the header row semibold.
    #expect((try cell875(panel, 0, 0)).font == NSFont.systemFont(ofSize: 12, weight: .semibold), "header row semibold")
    #expect((try cell875(panel, 1, 0)).font == NSFont.systemFont(ofSize: 12, weight: .regular))
    // Every cell has its own room, left to right and top to bottom (the grid is flipped), inside the table.
    let a = (try cell875(panel, 0, 0)).frame, b = (try cell875(panel, 0, 1)).frame, c = (try cell875(panel, 1, 0)).frame
    #expect(b.minX >= a.maxX - 0.5 && c.minY >= a.maxY - 0.5)
    #expect(a.width > 20 && b.width > 20 && a.height > 10)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelEditedCellIsWhatCopyTableCopies() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    #expect(panel.changedLabel.isHidden, "no edits yet")
    let cell = (try cell875(panel, 1, 0))
    type875("Sensonor", into: cell)
    #expect(rig.result?.changedCellCount == 0, "typing is not committed until the cell is left or a button is used")
    panel.copyButton.performClick(nil)
    #expect(rig.result?.table.rows[1][0] == "Sensonor", "Copy Table commits the cell being edited first")
    let item = try #require(rig.board.pasteboardItems?.first)
    #expect(rig.board.pasteboardItems?.count == 1)
    #expect(item.string(forType: .string) == "公司名称\t主要产品\nSensonor\tMEMS <陀螺仪>\nADI\t数据转换器")
    let html = try #require(item.string(forType: .html))
    #expect(html.contains(">Sensonor<") && !html.contains("Sensoror"))
    #expect(!panel.copiedLabel.isHidden)
    #expect(!panel.changedLabel.isHidden)
    #expect(panel.changedLabel.stringValue == String(format: String(localized: "%lld cell changed."), 1))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelLeavingACellCommitsItAndClearsTableCopied() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    panel.copyButton.performClick(nil)
    #expect(!panel.copiedLabel.isHidden)
    let cell = (try cell875(panel, 2, 1))
    type875("数据转换器、放大器", into: cell)
    panel.commitEditing()
    #expect(rig.result?.table.rows[2][1] == "数据转换器、放大器")
    #expect(panel.copiedLabel.isHidden, "the clipboard still has the text from before the edit")
    type875("数据转换器", into: cell)
    panel.commitEditing()
    #expect(rig.result?.changedCellCount == 0, "the recognised text again is no change")
    #expect(panel.changedLabel.isHidden)
}

// MARK: - Input methods

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelInputMethodTextIsCommittedOnlyAsComposed() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    let cell = (try cell875(panel, 2, 0))
    cell.setSelectedRange(NSRange(location: 0, length: (cell.string as NSString).length))
    // Pinyin while composing: marked text, not yet the cell's text.
    cell.setMarkedText("mei", selectedRange: NSRange(location: 3, length: 0),
                       replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(cell.hasMarkedText())
    #expect(rig.result?.table.rows[2][0] == "ADI", "marked text is not an edit")
    #expect(rig.result?.changedCellCount == 0)
    // The input method commits the chosen characters in place of the marked text.
    cell.insertText("美泰科技", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(!cell.hasMarkedText())
    #expect(cell.string == "美泰科技")
    panel.commitEditing()
    #expect(rig.result?.table.rows[2][0] == "美泰科技", "no leftover pinyin, no lost character")
    #expect(rig.result?.changedCellCount == 1)
    // Committing while still composing keeps what the cell shows (AppKit's own unmark), once, and ends composing.
    let other = (try cell875(panel, 2, 1))
    other.setSelectedRange(NSRange(location: (other.string as NSString).length, length: 0))
    other.setMarkedText("器", selectedRange: NSRange(location: 1, length: 0),
                        replacementRange: NSRange(location: NSNotFound, length: 0))
    panel.commitEditing()
    #expect(!other.hasMarkedText())
    #expect(rig.result?.table.rows[2][1] == "数据转换器器")
}

// MARK: - Keyboard

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelCellsAreInTheKeyLoopAndTabReturnAndEscWorkInACell() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    // The key loop: Copy Table, Close (as #874 had them), More, Undo, then every cell in reading order, then back to
    // Copy Table.
    var loop: [NSView] = []
    var view: NSView? = panel.copyButton
    while let current = view, !loop.contains(where: { $0 === current }), loop.count < 40 {
        loop.append(current)
        view = current.nextKeyView
    }
    let flat: [NSView] = panel.cells.flatMap { $0 }
    #expect(loop.count == 4 + flat.count)
    #expect(Array(loop.suffix(flat.count)).elementsEqual(flat, by: ===), "cells in reading order")
    #expect(flat.last?.nextKeyView === panel.copyButton)
    #expect(loop.prefix(4).elementsEqual([panel.copyButton, panel.closeButton, panel.moreButton, panel.undoButton], by: ===))
    // Text views take keyboard focus with or without Full Keyboard Access.
    #expect(flat.allSatisfy { $0.acceptsFirstResponder })

    #expect(panel.makeFirstResponder((try cell875(panel, 0, 0))))
    (try cell875(panel, 0, 0)).insertTab(nil)
    #expect(panel.firstResponder === (try cell875(panel, 0, 1)), "Tab goes to the next cell, it is not typed")
    #expect((try cell875(panel, 0, 0)).string == "公司名称")
    (try cell875(panel, 0, 1)).insertBacktab(nil)
    #expect(panel.firstResponder === (try cell875(panel, 0, 0)))

    // Return commits the cell and goes to the cell below; Option-Return is a line break inside the cell.
    let cell = (try cell875(panel, 1, 0))
    #expect(panel.makeFirstResponder(cell))
    type875("Senso", into: cell)
    cell.insertNewlineIgnoringFieldEditor(nil)
    cell.insertText("nor", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(cell.string == "Senso\nnor")
    cell.insertNewline(nil)
    #expect(rig.result?.table.rows[1][0] == "Senso\nnor")
    #expect(panel.firstResponder === (try cell875(panel, 2, 0)))

    // Esc in a cell with typing not yet committed puts the committed text back; Esc again closes the panel.
    let below = (try cell875(panel, 2, 0))
    type875("AD", into: below)
    below.cancelOperation(nil)
    #expect(below.string == "ADI")
    #expect(panel.isVisible && rig.adapter.panel === panel)
    below.cancelOperation(nil)
    #expect(!panel.isVisible && rig.adapter.panel == nil)
    #expect(rig.window.firstResponder === rig.controller.canvas, "focus goes back to the image")
}

/// A key press as AppKit hands it to the key window: the key-equivalent pass first (buttons with a key equivalent,
/// the menu), then, if nothing took it, `keyDown` to the first responder through `sendEvent` (#875 fix1, audit
/// i875-r1 M1). A real `NSEvent`, no selector called directly, no key window or Full Keyboard Access needed.
@MainActor private func press875(_ key: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                                 in panel: NSPanel) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
        characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode))
    if !panel.performKeyEquivalent(with: event) { panel.sendEvent(event) }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelReturnAndEscPressedInACellStayWithTheCellNotCopyTableOrClose() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    #expect(panel.copyButton.keyEquivalent == "\r" && panel.closeButton.keyEquivalent == "\u{1b}")

    // Return in a cell commits it and goes to the cell below; Copy Table does not run.
    let cell = try cell875(panel, 1, 0)
    #expect(panel.makeFirstResponder(cell))
    type875("Sensonor", into: cell)
    try press875("\r", keyCode: 36, in: panel)
    #expect(rig.result?.table.rows[1][0] == "Sensonor")
    #expect(panel.firstResponder === (try cell875(panel, 2, 0)), "Return goes to the cell below")
    #expect(rig.result?.copied == false && panel.copiedLabel.isHidden, "Return in a cell is not Copy Table")
    #expect(rig.board.string(forType: .string) == "before")
    // Option-Return is a line break inside the cell.
    let below = try cell875(panel, 2, 0)
    type875("ADI", into: below)
    try press875("\r", keyCode: 36, modifiers: .option, in: panel)
    #expect(below.string == "ADI\n" && panel.firstResponder === below && rig.result?.copied == false)

    // Esc with typing not yet committed puts the committed text back; the panel stays open.
    type875("AD", into: below)
    try press875("\u{1b}", keyCode: 53, in: panel)
    #expect(below.string == "ADI")
    #expect(panel.isVisible && rig.adapter.panel === panel, "Esc in a cell with typing is not Close")
    #expect(panel.firstResponder === below)

    // Away from the cells Return is Copy Table again.
    #expect(panel.makeFirstResponder(nil))
    try press875("\r", keyCode: 36, in: panel)
    #expect(rig.result?.copied == true && rig.board.string(forType: .string)?.contains("Sensonor") == true)
    #expect(panel.isVisible)

    // Esc in a cell with nothing to put back closes the panel (the design's Esc-then-close).
    #expect(panel.makeFirstResponder(below))
    try press875("\u{1b}", keyCode: 53, in: panel)
    #expect(!panel.isVisible && rig.adapter.panel == nil)
    #expect(rig.window.firstResponder === rig.controller.canvas, "focus goes back to the image")
}

// MARK: - Undo and the changed-cells hint

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelUndoRestoresThePreviousCellTextAndTheHintCountsChangedCells() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    #expect(panel.undoButton.title == String(localized: "Undo"))
    #expect(!panel.undoButton.isEnabled, "nothing to undo yet")
    #expect(panel.hintLabel.stringValue == String(localized: "Check the text and the rows and columns: click a cell to edit it."))
    type875("Sensonor", into: (try cell875(panel, 1, 0)))
    panel.commitEditing()
    type875("ADI Inc.", into: (try cell875(panel, 2, 0)))
    panel.commitEditing()
    #expect(panel.undoButton.isEnabled)
    #expect(panel.changedLabel.stringValue == String(format: String(localized: "%lld cells changed."), 2))
    panel.undoButton.performClick(nil)
    #expect((try cell875(panel, 2, 0)).string == "ADI", "the previous text is back in the cell")
    #expect(rig.result?.table.rows[2][0] == "ADI")
    #expect(panel.changedLabel.stringValue == String(format: String(localized: "%lld cell changed."), 1))
    panel.undoButton.performClick(nil)
    #expect((try cell875(panel, 1, 0)).string == "Sensoror")
    #expect(panel.changedLabel.isHidden && !panel.undoButton.isEnabled)

    // Undo with typing not yet committed takes back that typing first.
    type875("Sensonor", into: (try cell875(panel, 1, 0)))
    #expect(panel.undoButton.isEnabled, "uncommitted typing can be undone")
    panel.undoButton.performClick(nil)
    #expect((try cell875(panel, 1, 0)).string == "Sensoror" && rig.result?.canUndo == false)
}

// MARK: - More

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelMoreOffersTheFourItemsOfState41InOrder() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    #expect(panel.moreButton.pullsDown)
    #expect(panel.moreButton.title == String(localized: "More"))
    let menu = try #require(panel.moreButton.menu)
    // A pull-down's first item is its title.
    let items = Array(menu.items.dropFirst())
    #expect(items.map { $0.isSeparatorItem ? "-" : $0.title } == [
        String(localized: "Copy Markdown"), String(localized: "Copy for Spreadsheet (Tab-Separated Text Only)"), "-",
        String(localized: "Edit Markdown…"), "-", String(localized: "Recognise Text Only (On-device)"),
    ])
    #expect(items.allSatisfy { $0.isSeparatorItem || $0.keyEquivalent.isEmpty })
    let (_, textOnly) = try moreItem875(panel, "table.result.more.text-only")
    #expect(menu.items[textOnly].toolTip == String(localized: "Recognise Text Only uses this Mac and returns text, not a table. Click it separately to run."),
            "described as giving text, not a table")
    // The footer: the note, then More, Copy Table and Close at the trailing edge (state 41 footer).
    let content = try #require(panel.contentView)
    content.layoutSubtreeIfNeeded()
    func frame(_ view: NSView) -> NSRect { view.superview!.convert(view.alignmentRect(forFrame: view.frame), to: content) }
    #expect(frame(panel.moreButton).maxX <= frame(panel.copyButton).minX - 8 + 0.5)
    #expect(abs(frame(panel.moreButton).midY - frame(panel.copyButton).midY) < 1)
    #expect(frame(panel.copiedLabel).maxX <= frame(panel.moreButton).minX - 8 + 0.5)
    // The header: Undo at the trailing edge, 16 pt in, beside the status line.
    #expect(abs(content.bounds.maxX - frame(panel.undoButton).maxX - 16) < 0.5)
    #expect(frame(panel.statusLabel).maxX <= frame(panel.undoButton).minX - 10 + 0.5)
    #expect(panel.undoButton.controlSize == .small)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelCopyMarkdownAndCopyForSpreadsheetCarryTheEdit() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    type875("Sensonor", into: (try cell875(panel, 1, 0)))
    let (menu, markdown) = try moreItem875(panel, "table.result.more.copy-markdown")
    menu.performActionForItem(at: markdown)
    #expect(rig.result?.table.rows[1][0] == "Sensonor", "the cell being edited is committed first")
    #expect(rig.board.pasteboardItems?.count == 1)
    // AppKit lists its legacy alias of the plain-text type beside it; nothing else (no HTML, no RTF) is written.
    #expect(Set(rig.board.types ?? []).isSubset(of: plainText875) && rig.board.types?.contains(.string) == true,
            "Markdown is plain text only")
    #expect(rig.board.string(forType: .string)
        == "| 公司名称 | 主要产品 |\n| --- | --- |\n| Sensonor | MEMS &lt;陀螺仪&gt; |\n| ADI | 数据转换器 |")
    #expect(!panel.copiedLabel.isHidden)

    type875("数据\n转换器", into: (try cell875(panel, 2, 1)))
    let (_, spreadsheet) = try moreItem875(panel, "table.result.more.copy-spreadsheet")
    menu.performActionForItem(at: spreadsheet)
    #expect(Set(rig.board.types ?? []).isSubset(of: plainText875) && rig.board.types?.contains(.string) == true,
            "tab-separated text only, no HTML")
    #expect(rig.board.string(forType: .string) == "公司名称\t主要产品\nSensonor\tMEMS <陀螺仪>\nADI\t\"数据\n转换器\"")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelEditMarkdownReplacesTheCellsOnlyWithTheSameRowsAndColumns() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    type875("Sensonor", into: (try cell875(panel, 1, 0)))
    let (menu, edit) = try moreItem875(panel, "table.result.more.edit-markdown")

    // Cancel: nothing changes.
    menu.performActionForItem(at: edit)
    let first = try #require(rig.sheets.last)
    #expect(first.messageText == String(localized: "Edit Markdown"))
    #expect(first.informativeText == String(localized: "Keep the same number of rows and columns and leave the header separator unchanged."))
    #expect(first.buttons.map(\.title) == [String(localized: "Apply"), String(localized: "Cancel")])
    let editor = try #require(RecognisedTablePanel.markdownEditor(of: first))
    #expect(editor.string.contains("| Sensonor |"), "the sheet starts from the edited table")
    #expect(editor.isEditable && !editor.isRichText)
    #expect(rig.result?.table.rows[1][0] == "Sensonor" && rig.result?.changedCellCount == 1)

    // Same rows and columns: the cells take the confirmed text.
    panel.presentSheet = { [weak rig] _, alert, done in
        guard let rig else { return }
        rig.sheets.append(alert)
        if let editor = RecognisedTablePanel.markdownEditor(of: alert) {
            editor.string = editor.string.replacingOccurrences(of: "数据转换器", with: "数据转换器、放大器")
        }
        done(.alertFirstButtonReturn)
    }
    menu.performActionForItem(at: edit)
    #expect(rig.result?.table.rows[2][1] == "数据转换器、放大器")
    #expect((try cell875(panel, 2, 1)).string == "数据转换器、放大器", "the cells show the new text")
    #expect(panel.changedLabel.stringValue == String(format: String(localized: "%lld cells changed."), 2))

    // A different shape: a plain message, and the table is kept.
    let before = rig.result?.table
    let sheetsBefore = rig.sheets.count
    rig.sheetAnswers = [.alertFirstButtonReturn, .alertFirstButtonReturn]
    panel.presentSheet = { [weak rig] _, alert, done in
        guard let rig else { return }
        rig.sheets.append(alert)
        if let editor = RecognisedTablePanel.markdownEditor(of: alert) { editor.string += "\n| Colibrys | 惯性传感器 |" }
        done(rig.sheetAnswers.isEmpty ? .alertSecondButtonReturn : rig.sheetAnswers.removeFirst())
    }
    menu.performActionForItem(at: edit)
    #expect(rig.sheets.count == sheetsBefore + 2)
    let refused = try #require(rig.sheets.last)
    #expect(refused.messageText == String(localized: "The table was not changed"))
    #expect(refused.informativeText == String(localized: "The Markdown could not be applied. Keep the same number of rows and columns and leave the header separator unchanged."))
    #expect(RecognisedTablePanel.markdownEditor(of: refused) == nil)
    #expect(rig.result?.table == before)
    #expect(rig.board.string(forType: .string) == "before", "Edit Markdown… copies nothing")
    #expect(await rig.transport.count == 1, "nothing is sent again")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875PanelRecogniseTextOnlyRunsOnlyWhenClickedAndSendsNothing() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let panel = try await rig.panel()
    type875("Sensonor", into: (try cell875(panel, 1, 0)))
    panel.commitEditing()
    panel.undoButton.performClick(nil)
    panel.copyButton.performClick(nil)
    let (menu, markdown) = try moreItem875(panel, "table.result.more.copy-markdown")
    menu.performActionForItem(at: markdown)
    #expect(rig.textOnlyRuns == 0, "never run by itself: not on the result, an edit, Undo or a copy")
    let (_, textOnly) = try moreItem875(panel, "table.result.more.text-only")
    #expect(panel.validateMenuItem(menu.items[textOnly]), "offered while the viewer shows the table's image")
    menu.performActionForItem(at: textOnly)
    #expect(rig.textOnlyRuns == 1)
    #expect(!panel.isVisible && rig.adapter.panel == nil, "the table panel gives way to the text result")
    #expect(rig.window.firstResponder === rig.controller.canvas)
    #expect(await rig.transport.count == 1, "nothing more is sent")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875RecogniseTextOnlyUsesOnlyTheOnDeviceEngine() async throws {
    let rig = try Rig875App()
    defer { rig.close() }
    let text = rig.controller.recogniseTextAdapter
    var cloudServiceMade = false
    text.makeRecognitionService = {
        cloudServiceMade = true
        return TextRecognitionService(onDevice: OnDeviceTextRecognitionProvider())
    }
    #expect(text.canStart)
    text.startOnDevice()
    #expect(text.recognitionTask != nil, "the on-device run started")
    await text.recognitionTask?.value
    #expect(!cloudServiceMade, "the engine choice behind Recognise Text (and its Cloud Recognition) is not consulted")
}

// MARK: - Words

@MainActor @Test(.timeLimit(.minutes(3)))
func issue875EveryNewStringIsLocalisedAndTheChineseMatchesState41() throws {
    let page = try stateFile875()
    // (key, Chinese, how state 41 writes it, or nil when the page has no such text)
    let rows: [(String, String, String?)] = [
        ("Undo", "撤销", "<button class=\"btn small\">撤销</button>"),
        ("Check the text and the rows and columns: click a cell to edit it.", "请核对文字与行列：点一个单元格可以直接修改。",
         "请核对文字与行列：点一个单元格可以直接修改。"),
        ("%lld cell changed.", "已改 %lld 处。", "<b>已改 1 处。</b>"),
        ("%lld cells changed.", "已改 %lld 处。", nil),
        ("More", "更多", "B('更多 ▾')"),
        ("Copy Markdown", "拷贝 Markdown", "<button>拷贝 Markdown</button>"),
        // Owner-approved deviation from state 41 (#875 comment 2026-11-28, 「接受 Codex 的 3 条修改」): the page
        // still writes 拷贝为电子表格（只含制表符文字）, so this row no longer pins the page.
        ("Copy for Spreadsheet (Tab-Separated Text Only)", "拷贝为电子表格（仅含制表符分隔的文字）", nil),
        ("Edit Markdown…", "编辑 Markdown…", "<button>编辑 Markdown…</button>"),
        ("Recognise Text Only (On-device)", "仅识别文字（本机）", "<button class=\"h\">仅识别文字（本机）</button>"),
        ("Recognise Text Only uses this Mac and returns text, not a table. Click it separately to run.",
         "「仅识别文字」只用这台 Mac 识别，得到的是文字，不是表格；它需要你单独点一下。",
         "「仅识别文字」只用这台 Mac 识别，得到的是文字，不是表格；它需要你单独点一下。"),
        ("Row %lld, column %lld", "第 %lld 行，第 %lld 列", nil),
        ("Edit Markdown", "编辑 Markdown", nil),
        ("Keep the same number of rows and columns and leave the header separator unchanged.",
         "请保持行数和列数不变，并保留表头分隔行。", nil),
        ("Apply", "应用", nil),
        ("The table was not changed", "表格没有更改", nil),
        ("The Markdown could not be applied. Keep the same number of rows and columns and leave the header separator unchanged.",
         "无法应用这段 Markdown。请保持行数和列数不变，并保留表头分隔行。", nil),
    ]
    for (key, chinese, onPage) in rows {
        #expect(try catalogue875(key, "en").isEmpty == false, "\(key) has English")
        #expect(try catalogue875(key, "zh-Hans") == chinese, "\(key)")
        if let onPage { #expect(page.contains(onPage), "state 41 writes \(onPage)") }
    }
}
