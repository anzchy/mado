import AppKit
import MadoApplication
import MadoCore
import MadoMacUI

/// The Recognise Table result panel (#874, state 41 `result`): the original image beside the table, the row and
/// column count with the service name, and Copy Table. Resizable; nothing is copied or dismissed by itself.
///
/// #875 (state 41 `edited`, `copied`, `more`): every cell is editable, Undo in the header takes back one change at a
/// time, the hint says how many cells differ from the recognised text, and More holds Copy Markdown, Copy for
/// Spreadsheet, Edit Markdown… and Recognise Text Only (On-device). A cell's typing is committed when the cell is
/// left (Tab, Return, focus elsewhere) and before any button or menu item acts, so every copy reads it.
///
/// Native exceptions to `table-flow.html`: the page's in-panel 「识别表格」 heading is the panel's title bar; the
/// page's floating 「✓ 表格已拷贝」 toast is a label beside the footer buttons that stays until the panel closes or the
/// table changes (no timer, story 43); 「更多 ▾」 is a pull-down button, whose own arrow is the page's 「▾」.
/// 「第一行是表头」 is not drawn (#875 open question).
@MainActor final class RecognisedTablePanel: NSPanel {
    /// State 41 draws the panel inset 70 × 100 in a 1280 × 800 page: 1080 × 660.
    static let defaultContentSize = NSSize(width: 1080, height: 660)
    /// Wide enough for the footer in one line in English and Chinese with the copied label shown: 16 + the note
    /// (English, the longer, about 470 pt) + 8 + 「Table copied」 + 8 + More + 8 + Copy Table + 8 + Close + 16 is
    /// about 840 pt (#874 fix1 WI-4, #875 adds More; the fit test measures it with a margin).
    static let minimumContentSize = NSSize(width: 900, height: 400)
    /// `.panel .body { grid-template-columns: 230px 1fr }`.
    static let sourceColumnWidth: CGFloat = 230
    static let markdownEditorIdentifier = NSUserInterfaceItemIdentifier("table.result.markdown.editor")

    let statusLabel = NSTextField(labelWithString: "")
    let undoButton = NSButton()
    let hintLabel = NSTextField(labelWithString: "")
    /// 「已改 N 处。」, bold after the hint; hidden while no cell differs from the recognised text.
    let changedLabel = NSTextField(labelWithString: "")
    let sourceCaption = NSTextField(labelWithString: "")
    let sourceImageView = NSImageView()
    let sourceColumn = NSView()
    let tableScroll = NSScrollView()
    let tableGrid = TableGridView()
    let footerNote = NSTextField(labelWithString: "")
    let copiedLabel = NSTextField(labelWithString: "")
    let moreButton = NSPopUpButton(frame: .zero, pullsDown: true)
    let copyButton = NSButton()
    let closeButton = NSButton()
    var onCopy: @MainActor () -> Void = {}
    var onClose: @MainActor () -> Void = {}
    /// A cell's committed text (row, column, text).
    var onEditCell: @MainActor (Int, Int, String) -> Void = { _, _, _ in }
    var onUndo: @MainActor () -> Void = {}
    var onCopyMarkdown: @MainActor () -> Void = {}
    var onCopyForSpreadsheet: @MainActor () -> Void = {}
    /// The Markdown Edit Markdown… starts from (the edited table).
    var markdownForEditing: @MainActor () -> String? = { nil }
    var onReplaceMarkdown: @MainActor (String) -> TableMarkdownEdit = { _ in .notTheSameShape }
    var canRecogniseTextOnly: @MainActor () -> Bool = { false }
    var onRecogniseTextOnly: @MainActor () -> Void = {}
    /// Shows a sheet on the panel and hands back the button that ended it; tests answer it instead.
    var presentSheet: @MainActor (NSWindow, NSAlert, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void
        = { window, alert, done in
            let begin = {
                alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { done(response) } }
            }
            // A sheet asked for from another sheet's answer waits until that one has gone.
            if window.attachedSheet != nil { DispatchQueue.main.async(execute: begin) } else { begin() }
        }
    var cells: [[TableCellEditor]] { tableGrid.cells }
    private let hintBand = NSView()
    private var rules: [NSView] = []
    private var shown: RecognisedTableResult?

