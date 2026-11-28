import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #877 WI-2: Set Up (state 41 `setup`) opens Settings at 截图 › 表格识别, and Open Settings (state 41 `off`) at the
// 云识别 group with the Allow Cloud Recognition switch. The window has its own fixed size, so nothing here depends on
// the screen; the panel is never made key.

private actor OffBar877: CaptureBarPreferencePort {
    func isCaptureBarEnabled() -> Bool { false }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

@MainActor private func panel877(_ locale: String) throws -> SettingsPanelWindow {
    _ = NSApplication.shared
    let catalog = try captureCatalog(locale)
    let display = InMemoryDisplayPreferencesStore()
    return SettingsPanelWindow(
        cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        appearanceAdapter: WindowAppearanceAdapter(preferencesStore: display), preferencesStore: display,
        defaults: UserDefaults(suiteName: "issue877-\(UUID().uuidString)")!,
        capturePreferences: OffBar877(), captureLocalize: { catalog[$0] ?? $0 })
}

@MainActor private func view877(_ id: String, in root: NSView?) throws -> NSView {
    func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    return try #require(root.flatMap { all($0).first { $0.accessibilityIdentifier() == id } }, "no \(id)")
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue877RevealScrollsTheScreenshotsSectionToTheGroupItOpensFor(_ locale: String) throws {
    for (group, id) in [(SettingsCaptureGroup.tableRecognition, "settings.capture.table"),
                        (SettingsCaptureGroup.cloudRecognition, "settings.capture.cloud")] {
        let panel = try panel877(locale)
        defer { panel.window.close() }
        panel.select(.general)
        let root = panel.window.contentView
        let scroll = try #require(try view877("settings.capture.scroll", in: root) as? NSScrollView)
        let target = try view877(id, in: root)
        let form = try #require(scroll.documentView)
        #expect(target.superview === form, "\(id) sits in the Screenshots form")
        // Opened at the top, the Screenshots section does not show the group's heading.
        panel.select(.capture)
        #expect(!scroll.documentVisibleRect.contains(NSPoint(x: target.frame.midX, y: target.frame.maxY - 12)),
                "\(locale) \(id): precondition, the group starts below the visible area")
        panel.select(.general)

        panel.reveal(group)
        #expect(panel.selectedSection == .capture, "\(locale) \(id)")
        #expect(!scroll.superview!.isHiddenOrHasHiddenAncestor, "\(locale) \(id): the Screenshots pane shows")
        let visible = scroll.documentVisibleRect
        let bottom = max(0, form.frame.height - visible.height)
        // The group's top is the visible top, unless the form ends first; then the form's end is the visible end.
        let expectedMinY = min(max(0, target.frame.maxY - visible.height), bottom)
        #expect(abs(visible.minY - expectedMinY) < 1, "\(locale) \(id): \(visible) for \(target.frame)")
        #expect(visible.contains(NSPoint(x: target.frame.midX, y: target.frame.maxY - 12)),
                "\(locale) \(id): the group's heading is in view")
        #expect(visible.minY < bottom - 0.5, "\(locale) \(id): the view moved off the top of the form")
    }
}
