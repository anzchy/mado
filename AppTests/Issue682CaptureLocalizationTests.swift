import AppKit
import Testing

func captureCatalog(_ locale: String) throws -> [String: String] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("App/Resources/Localizable.xcstrings"))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let strings = try #require(json["strings"] as? [String: Any])
    var result: [String: String] = [:]
    for (key, value) in strings {
        guard let item = value as? [String: Any], let localizations = item["localizations"] as? [String: Any],
              let entry = localizations[locale] as? [String: Any],
              let unit = entry["stringUnit"] as? [String: Any], let text = unit["value"] as? String else { continue }
        result[key] = text
    }
    return result
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue682CaptureLabelsUseLocalizedValues() throws {
    let expected: [String: [String: String]] = [
        "en": ["Region Capture": "Region Capture", "Full Screen Capture": "Full Screen Capture"],
        "zh-Hans": ["Region Capture": "区域截图", "Full Screen Capture": "全屏截图"]
    ]
    for locale in ["en", "zh-Hans"] {
        let catalog = try captureCatalog(locale)
        let permissionNote = "macOS 15 and later ask again at times; choose Allow."
        let expectedNote = locale == "zh-Hans"
            ? "macOS 15 起，系统会不定期再问一次，选「允许」即可。"
            : permissionNote
        #expect(catalog[permissionNote] == expectedNote)
        for (key, value) in expected[locale]! { #expect(catalog[key] == value) }
        let bar = CaptureBarView(localize: { catalog[$0] ?? $0 }, captureAction: {})
        // #878: icon-only (state 37, owner variant A 2026-11-24): one bar width in every language; 333 since the
        // 「…」 button (#1012), was 297.
        #expect(bar.frame.width == 333)
        // #685: the grip is a drag handle, not a button (capture-bar.html:109).
        let grip = try #require(bar.subviews.first { $0.accessibilityIdentifier() == "capture.grip" })
        let collapse = try #require(bar.subviews.first { $0.accessibilityIdentifier() == "capture.collapse" } as? NSButton)
        #expect(grip.accessibilityLabel() == catalog["Drag Capture Bar"])
        #expect(collapse.accessibilityLabel() == catalog["Collapse to Menu Bar"])
        for id in ["capture.region", "capture.window", "capture.screen", "capture.text", "capture.table", "capture.mado"] {
            let button = try #require(bar.subviews.first { $0.accessibilityIdentifier() == id } as? NSButton)
            #expect(button.frame.width == 34)
            #expect(button.title.isEmpty)
        }
        #expect(collapse.frame.maxX == 293)
    }
}