    init(result: RecognisedTableResult, sourceImage: CGImage?) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = String(localized: "Recognise Table")
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = false
        contentMinSize = Self.minimumContentSize
        setAccessibilityIdentifier("table.result.panel")
        build(sourceImage: sourceImage)
        update(result)
        contentView?.layoutSubtreeIfNeeded()
    }

    /// The count line: 「表格已识别 · 共 7 行、4 列（含表头） · DeepSeek」.
    static func status(for result: RecognisedTableResult) -> String {
        // Singular and plural are separate keys (English only has the two), so the line reads right wherever the
        // catalogue's plural rules are not loaded.
        let rowCount = Int64(result.table.rowCount), columnCount = Int64(result.table.columnCount)
        let rows = rowCount == 1 ? String(localized: "\(rowCount) row") : String(localized: "\(rowCount) rows")
        let columns = columnCount == 1
            ? String(localized: "\(columnCount) column") : String(localized: "\(columnCount) columns")
        let format = result.table.firstRowIsHeader
            ? String(localized: "Table recognised · %@, %@ (including header) · %@")
            : String(localized: "Table recognised · %@, %@ · %@")
        return String(format: format, rows, columns, result.serviceName)
    }

    /// State 41 `edited`: 「已改 1 处。」. Singular and plural are separate keys, as in `status(for:)`.
    static func changedText(_ count: Int) -> String {
        let count = Int64(count)
        return count == 1 ? String(format: String(localized: "%lld cell changed."), count)
                          : String(format: String(localized: "%lld cells changed."), count)
    }

    /// A cell's position for assistive technology, counted from 1.
    static func cellLabel(row: Int, column: Int) -> String {
        String(format: String(localized: "Row %lld, column %lld"), Int64(row + 1), Int64(column + 1))
    }

    func update(_ result: RecognisedTableResult) {
        shown = result
        statusLabel.stringValue = Self.status(for: result)
        tableGrid.setAccessibilityLabel(Self.status(for: result))
        let table = result.table
        if cells.count != table.rowCount || cells.contains(where: { $0.count != table.columnCount }) {
            buildCells(table)
        }
        for (row, line) in cells.enumerated() {
            for (column, cell) in line.enumerated() {
                // The table changed the cell (Undo, Edit Markdown…); typing being composed is left alone.
                if !cell.hasMarkedText() { cell.setText(table.rows[row][column]) }
                cell.isChanged = result.edits.isChanged(row: row, column: column)
            }
        }
        tableGrid.relayout()
        let changed = result.changedCellCount
        changedLabel.isHidden = changed == 0
        changedLabel.stringValue = changed == 0 ? "" : Self.changedText(changed)
        copiedLabel.isHidden = !result.copied
        refreshUndo()
    }

    /// Commits every cell whose text is not the table's yet, ending an input method's composition the way AppKit
    /// does when editing ends (what the cell shows is kept). Runs before every button and menu item.
    func commitEditing() {
        for cell in cells.joined() { commit(cell) }
    }

    override func cancelOperation(_ sender: Any?) { closeButton.performClick(sender) }

    /// Keys typed in a cell belong to the cell (Return commits and goes down, Option-Return is a line break, Esc puts
    /// the committed text back or, with nothing to put back, closes the panel): AppKit offers a key press to key
    /// equivalents before the first responder's `keyDown`, so without this Copy Table's Return and Close's Esc would
    /// take them (#875 fix1, audit i875-r1 M1). While a cell has focus the panel's own key equivalents are skipped
    /// for keys without Command or Control (the only ones it has are those two); with Command or Control, and away
    /// from the cells, they are tried as before.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, firstResponder is TableCellEditor,
           event.modifierFlags.intersection([.command, .control]).isEmpty { return false }
        return super.performKeyEquivalent(with: event)
    }

    /// Every way the panel closes (Close, Esc, the title-bar button, ⌘W) runs `onClose` once (#874 fix1 WI-3).
    override func close() {
        let handler = onClose
        onClose = {}
        super.close()
        handler()
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(recogniseTextOnly(_:)): canRecogniseTextOnly()
        case #selector(copyMarkdown(_:)), #selector(copyForSpreadsheet(_:)), #selector(editMarkdown(_:)): shown != nil
        default: super.validateMenuItem(item)
        }
    }

    // MARK: - Actions

    @objc private func copyTable(_ sender: Any?) { commitEditing(); onCopy() }
    @objc private func closePanel(_ sender: Any?) { close() }
    @objc private func copyMarkdown(_ sender: Any?) { commitEditing(); onCopyMarkdown() }
    @objc private func copyForSpreadsheet(_ sender: Any?) { commitEditing(); onCopyForSpreadsheet() }
    @objc private func recogniseTextOnly(_ sender: Any?) { onRecogniseTextOnly() }

    /// Undo: typing not yet committed is taken back first; otherwise the last committed change.
    @objc private func undoLastChange(_ sender: Any?) {
        if let cell = cells.joined().first(where: isPending) {
            revert(cell)
            return
        }
        onUndo()
    }

    /// Edit Markdown…: a sheet with the edited table's Markdown; Apply replaces the cells only when the text reads
    /// back with the same rows and columns, otherwise a plain message says the table was kept.
    @objc private func editMarkdown(_ sender: Any?) {
        commitEditing()
        guard let markdown = markdownForEditing() else { return }
        let alert = Self.markdownEditorAlert(markdown)
        presentSheet(self, alert) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, let editor = Self.markdownEditor(of: alert) else { return }
            if self.onReplaceMarkdown(editor.string) == .notTheSameShape {
                self.presentSheet(self, Self.markdownRefusedAlert()) { _ in }
            }
        }
    }

    static func markdownEditorAlert(_ markdown: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Edit Markdown")
        alert.informativeText = String(localized: "Keep the same number of rows and columns and leave the header separator unchanged.")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 220))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let editor = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        editor.identifier = markdownEditorIdentifier
        configurePlainText(editor)
        editor.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.string = markdown
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.allowsUndo = true
        scroll.documentView = editor
        alert.accessoryView = scroll
        alert.addButton(withTitle: String(localized: "Apply"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = editor
        return alert
    }

    static func markdownEditor(of alert: NSAlert) -> NSTextView? {
        guard let editor = (alert.accessoryView as? NSScrollView)?.documentView as? NSTextView,
              editor.identifier == markdownEditorIdentifier else { return nil }
        return editor
    }

    static func markdownRefusedAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The table was not changed")
        alert.informativeText = String(localized: "The Markdown could not be applied. Keep the same number of rows and columns and leave the header separator unchanged.")
        alert.addButton(withTitle: String(localized: "OK"))
        return alert
    }

    /// Plain text exactly as typed: no rich text and none of the substitutions that would change a cell's text.
    static func configurePlainText(_ view: NSTextView) {
        view.isRichText = false
        view.importsGraphics = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
    }

    // MARK: - Cells

    private func buildCells(_ table: RecognisedTable) {
        let built = table.rows.enumerated().map { row, line in
            line.indices.map { column in
                let cell = TableCellEditor(row: row, column: column, header: table.firstRowIsHeader && row == 0)
                cell.setAccessibilityLabel(Self.cellLabel(row: row, column: column))
                cell.onKey = { [weak self] cell, key in self?.handle(key, in: cell) }
                cell.onFocus = { [weak self] cell, focused in
                    if !focused { self?.commit(cell) }
                    self?.tableGrid.needsDisplay = true
                }
                cell.onTextChange = { [weak self] _ in
                    self?.refreshUndo()
                    self?.tableGrid.relayout()
                }
                return cell
            }
        }
        tableGrid.setCells(built, header: table.firstRowIsHeader)
        // Keyboard: Copy Table, Close, More, Undo, then every cell in reading order, then back to Copy Table. The
        // cells are text views, so they take focus with or without Full Keyboard Access.
        let flat = built.flatMap { $0 }
        undoButton.nextKeyView = flat.first ?? copyButton
        for (index, cell) in flat.enumerated() {
            cell.nextKeyView = index + 1 < flat.count ? flat[index + 1] : copyButton
        }
    }

    private func modelText(_ cell: TableCellEditor) -> String? {
        guard let rows = shown?.table.rows, rows.indices.contains(cell.row),
              rows[cell.row].indices.contains(cell.column) else { return nil }
        return rows[cell.row][cell.column]
    }

    /// Typing in the cell that the table does not have yet (composing counts).
    private func isPending(_ cell: TableCellEditor) -> Bool {
        cell.hasMarkedText() || (modelText(cell).map { $0 != cell.string } ?? false)
    }

    private func endComposition(_ cell: TableCellEditor) {
        guard cell.hasMarkedText() else { return }
        cell.inputContext?.discardMarkedText()
        if cell.hasMarkedText() { cell.unmarkText() }
    }

    private func commit(_ cell: TableCellEditor) {
        endComposition(cell)
        guard let text = modelText(cell), text != cell.string else { return }
        onEditCell(cell.row, cell.column, cell.string)
    }

    private func revert(_ cell: TableCellEditor) {
        endComposition(cell)
        if let text = modelText(cell) { cell.setText(text) }
        tableGrid.relayout()
        refreshUndo()
    }

    private func refreshUndo() {
        undoButton.isEnabled = shown?.canUndo == true || cells.joined().contains(where: isPending)
    }

    private func handle(_ key: TableCellEditor.Key, in cell: TableCellEditor) {
        let flat = cells.flatMap { $0 }
        guard let index = flat.firstIndex(where: { $0 === cell }) else { return }
        switch key {
        case .next:
            commit(cell)
            if index + 1 < flat.count { _ = makeFirstResponder(flat[index + 1]) } else { selectNextKeyView(cell) }
        case .previous:
            commit(cell)
            if index > 0 { _ = makeFirstResponder(flat[index - 1]) } else { selectPreviousKeyView(cell) }
        case .down:
            commit(cell)
            if cell.row + 1 < cells.count { _ = makeFirstResponder(cells[cell.row + 1][cell.column]) }
        case .escape:
            if isPending(cell) { revert(cell) } else { cancelOperation(cell) }
        }
    }

    // MARK: - Layout (state 41 `.panel`)

    private func build(sourceImage: CGImage?) {
        let content = TablePanelContentView()
        contentView = content
        content.wantsLayer = true
        content.applyColours = { [weak self] in self?.applyColours() }
        content.didLayout = { [weak self] in self?.fitGrid() }

        // header { padding: 12px 16px } · .st muted 12px · .sp · 撤销 (.btn.small)
        label(statusLabel, color: DesignColor.textSecondary.nsColor)
        statusLabel.setAccessibilityIdentifier("table.result.status")
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button(undoButton, String(localized: "Undo"), key: "", action: #selector(undoLastChange(_:)))
        undoButton.controlSize = .small
        undoButton.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        undoButton.isEnabled = false
        undoButton.setAccessibilityIdentifier("table.result.undo")
        let headerRule = rule()
        // .hint { padding: 7px 16px; background: accent-soft; color: accent-text; 12px } · <b>已改 1 处。</b>
        hintBand.wantsLayer = true
        label(hintLabel, color: DesignColor.selectionText.nsColor)
        hintLabel.stringValue = String(localized: "Check the text and the rows and columns: click a cell to edit it.")
        label(changedLabel, color: DesignColor.selectionText.nsColor)
        changedLabel.font = NSFont.boldSystemFont(ofSize: DesignMetrics.font("uiSmall").pointSize)
        changedLabel.isHidden = true
        changedLabel.setAccessibilityIdentifier("table.result.changed")
        hintBand.addSubview(hintLabel)
        hintBand.addSubview(changedLabel)
        // .src { width 230; padding 12; background surface; border-right subtle } · small 原图 muted
        sourceColumn.wantsLayer = true
        label(sourceCaption, color: DesignColor.textSecondary.nsColor)
        sourceCaption.stringValue = String(localized: "Original")
        sourceImageView.imageScaling = .scaleProportionallyUpOrDown
        sourceImageView.imageAlignment = .alignTop
        sourceImageView.image = sourceImage.map { NSImage(cgImage: $0, size: .zero) }
        sourceImageView.setAccessibilityLabel(String(localized: "Original"))
        sourceColumn.addSubview(sourceCaption)
        sourceColumn.addSubview(sourceImageView)
        let sourceRule = rule()
        // .tbl { padding: 12px 14px; overflow: auto }
        tableGrid.setAccessibilityIdentifier("table.result.table")
        tableScroll.documentView = tableGrid
        tableScroll.hasVerticalScroller = true
        tableScroll.drawsBackground = false
        tableScroll.borderType = .noBorder
        let footerRule = rule()
        // footer { padding: 10px 16px; gap: 8px } · note muted 12px · 更多 ▾ · 拷贝表格 primary · 关闭
        label(footerNote, color: DesignColor.textSecondary.nsColor)
        footerNote.stringValue = String(localized: "Pasted into Word it is a complete table; pasted as plain text it is tab-separated text.")
        footerNote.lineBreakMode = .byTruncatingTail
        footerNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label(copiedLabel, color: DesignColor.textPrimary.nsColor)
        copiedLabel.stringValue = String(localized: "Table copied")
        copiedLabel.isHidden = true
        copiedLabel.setAccessibilityIdentifier("table.result.copied")
        buildMoreButton()
        button(copyButton, String(localized: "Copy Table"), key: "\r", action: #selector(copyTable(_:)))
        copyButton.setAccessibilityIdentifier("table.result.copy")
        button(closeButton, String(localized: "Close"), key: "\u{1b}", action: #selector(closePanel(_:)))
        closeButton.setAccessibilityIdentifier("table.result.close")

        for view in [statusLabel, undoButton, headerRule, hintBand, sourceColumn, sourceRule, tableScroll, footerRule,
                     footerNote, copiedLabel, moreButton, copyButton, closeButton] {
            content.addSubview(view)
        }
        for view in [statusLabel, undoButton, headerRule, hintBand, hintLabel, changedLabel, sourceColumn,
                     sourceCaption, sourceImageView, sourceRule, tableScroll, footerRule, footerNote, copiedLabel,
                     moreButton, copyButton, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let imageAspect = sourceImage.map { CGFloat($0.height) / CGFloat(max(1, $0.width)) } ?? 0
        let imageHeight = sourceImageView.heightAnchor.constraint(equalTo: sourceImageView.widthAnchor,
                                                                  multiplier: imageAspect)
        imageHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: undoButton.leadingAnchor, constant: -10),
            undoButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            undoButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            headerRule.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            headerRule.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerRule.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerRule.heightAnchor.constraint(equalToConstant: 1),
            hintBand.topAnchor.constraint(equalTo: headerRule.bottomAnchor),
            hintBand.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            hintBand.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hintLabel.topAnchor.constraint(equalTo: hintBand.topAnchor, constant: 7),
            hintLabel.bottomAnchor.constraint(equalTo: hintBand.bottomAnchor, constant: -7),
            hintLabel.leadingAnchor.constraint(equalTo: hintBand.leadingAnchor, constant: 16),
            changedLabel.leadingAnchor.constraint(equalTo: hintLabel.trailingAnchor, constant: 4),
            changedLabel.firstBaselineAnchor.constraint(equalTo: hintLabel.firstBaselineAnchor),
            changedLabel.trailingAnchor.constraint(lessThanOrEqualTo: hintBand.trailingAnchor, constant: -16),
            sourceColumn.topAnchor.constraint(equalTo: hintBand.bottomAnchor),
            sourceColumn.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sourceColumn.widthAnchor.constraint(equalToConstant: Self.sourceColumnWidth),
            sourceColumn.bottomAnchor.constraint(equalTo: footerRule.topAnchor),
            sourceCaption.topAnchor.constraint(equalTo: sourceColumn.topAnchor, constant: 12),
            sourceCaption.leadingAnchor.constraint(equalTo: sourceColumn.leadingAnchor, constant: 12),
            sourceImageView.topAnchor.constraint(equalTo: sourceCaption.bottomAnchor, constant: 6),
            sourceImageView.leadingAnchor.constraint(equalTo: sourceColumn.leadingAnchor, constant: 12),
            sourceImageView.trailingAnchor.constraint(equalTo: sourceColumn.trailingAnchor, constant: -12),
            sourceImageView.bottomAnchor.constraint(lessThanOrEqualTo: sourceColumn.bottomAnchor, constant: -12),
            imageHeight,
            sourceRule.topAnchor.constraint(equalTo: sourceColumn.topAnchor),
            sourceRule.bottomAnchor.constraint(equalTo: sourceColumn.bottomAnchor),
            sourceRule.trailingAnchor.constraint(equalTo: sourceColumn.trailingAnchor),
            sourceRule.widthAnchor.constraint(equalToConstant: 1),
            tableScroll.topAnchor.constraint(equalTo: hintBand.bottomAnchor),
            tableScroll.leadingAnchor.constraint(equalTo: sourceColumn.trailingAnchor),
            tableScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tableScroll.bottomAnchor.constraint(equalTo: footerRule.topAnchor),
            footerRule.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerRule.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerRule.heightAnchor.constraint(equalToConstant: 1),
            footerRule.bottomAnchor.constraint(equalTo: closeButton.topAnchor, constant: -10),
            closeButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            closeButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            copyButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            copyButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            moreButton.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -8),
            moreButton.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            copiedLabel.trailingAnchor.constraint(equalTo: moreButton.leadingAnchor, constant: -8),
            copiedLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            footerNote.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            footerNote.trailingAnchor.constraint(lessThanOrEqualTo: copiedLabel.leadingAnchor, constant: -8),
            footerNote.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
        ])
        copyButton.nextKeyView = closeButton
        closeButton.nextKeyView = moreButton
        moreButton.nextKeyView = undoButton
        undoButton.nextKeyView = copyButton
        initialFirstResponder = copyButton
        applyColours()
    }

    /// State 41 `more`: Copy Markdown, Copy for Spreadsheet, a rule, Edit Markdown…, a rule, Recognise Text Only
    /// (On-device). The last runs only on its own click and its help says it gives text, not a table.
    private func buildMoreButton() {
        moreButton.bezelStyle = .push
        moreButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        moreButton.setAccessibilityIdentifier("table.result.more")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: String(localized: "More"), action: nil, keyEquivalent: ""))
        @discardableResult func item(_ title: String, _ action: Selector, _ identifier: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.identifier = NSUserInterfaceItemIdentifier(identifier)
            menu.addItem(item)
            return item
        }
        item(String(localized: "Copy Markdown"), #selector(copyMarkdown(_:)), "table.result.more.copy-markdown")
        item(String(localized: "Copy for Spreadsheet (Tab-Separated Text Only)"), #selector(copyForSpreadsheet(_:)),
             "table.result.more.copy-spreadsheet")
        menu.addItem(.separator())
        item(String(localized: "Edit Markdown…"), #selector(editMarkdown(_:)), "table.result.more.edit-markdown")
        menu.addItem(.separator())
        let textOnly = item(String(localized: "Recognise Text Only (On-device)"), #selector(recogniseTextOnly(_:)),
                            "table.result.more.text-only")
        textOnly.toolTip = String(localized: "Recognise Text Only uses this Mac and returns text, not a table. Click it separately to run.")
        moreButton.menu = menu
    }

    /// The table takes the scroll view's width; its height follows its cells.
    private func fitGrid() {
        let size = tableScroll.contentView.bounds.size
        let changed = abs(tableGrid.frame.width - size.width) > 0.5 || abs(tableGrid.minimumHeight - size.height) > 0.5
        tableGrid.minimumHeight = size.height
        if changed { tableGrid.setFrameSize(NSSize(width: size.width, height: 0)) }
    }

    /// Layer colours resolved for the appearance the panel is shown in, again on every light/dark change while it is
    /// open (#874 fix1 WI-4); the text fields' colours are dynamic and follow by themselves.
    private func applyColours() {
        guard let content = contentView else { return }
        content.effectiveAppearance.performAsCurrentDrawingAppearance {
            content.layer?.backgroundColor = DesignColor.popoverBackground.nsColor.cgColor
            hintBand.layer?.backgroundColor = DesignColor.selectionFill.nsColor.cgColor
            sourceColumn.layer?.backgroundColor = DesignColor.sidebarBackground.nsColor.cgColor
            for rule in rules { rule.layer?.backgroundColor = DesignColor.dividerSubtle.nsColor.cgColor }
        }
        tableGrid.needsDisplay = true
    }

    private func label(_ field: NSTextField, color: NSColor) {
        field.font = DesignMetrics.font("uiSmall")
        field.textColor = color
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
    }

    private func button(_ button: NSButton, _ title: String, key: String, action: Selector) {
        button.title = title
        button.bezelStyle = .push
        button.keyEquivalent = key
        button.target = self
        button.action = action
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func rule() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        rules.append(view)
        return view
    }
}

