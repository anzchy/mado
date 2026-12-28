import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #870 (EXT-06 T12, spec #866, state 35 settings.html as of PR #883): the 截图 page keeps one short hint per row;
// the owner allows two lines, and three for the English cloud hint (2026-11-29 fix1 decision).
// The long Capture Bar, Screen Recording and 文字识别 (Baidu) text moves to the help site (site/), reached by a
// 「了解更多 ↗」 link that hands the page to the default browser through the Settings URL-open seam. Measured at the
// Settings pane's only size (580 pt, it does not resize) with the real fonts, in both languages and appearances.

private actor BarOff870: CaptureBarPreferencePort {
    func isCaptureBarEnabled() -> Bool { false }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

@MainActor private final class Opened870 { var urls: [URL] = [] }

@MainActor private struct Fixture870 {
    let panel: SettingsPanelWindow
    let opened: Opened870

    init(_ locale: String, dark: Bool = false) throws {
        let catalog = try captureCatalog(locale)
        let opened = Opened870()
        let display = InMemoryDisplayPreferencesStore()
        panel = SettingsPanelWindow(
            cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            appearanceAdapter: WindowAppearanceAdapter(preferencesStore: display), preferencesStore: display,
            defaults: UserDefaults(suiteName: "issue870-\(UUID().uuidString)")!,
            capturePreferences: BarOff870(), captureLocalize: { catalog[$0] ?? $0 },
            cloudRecognition: .inMemory(),
            openURL: { opened.urls.append($0) })
        panel.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.select(.capture)
        self.opened = opened
    }

    func find(_ id: String) -> NSView? {
        func search(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == id { return view }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return panel.window.contentView.flatMap(search)
    }

    func view<T: NSView>(_ id: String, as type: T.Type = NSView.self) throws -> T {
        try #require(find(id) as? T, "\(id)")
    }

    func click(_ id: String) throws {
        let control = try view(id, as: NSControl.self)
        control.sendAction(control.action, to: control.target)
    }
}

/// Lines the label's text takes in its own frame width (the cell's own layout, so the drawing inset counts).
@MainActor private func lineCount(_ field: NSTextField) -> Int {
    let height = field.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.frame.width,
                                                        height: .greatestFiniteMagnitude)).height
    let line = NSLayoutManager().defaultLineHeight(for: field.font!)
    return Int((height / line).rounded())
}

/// The link sits beside the first line of its hint, inside the value column, and the hint is not clipped.
@MainActor private func expectLinkBesideHint(_ hint: NSTextField, _ link: NSButton, maxX: CGFloat, maxLines: Int,
                                             locale: String, test: String, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(hint.superview === link.superview, "\(locale) link and hint share a container", sourceLocation: sourceLocation)
    #expect(hint.frame.maxX + 6 <= link.frame.minX + 0.5, "\(locale) link starts after its hint", sourceLocation: sourceLocation)
    #expect(link.frame.maxX <= maxX + 0.5, "\(locale) link stays inside the value column", sourceLocation: sourceLocation)
    let firstLineTop = hint.superview!.isFlipped ? hint.frame.minY : hint.frame.maxY
    let linkTop = link.superview!.isFlipped ? link.frame.minY : link.frame.maxY
    #expect(abs(firstLineTop - linkTop) < 1.5, "\(locale) link is level with the hint's first line", sourceLocation: sourceLocation)
    let title = link.attributedTitle.size().width
    expectLayoutFits(layoutButtonMeasure(intrinsicWidth: link.intrinsicContentSize.width, textWidth: title,
                                         frame: link.frame.size),
                     view: link, shown: link.title, locale: locale, test: "\(test)-link", sourceLocation: sourceLocation)
    expectLayoutFits(layoutLabelMeasure(hint.stringValue, font: hint.font!, frame: hint.frame.size),
                     view: hint, shown: hint.stringValue, locale: locale, test: test, sourceLocation: sourceLocation)
    #expect(lineCount(hint) <= maxLines, "\(locale) \(hint.stringValue) takes \(lineCount(hint)) lines",
            sourceLocation: sourceLocation)
}

