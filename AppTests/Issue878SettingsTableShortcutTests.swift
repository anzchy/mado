import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #878 WI-2: Settings › 截图 › 全局快捷键 (state 35, `design/prototypes/picsee-browser/states/settings.html`:183) has
// a 截图并识别表格 row between 截图并识别文字 and 显示 / 收起工具条. Its default is ⌃⌥5 (owner 2026-11-24 on #878),
// and it records, refuses, clears, restores and greys like the other rows.

private actor Bar878: CaptureBarPreferencePort {
    let enabled: Bool
    init(_ enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

private actor Shortcuts878: CaptureShortcutPreferencePort {
    var stored: CaptureShortcutBindings = .defaults
    func bindings() -> CaptureShortcutBindings { stored }
    func setBindings(_ bindings: CaptureShortcutBindings) { stored = bindings }
    func failures() -> [CaptureShortcutAction: CaptureKeyCombo] { [:] }
    func setFailures(_ failures: [CaptureShortcutAction: CaptureKeyCombo]) {}
}

private actor Folder878: CaptureFolderPreferencePort {
    func folderRecord() -> CaptureFolderRecord { .downloads }
    func setFolderRecord(_ record: CaptureFolderRecord) {}
}

private actor Login878: CaptureLoginItemPort {
    func status() -> CaptureLoginItemStatus { .notRegistered }
    func register() throws {}
    func unregister() {}
    func openLoginItemsSettings() {}
}

@MainActor private struct Fixture878 {
    let panel: SettingsPanelWindow
    let shortcuts = Shortcuts878()

    init(bar: Bool = true, localize: @escaping (String) -> String = { $0 }) {
        let preferences = InMemoryDisplayPreferencesStore()
        panel = SettingsPanelWindow(
            cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            appearanceAdapter: WindowAppearanceAdapter(preferencesStore: preferences),
            preferencesStore: preferences,
            defaults: UserDefaults(suiteName: "issue878-\(UUID().uuidString)")!,
            capturePreferences: Bar878(bar), captureLocalize: localize,
            captureShortcuts: shortcuts, captureFolder: Folder878(), captureLoginItem: Login878(),
            captureSignal: { _ in }, captureYieldActivation: { _ in })
        panel.select(.capture)
    }

    func view<T: NSView>(_ id: String, as type: T.Type = NSView.self) throws -> T {
        func walk(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == id { return view }
            for child in view.subviews { if let found = walk(child) { return found } }
            return nil
        }
        return try #require(panel.window.contentView.flatMap(walk) as? T, "no \(id)")
    }

    var table: CaptureShortcutField { get throws { try view("settings.capture.shortcut-table", as: CaptureShortcutField.self) } }
}

@MainActor private func eventually878(_ condition: () async -> Bool) async {
    for _ in 0..<200 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

private func key878(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue878SettingsHasTheTableRowBetweenTextAndToggleWithItsDefault(_ locale: String) async throws {
    let catalog = try captureCatalog(locale)
    let fixture = Fixture878(localize: { catalog[$0] ?? $0 })
    defer { fixture.panel.window.close() }
    let table = try fixture.table
    await eventually878 { table.isEnabled && table.title == "⌃⌥5" }
    #expect(table.title == "⌃⌥5")
    let name = try #require(catalog["Capture and Recognise Table"])
    #expect(locale != "zh-Hans" || name == "截图并识别表格")
    let label = try fixture.view("settings.capture.shortcut-label-table", as: NSTextField.self)
    #expect(label.stringValue == name)
    let width = (label.stringValue as NSString).size(withAttributes: [.font: label.font!]).width
    #expect(width <= label.frame.width)
    #expect(abs(label.frame.midY - table.frame.midY) <= 4)
    let shortcutFormat = try #require(catalog["%@ Shortcut"])
    #expect(table.accessibilityLabel() == String(format: shortcutFormat, name))
    // One 38-point row each: 截图并识别文字 above it, 显示 / 收起工具条 below it.
    let text = try fixture.view("settings.capture.shortcut-3", as: CaptureShortcutField.self)
    let toggle = try fixture.view("settings.capture.shortcut-4", as: CaptureShortcutField.self)
    #expect(text.frame.midY - table.frame.midY == 38)
    #expect(table.frame.midY - toggle.frame.midY == 38)
    #expect(table.frame.minX == text.frame.minX && table.frame.size == text.frame.size)
    // The hint and 恢复默认 stay under the last row.
    let restore = try fixture.view("settings.capture.shortcut-restore", as: NSButton.self)
    let hint = try fixture.view("settings.capture.system-shortcuts-hint", as: NSTextField.self)
    #expect(hint.frame.maxY <= toggle.frame.minY)
    #expect(restore.frame.maxY <= toggle.frame.minY)
    #expect(table.toolTip == catalog["Click, then press the new shortcut"])
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue964SystemShortcutHintFitsBesideOrAboveRestoreAtDefaultWidth(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let fixture = Fixture878(localize: { catalog[$0] ?? $0 })
    defer { fixture.panel.window.close() }
    #expect(fixture.panel.window.frame.width == 760)
    let hint = try fixture.view("settings.capture.system-shortcuts-hint", as: NSTextField.self)
    let restore = try fixture.view("settings.capture.shortcut-restore", as: NSButton.self)
    #expect(hint.stringValue == catalog["macOS ⌘⇧3 / ⌘⇧4 / ⌘⇧5 still work."])
    expectLayoutFits(layoutLabelMeasure(hint.stringValue, font: try #require(hint.font), frame: hint.frame.size),
                     view: hint, shown: hint.stringValue, locale: locale, test: "issue964-system-shortcuts-hint")
    let cellWidth = try #require(hint.cell).cellSize(forBounds: NSRect(x: 0, y: 0,
                                                                      width: .greatestFiniteMagnitude,
                                                                      height: hint.frame.height)).width
    #expect(cellWidth <= hint.frame.width, "\(locale) label cell must fit on its visible line")
    let sharesLine = hint.frame.minY < restore.frame.maxY && restore.frame.minY < hint.frame.maxY
    #expect(sharesLine == (locale == "zh-Hans"), "Chinese link stays inline; English link wraps below")
    #expect(!sharesLine || hint.frame.maxX + 6 <= restore.frame.minX,
            "\(locale) hint cell must clear Restore Defaults")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878TableRowRefusesTakenCombosRebindsClearsAndRestores() async throws {
    let fixture = Fixture878()
    defer { fixture.panel.window.close() }
    let table = try fixture.table
    let message = try fixture.view("settings.capture.shortcut-message-table", as: NSTextField.self)
    await eventually878 { table.isEnabled }
    table.performClick(nil)
    table.keyDown(with: key878(21, "4", [.control, .option]))
    await eventually878 { !message.stringValue.isEmpty }
    #expect(message.stringValue == "⌃⌥4 is already used by Capture and Recognise Text.")
    #expect(await fixture.shortcuts.stored == .defaults)
    // Another row refuses the table's combo by the table's name.
    let region = try fixture.view("settings.capture.shortcut-region", as: CaptureShortcutField.self)
    let regionMessage = try fixture.view("settings.capture.shortcut-message-0", as: NSTextField.self)
    region.performClick(nil)
    region.keyDown(with: key878(23, "5", [.control, .option]))
    await eventually878 { !regionMessage.stringValue.isEmpty }
    #expect(regionMessage.stringValue == "⌃⌥5 is already used by Capture and Recognise Table.")
    // Rebind to ⌃⌥T.
    table.performClick(nil)
    table.keyDown(with: key878(17, "t", [.control, .option]))
    await eventually878 { await fixture.shortcuts.stored[.recognizeTable]?.keyCode == 17 }
    #expect(await fixture.shortcuts.stored[.recognizeTable] == CaptureKeyCombo(keyCode: 17, key: "T", modifiers: [.control, .option]))
    await eventually878 { table.title == "⌃⌥T" && message.stringValue.isEmpty }
    #expect(message.stringValue.isEmpty)
    // Delete clears it.
    table.performClick(nil)
    table.keyDown(with: key878(51, "\u{7f}", []))
    await eventually878 { await fixture.shortcuts.stored[.recognizeTable] == nil }
    #expect(await fixture.shortcuts.stored[.recognizeTable] == nil)
    await eventually878 { table.title == "Not Set" }
    #expect(table.title == "Not Set")
    // 恢复默认 brings ⌃⌥5 back.
    try fixture.view("settings.capture.shortcut-restore", as: NSButton.self).performClick(nil)
    await eventually878 { await fixture.shortcuts.stored == .defaults && table.title == "⌃⌥5" }
    #expect(await fixture.shortcuts.stored[.recognizeTable] == CaptureShortcutBindings.defaults[.recognizeTable])
    #expect(table.title == "⌃⌥5")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878TableRowIsGreyedWhileTheCaptureBarIsOff() async throws {
    let fixture = Fixture878(bar: false)
    defer { fixture.panel.window.close() }
    let table = try fixture.table
    let region = try fixture.view("settings.capture.shortcut-region", as: CaptureShortcutField.self)
    await eventually878 { region.title == "⌃⌥1" }
    #expect(!table.isEnabled)
    #expect(table.alphaValue == 0.45)
    #expect(CaptureDeferredSettingsControls.barDependent.contains("settings.capture.shortcut-table"))
}