/// One cell of the result table (#875): its own plain-text view, not the window's shared field editor, so typing,
/// an input method's marked text and the row and column position belong to the cell. Tab and Shift-Tab move between
/// cells, Return commits and goes to the cell below, Option-Return is a line break inside the cell, and Esc puts back
/// the committed text (or, with nothing to put back, closes the panel).
@MainActor final class TableCellEditor: NSTextView {
    enum Key { case next, previous, down, escape }

    let row: Int
    let column: Int
    /// The text differs from the recognised text (state 41 `td.fixed`).
    var isChanged = false {
        didSet {
            guard isChanged != oldValue else { return }
            applyAttributes()
            superview?.needsDisplay = true
        }
    }
    var onKey: @MainActor (TableCellEditor, Key) -> Void = { _, _ in }
    var onFocus: @MainActor (TableCellEditor, Bool) -> Void = { _, _ in }
    var onTextChange: @MainActor (TableCellEditor) -> Void = { _ in }
    /// The cell owns its text system: a text view made with a text container does not keep the storage alive.
    private let ownedStorage: NSTextStorage
    private let cellFont: NSFont
    private let paragraph: NSParagraphStyle
    static let padding = NSSize(width: 7, height: 5)

    init(row: Int, column: Int, header: Bool) {
        self.row = row
        self.column = column
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        ownedStorage = storage
        // State 41 `th, td { font-size: 12px }`, `th { font-weight: 600 }`, line height 1.2.
        cellFont = NSFont.systemFont(ofSize: 12, weight: header ? .semibold : .regular)
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.2
        paragraph = style
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 24), textContainer: container)
        RecognisedTablePanel.configurePlainText(self)
        isEditable = true
        isSelectable = true
        isFieldEditor = false
        allowsUndo = false
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = Self.padding
        defaultParagraphStyle = paragraph
        applyAttributes()
        setAccessibilityRowIndexRange(NSRange(location: row, length: 1))
        setAccessibilityColumnIndexRange(NSRange(location: column, length: 1))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The cell's own font. The storage's font at the first character can be a fallback face the text system picked
    /// for characters the system font lacks (Chinese), which is not the cell's font.
    override var font: NSFont? {
        get { cellFont }
        set { super.font = newValue }
    }

    /// Shows `text` (no change when it already does, so the insertion point stays).
    func setText(_ text: String) {
        guard string != text else { return }
        string = text
        applyAttributes()
    }

    override func insertTab(_ sender: Any?) { onKey(self, .next) }
    override func insertBacktab(_ sender: Any?) { onKey(self, .previous) }
    override func insertNewline(_ sender: Any?) { onKey(self, .down) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    override func cancelOperation(_ sender: Any?) { onKey(self, .escape) }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus(self, true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocus(self, false) }
        return resigned
    }

    override func didChangeText() {
        super.didChangeText()
        onTextChange(self)
    }

    /// The height the cell's text needs at `width`, padding included.
    func fittingHeight(width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        textContainer.containerSize = NSSize(width: max(1, width - 2 * Self.padding.width),
                                             height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        var used = layoutManager.usedRect(for: textContainer).height
        if used < 1 { used = layoutManager.defaultLineHeight(for: cellFont) }
        return ceil(used + 2 * Self.padding.height)
    }

    private func applyAttributes() {
        // `td.fixed { color: var(--color-running-text) }`.
        let colour = isChanged ? TableGridView.runningText : DesignColor.textPrimary.nsColor
        let attributes: [NSAttributedString.Key: Any] = [.font: cellFont, .foregroundColor: colour,
                                                         .paragraphStyle: paragraph]
        typingAttributes = attributes
        if !hasMarkedText(), ownedStorage.length > 0 {
            ownedStorage.setAttributes(attributes, range: NSRange(location: 0, length: ownedStorage.length))
        }
        insertionPointColor = DesignColor.textPrimary.nsColor
    }
}

