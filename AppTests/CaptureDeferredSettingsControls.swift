import AppKit

/// The only disabled Settings controls owned by later Capture tickets.
@MainActor enum CaptureDeferredSettingsControls {
    /// Empty since #689 slice B made the 文字识别 controls live.
    static let tickets: [String: Int] = [:]

    /// Live controls that are greyed and not editable while the Capture Bar is off (grilling 5.2, #684, #685).
    static let barDependent: Set<String> = [
        "settings.capture.after-save", "settings.capture.after-copy", "settings.capture.login",
        "settings.capture.folder-change", "settings.capture.shortcut-region", "settings.capture.shortcut-1",
        "settings.capture.shortcut-2", "settings.capture.shortcut-3", "settings.capture.shortcut-4",
        "settings.capture.shortcut-table", "settings.capture.shortcut-restore",
    ]

    /// Live controls disabled until what they need is saved, each with the hint that says so (#1185, spec #1183: Test
    /// without saved Baidu keys, 「填写并保存 API Key 和 Secret Key 后可测试。」). Not 「即将推出」. Exempt only while
    /// that hint shows: with the keys saved, a disabled Test is unexpected (fix r1 oM3).
    static let preconditionDisabled: [String: String] = [
        "settings.capture.ocr-test": "settings.capture.ocr-test-hint",
    ]

    /// Every control in `controls` that may be disabled by the state it shows.
    static func stateDependent(_ controls: [NSControl]) -> Set<String> {
        barDependent.union(controls.compactMap { control in
            let id = control.accessibilityIdentifier()
            guard let hint = preconditionDisabled[id], let root = control.window?.contentView ?? control.superview,
                  let view = find(hint, in: root), !view.isHidden else { return nil }
            return id
        })
    }

    private static func find(_ id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        for child in view.subviews { if let found = find(id, in: child) { return found } }
        return nil
    }

    static func unexpectedDisabledIDs(_ controls: [NSControl]) -> [String] {
        let exempt = stateDependent(controls)
        return controls.filter { !$0.isEnabled }.compactMap { control in
            let id = control.accessibilityIdentifier()
            guard !id.isEmpty else { return "(unidentified disabled control)" }
            return tickets[id] == nil && !exempt.contains(id) ? id : nil
        }
    }
}