private let barHint = [
    "zh-Hans": "打开后，没有 Mado 窗口也能截图；第一次需要允许「录屏与系统录音」权限。",
    "en": "No Mado window needed; first allow Screen & System Audio Recording."
]
private let macOS15Hint = [
    "zh-Hans": "macOS 15 起，系统会不定期再问一次，选「允许」即可。",
    "en": "macOS 15 and later ask again at times; choose Allow."
]
private let keysHint = [
    "zh-Hans": "访问密钥保存在 macOS 钥匙串中。",
    "en": "Keys are kept in the macOS Keychain."
]
private let fallbackHint = [
    "zh-Hans": "没有访问密钥、离线或额度用完时，「识别文字」会改用本机识别并标明；「识别表格」只能用云识别。",
    "en": "No key, offline or out of quota? Text shows ‘On-device Recognition’. Tables need the cloud."
]
private let learnMore = ["zh-Hans": "了解更多 ↗", "en": "Learn More ↗"]

/// #966 fix1: state 35 starts hints in the value column; the owner permits two lines.
@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"], [false, true])
func issue966CaptureHintsStayInValueColumnAt760Points(_ locale: String, dark: Bool) throws {
    let f = try Fixture870(locale, dark: dark)
    defer { f.panel.window.close() }
    #expect(f.panel.window.frame.width == 760)
    let formX = try f.view("settings.capture.login").frame.minX
    let groupX = try f.view("settings.capture.table-host").frame.minX
    let cloudX = try f.view("settings.capture.cloud", as: NSView.self)
        .subviews.first { $0 is NSSwitch }!.frame.minX
    let ocrX = try f.view("settings.capture.ocr-api-key").frame.minX
    let hints: [(String, CGFloat)] = [
        ("settings.capture.login-hint", formX),
        ("settings.capture.filename-hint", formX),
        ("settings.capture.cloud-hint", cloudX),
        ("settings.capture.ocr-keys-hint", ocrX),
        ("settings.capture.ocr-fallback-hint", ocrX),
        ("settings.capture.table-key-hint", groupX),
        ("settings.capture.table-host-hint", groupX),
        ("settings.capture.table-test-hint", groupX),
        ("settings.capture.table-address-hint", groupX),
        ("settings.capture.table-model-hint", groupX),
        ("settings.capture.table-cost", groupX),
    ]
    for (id, expectedX) in hints {
        let hint = try f.view(id, as: NSTextField.self)
        #expect(abs(hint.frame.minX - expectedX) < 0.5, "\(locale) dark=\(dark) \(id) starts at \(hint.frame.minX), expected \(expectedX)")
        let maxLines = id == "settings.capture.cloud-hint" && locale == "en" ? 3 : 2
        #expect(lineCount(hint) <= maxLines,
                "\(locale) dark=\(dark) \(id): \(lineCount(hint)) lines in \(hint.frame.width) pt")
        expectLayoutFits(layoutLabelMeasure(hint.stringValue, font: hint.font!, frame: hint.frame.size),
                         view: hint, shown: hint.stringValue, locale: locale, test: "i966-fix1-\(id)")
        if id == "settings.capture.ocr-fallback-hint" {
            let fit = layoutLabelMeasure(hint.stringValue, font: hint.font!, frame: hint.frame.size)
            print("i971-fallback locale=\(locale) dark=\(dark) lines=\(lineCount(hint)) " +
                  "frame=\(hint.frame) font=\(hint.font!.fontName) required=\(fit.required) fits=\(fit.fits)")
        }
    }
    let fallback = try f.view("settings.capture.ocr-fallback-hint", as: NSTextField.self)
    #expect(fallback.stringValue == fallbackHint[locale], "\(locale) dark=\(dark) uses the approved fallback wording")
    #expect(fallback.accessibilityValue() as? String == fallback.stringValue,
            "\(locale) dark=\(dark) VoiceOver reads the full fallback hint")

    func apart(_ upper: String, _ lower: String) throws {
        let a = try f.view(upper), b = try f.view(lower)
        let parent = try #require(a.superview)
        let aRect = a.convert(a.bounds, to: parent)
        let bRect = b.convert(b.bounds, to: parent)
        #expect(!aRect.intersects(bRect), "\(locale) \(upper) overlaps \(lower)")
    }
    try apart("settings.capture.login-hint", "settings.capture.login-open-settings")
    try apart("settings.capture.login-hint", "settings.capture.login-retry")
    try apart("settings.capture.filename-hint", "settings.capture.after-save")
    try apart("settings.capture.table-host-hint", "settings.capture.table-test-hint")
    try apart("settings.capture.table-test-hint", "settings.capture.table-cost")
    let restore = try f.view("settings.capture.shortcut-restore")
    let system = try f.view("settings.capture.system-shortcuts-hint")
    let restoreOffset: CGFloat = locale == "zh-Hans" ? 2 : -16
    #expect(abs(restore.frame.minY - system.frame.minY - restoreOffset) < 0.5,
            "#964 restore row keeps its previous position")
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"], [false, true])
func issue870CaptureBarHintIsAtMostTwoLinesWithScreenRecordingHelpLink(_ locale: String, dark: Bool) throws {
    let f = try Fixture870(locale, dark: dark)
    defer { f.panel.window.close() }
    let hint = try f.view("settings.capture.privacy-hint", as: NSTextField.self)
    let link = try f.view("settings.capture.bar-learn", as: NSButton.self)
    #expect(hint.stringValue == barHint[locale])
    #expect(link.title == learnMore[locale])
    #expect(link.accessibilityRole() == .link)
    // Owner 2026-11-28: at most two lines, the link beside the first line, nothing clipped (state 35's zh sentence
    // is 409 pt in a 384 pt column).
    expectLinkBesideHint(hint, link, maxX: 554, maxLines: 2, locale: locale, test: "i870-bar-hint")
    // The 登录时启动 row below keeps its place: the hint does not run into it.
    let login = try f.view("settings.capture.login")
    #expect(hint.frame.minY >= login.frame.maxY + 4, "\(locale) bar hint overlaps 登录时启动")
    try f.click("settings.capture.bar-learn")
    #expect(f.opened.urls == [URL(string: "https://anzchy.github.io/mado/screen-recording.html")!])
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"], [false, true])
func issue870ScreenRecordingNoteIsOneLine(_ locale: String, dark: Bool) throws {
    let f = try Fixture870(locale, dark: dark)
    defer { f.panel.window.close() }
    let note = try f.view("settings.capture.permission-note", as: NSTextField.self)
    #expect(note.stringValue == macOS15Hint[locale])
    expectLayoutFits(layoutLabelMeasure(note.stringValue, font: note.font!, frame: NSSize(width: note.frame.width,
                                                                                            height: 18)),
                     view: note, shown: note.stringValue, locale: locale, test: "i870-macos15-note")
    #expect(lineCount(note) == 1, "\(locale) macOS 15 note takes \(lineCount(note)) lines")
    let status = try f.view("settings.capture.permission-status")
    let after = try f.view("settings.capture.heading-after")
    #expect(note.frame.maxY <= status.frame.minY + 0.5 && note.frame.minY > after.frame.maxY)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"], [false, true])
func issue870TextRecognitionKeepsOnlyShortLinesAndLinksBaiduHelp(_ locale: String, dark: Bool) throws {
    let f = try Fixture870(locale, dark: dark)
    defer { f.panel.window.close() }
    // The long disclosure, the Baidu product sentence and the terms link move to the help page.
    for id in ["settings.capture.ocr-hint", "settings.capture.ocr-product-hint", "settings.capture.ocr-terms"] {
        #expect(f.find(id) == nil, "\(id) is gone from Settings")
    }
    let group = try f.view("settings.capture.ocr")
    let hint = try f.view("settings.capture.ocr-keys-hint", as: NSTextField.self)
    let link = try f.view("settings.capture.ocr-learn", as: NSButton.self)
    #expect(hint.stringValue == keysHint[locale])
    #expect(link.title == learnMore[locale])
    #expect(link.accessibilityRole() == .link)
    expectLinkBesideHint(hint, link, maxX: group.frame.width, maxLines: 1, locale: locale, test: "i870-keys-hint")
    // Service row sits directly above the keys row now; nothing in the group overlaps.
    let service = try f.view("settings.capture.ocr-service")
    let api = try f.view("settings.capture.ocr-api-key")
    #expect(api.frame.minY - service.frame.maxY <= 12, "\(locale) keys row follows the service row")
    let visible = group.subviews.filter { !$0.isHidden && !($0 is NSBox) }
    for (index, a) in visible.enumerated() {
        for b in visible.dropFirst(index + 1) {
            #expect(!a.frame.intersects(b.frame), "\(a.accessibilityIdentifier()) overlaps \(b.accessibilityIdentifier())")
        }
    }
    try f.click("settings.capture.ocr-learn")
    #expect(f.opened.urls == [URL(string: "https://anzchy.github.io/mado/baidu-key.html")!])
}

/// AC 1: what left Settings is on the help page its link opens (site/ is the GitHub Pages source).
@MainActor @Test(.timeLimit(.minutes(3)))
func issue870RemovedDetailLivesOnTheLinkedHelpPages() throws {
    let site = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("site")
    func page(_ name: String) throws -> String {
        try String(contentsOf: site.appendingPathComponent(name), encoding: .utf8)
    }
    let recording = try page("screen-recording.html")
    for phrase in ["录屏与系统录音", "截图助手", "关闭", "macOS 15", "这是系统要求"] {
        #expect(recording.contains(phrase), "screen-recording.html says \(phrase)")
    }
    let baidu = try page("baidu-key.html")
    for phrase in ["实名认证", "中国大陆证件", "保存多久", "通用文字识别", "钥匙串",
                   "https://ai.baidu.com/ai-doc/REFERENCE/kk3dwjg7d"] {
        #expect(baidu.contains(phrase), "baidu-key.html says \(phrase)")
    }
    // English Settings links here too, so the page carries the same notes and steps in English (#870 fix1).
    for phrase in ["lang=\"en\"", "real-name verification", "mainland Chinese ID documents",
                   "How long Baidu keeps images", "General Text Recognition", "API Key", "Secret Key",
                   "Save to Keychain", "macOS Keychain", "Baidu Terms of Service"] {
        #expect(baidu.contains(phrase), "baidu-key.html says \(phrase) in English")
    }
    let cloud = try page("cloud-recognition.html")
    for phrase in ["识别文字", "识别表格", "同意", "本机识别"] {
        #expect(cloud.contains(phrase), "cloud-recognition.html says \(phrase)")
    }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1HelpDistinguishesHostConsentFromCaptureNotice() throws {
    let site = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("site/cloud-recognition.html")
    let cloud = try String(contentsOf: site, encoding: .utf8)
    #expect(cloud.contains("截图「识别文字」的额外告知写明接收方是百度") &&
            cloud.contains("The extra Capture notice names Baidu as the recipient"))
}

/// AC 3: the consent dialog, where the user decides, still carries ADR-019's Baidu disclosure and terms link.
@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"])
func issue870ConsentDialogStillCarriesTheBaiduDisclosure(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    var opened: [URL] = []
    let alert = CloudRecognitionSettingsGroup.consentAlert(localize: { catalog[$0] ?? $0 }, openURL: { opened.append($0) })
    let text = alert.informativeText
    if locale == "zh-Hans" {
        for phrase in ["百度", "实名认证", "中国大陆证件", "保存图片的期限", "服务条款"] { #expect(text.contains(phrase), "\(phrase)") }
    } else {
        for phrase in ["Baidu", "real-name verification", "mainland Chinese ID", "How long Baidu keeps images"] {
            #expect(text.contains(phrase), "\(phrase)")
        }
    }
    // The terms link left Settings, so the dialog's link is the in-app route to the terms: activate it and check
    // that it hands exactly the Baidu terms address to the injected opener.
    let link = try #require(alert.accessoryView as? NSButton)
    #expect(link.title == (locale == "zh-Hans" ? "百度服务条款" : "Baidu Terms of Service"))
    #expect(opened.isEmpty)
    link.sendAction(link.action, to: link.target)
    #expect(opened == [URL(string: "https://ai.baidu.com/ai-doc/REFERENCE/kk3dwjg7d")!])
}