/// The cells of the result table, laid out as state 41's `table` (1 px borders, cell padding 5 × 7, 12 pt, header
/// row semibold on the surface colour, a changed cell green, the cell being edited outlined). Flipped: row 0 is at
/// the top. Its height follows the cells at its width.
@MainActor final class TableGridView: NSView {
    private(set) var cells: [[TableCellEditor]] = []
    private var firstRowIsHeader = true
    /// At least the visible height of the scroll view, so the empty part below the table is part of the view.
    var minimumHeight: CGFloat = 0
    private var rowTops: [CGFloat] = []
    private var columnLefts: [CGFloat] = []
    /// `.tbl { padding: 12px 14px }`.
    static let inset = NSSize(width: 14, height: 12)
    /// `--color-running-fill` and `--color-running-text` (the same in light and dark). The running tokens have no
    /// native token (legacy exclusion in TOKEN_REGISTRY.json); the text panel's success mark uses the same value.
    static let runningFill = NSColor(srgbRed: 220.0 / 255, green: 252.0 / 255, blue: 231.0 / 255, alpha: 1)
    static let runningText = NSColor(srgbRed: 22.0 / 255, green: 163.0 / 255, blue: 74.0 / 255, alpha: 1)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setCells(_ cells: [[TableCellEditor]], header: Bool) {
        for cell in self.cells.joined() { cell.removeFromSuperview() }
        self.cells = cells
        firstRowIsHeader = header
        for cell in cells.joined() { addSubview(cell) }
        setAccessibilityRowCount(cells.count)
        setAccessibilityColumnCount(cells.first?.count ?? 0)
        setAccessibilityChildren(Array(cells.joined()))
        relayout()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: newSize.width, height: layoutCells(width: newSize.width)))
    }

    func relayout() { setFrameSize(frame.size) }

    /// Places the cells for `width` and returns the height they take.
    private func layoutCells(width: CGFloat) -> CGFloat {
        let columnCount = cells.first?.count ?? 0
        guard columnCount > 0 else { return minimumHeight }
        let available = max(CGFloat(columnCount) * 40, width - 2 * Self.inset.width)
        // Columns share the width by their longest cell, within limits, so a short column does not take as much
        // room as a long one.
        let weights = (0..<columnCount).map { column -> CGFloat in
            let longest = cells.map { $0.indices.contains(column) ? $0[column].string.count : 0 }.max() ?? 0
            return CGFloat(min(max(longest, 4), 40))
        }
        let total = weights.reduce(0, +)
        var lefts: [CGFloat] = [Self.inset.width]
        for weight in weights { lefts.append(lefts[lefts.count - 1] + (available * weight / total).rounded(.down)) }
        var tops: [CGFloat] = [Self.inset.height]
        for line in cells {
            let height = line.enumerated().map { column, cell in
                cell.fittingHeight(width: lefts[column + 1] - lefts[column])
            }.max() ?? 0
            tops.append(tops[tops.count - 1] + max(height, 22))
        }
        for (row, line) in cells.enumerated() {
            for (column, cell) in line.enumerated() {
                cell.frame = NSRect(x: lefts[column], y: tops[row], width: lefts[column + 1] - lefts[column],
                                    height: tops[row + 1] - tops[row])
            }
        }
        columnLefts = lefts
        rowTops = tops
        needsDisplay = true
        return max(minimumHeight, tops[tops.count - 1] + Self.inset.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard rowTops.count > 1, columnLefts.count > 1 else { return }
        let focused = window?.firstResponder as? TableCellEditor
        for (row, line) in cells.enumerated() {
            for cell in line {
                // `td.sel` accent-soft, `td.fixed` running fill, `th` surface.
                let fill: NSColor? = cell === focused ? DesignColor.selectionFill.nsColor
                    : cell.isChanged ? Self.runningFill
                    : firstRowIsHeader && row == 0 ? DesignColor.sidebarBackground.nsColor : nil
                if let fill { fill.setFill(); cell.frame.fill() }
            }
        }
        // `th, td { border: 1px solid var(--color-border) }`, collapsed.
        DesignColor.divider.nsColor.setFill()
        let left = columnLefts[0], right = columnLefts[columnLefts.count - 1]
        let top = rowTops[0], bottom = rowTops[rowTops.count - 1]
        for y in rowTops { NSRect(x: left, y: min(y, bottom - 1), width: right - left, height: 1).fill() }
        for x in columnLefts { NSRect(x: min(x, right - 1), y: top, width: 1, height: bottom - top).fill() }
        // `td.sel { outline: 2px solid var(--color-focus-ring); outline-offset: -2px }`.
        if let focused, focused.superview === self {
            DesignColor.focusRing.nsColor.setStroke()
            let outline = NSBezierPath(rect: focused.frame.insetBy(dx: 1, dy: 1))
            outline.lineWidth = 2
            outline.stroke()
        }
    }
}

/// The panel's content view: redraws the layer colours whenever its appearance changes, and fits the table to its
/// scroll view after every layout.
@MainActor private final class TablePanelContentView: NSView {
    var applyColours: () -> Void = {}
    var didLayout: () -> Void = {}
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { applyColours() }
    override func layout() {
        super.layout()
        didLayout()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
        needsDisplay = true
    }
}
