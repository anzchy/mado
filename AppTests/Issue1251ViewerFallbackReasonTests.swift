import AppKit
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private actor I1251HTTP: HTTPTransport {
    var replies: [HTTPResponse]
    init(code: Int) {
        replies = [
            HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"TOKEN","expires_in":120}"#.utf8)),
            HTTPResponse(statusCode: 200, body: Data("{\"error_code\":\(code),\"error_msg\":\"failure\"}".utf8))
        ]
    }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        replies.removeFirst()
    }
}

private struct I1251Device: OnDeviceTextRecognitionProviding {
    func recognise(_ image: Data) async throws(TextRecognitionError) -> String { "local text" }
}
private struct I1251Options: CloudRecognitionSettings {
    func options() async -> CloudRecognitionOptions { .init(enabled: true, consent: .granted, online: true) }
}
private struct I1251Credentials: CloudCredentialStore {
    func credentials() async -> CloudCredentials? { .init(apiKey: "fake", secretKey: "fake") }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251RawBaiduCodesReachCorrectViewerLabels() async throws {
    let context = try #require(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    for (code, label) in [
        (6, "Baidu failed"), (17, "Baidu quota used up"), (18, "Baidu failed"),
        (19, "Baidu quota used up"), (100, "Baidu keys not valid"),
        (110, "Baidu keys not valid"), (111, "Baidu keys not valid"), (999, "Baidu failed")
    ] {
        let service = TextRecognitionService(onDevice: I1251Device(), settings: I1251Options(),
            credentialStore: I1251Credentials(), cloud: BaiduTextRecognitionProvider(transport: I1251HTTP(code: code)))
        let result = try await service.recognise(data as Data, intent: .explicit)
        #expect(result.engine == .onDevice)
        #expect(RecogniseTextEngineLabel.reason(result.fallbackReason) == label, "code \(code)")
    }
}

@MainActor private final class I1251Board: TextPasteboardWriting {
    @discardableResult func copy(_ text: String) -> Bool { true }
}

private actor I1251Gate {
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private func i1251Chinese(_ key: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("App/Resources/Localizable.xcstrings"))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let item = try #require((json["strings"] as? [String: Any])?[key] as? [String: Any])
    let zh = try #require((item["localizations"] as? [String: Any])?["zh-Hans"] as? [String: Any])
    return try #require((zh["stringUnit"] as? [String: Any])?["value"] as? String)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251SharedLabelsMatchApprovedCopy() throws {
    let rows: [(CloudFallbackReason, String, String)] = [
        (.quota, "Baidu quota used up", "百度额度已用完"),
        (.auth, "Baidu keys not valid", "百度密钥无效"),
        (.offline, "No network", "没有网络"),
        (.timeout, "Baidu timed out", "百度响应超时"),
        (.failure, "Baidu failed", "百度识别失败")
    ]
    for (reason, english, chinese) in rows {
        #expect(RecogniseTextEngineLabel.reason(reason) == english)
        #expect(try i1251Chinese(english) == chinese)
        #expect(RecogniseTextEngineLabel.text(engine: .onDevice, reason: reason) ==
                String(localized: "On-device Recognition") + " · " + english)
    }
    #expect(RecogniseTextEngineLabel.text(engine: .onDevice, reason: nil) == String(localized: "On-device Recognition"))
    #expect(RecogniseTextEngineLabel.text(engine: .cloud, reason: .quota) == String(localized: "Baidu Cloud Recognition"))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251ModelKeepsReasonForPanelAndClearsItForNewRunAndClose() async {
    let identity = UUID()
    let model = RecogniseTextModel(recognise: { data in
        TextRecognitionResult(text: "text", characterCount: 4, engine: .onDevice, isEmpty: false,
                              fallbackReason: data == Data([1]) ? .quota : .offline)
    }, pasteboard: I1251Board(), isCurrent: { $0 == identity })
    await model.start(Data([1]), identity: identity).value
    #expect(model.fallbackReason == .quota)
    model.openPanel()
    #expect(model.panelText == "text")
    #expect(model.fallbackReason == .quota)
    let next = model.start(Data([2]), identity: identity)
    #expect(model.fallbackReason == nil)
    await next.value
    #expect(model.fallbackReason == .offline)
    model.close()
    #expect(model.fallbackReason == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251LateResultCannotRestoreReasonAfterImageChangeCloseOrCancel() async {
    for mode in 0..<3 {
        let identity = UUID()
        var current = identity
        let gate = I1251Gate()
        let model = RecogniseTextModel(recognise: { _ in
            await gate.wait()
            return TextRecognitionResult(text: "late", characterCount: 4, engine: .onDevice,
                                         isEmpty: false, fallbackReason: .quota)
        }, pasteboard: I1251Board(), isCurrent: { $0 == current })
        let task = model.start(Data([1]), identity: identity)
        switch mode {
        case 0: current = UUID()
        case 1: model.close()
        default: task.cancel()
        }
        await gate.release()
        await task.value
        #expect(model.notice == nil)
        #expect(model.fallbackReason == nil)
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251NoticeAndPanelFitEveryReasonInBothAppearancesAndLanguages() throws {
    _ = NSApplication.shared
    let enEngine = "On-device Recognition"
    let zhEngine = try i1251Chinese(enEngine)
    for locale in ["en", "zh-Hans"] {
        for (enReason, zhReason) in [
            ("Baidu quota used up", "百度额度已用完"), ("Baidu keys not valid", "百度密钥无效"),
            ("No network", "没有网络"), ("Baidu timed out", "百度响应超时"),
            ("Baidu failed", "百度识别失败")
        ] {
            let engine = locale == "en" ? enEngine : zhEngine
            let reason = locale == "en" ? enReason : zhReason
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let overlay = RecogniseTextOverlay(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
                overlay.appearance = try #require(NSAppearance(named: appearance))
                overlay.showNotice(message: "Copied 12 characters", engine: engine, reason: reason,
                                   kind: .success, onOpen: {})
                overlay.layoutSubtreeIfNeeded()
                let notice = try #require(overlay.noticeView)
                #expect(notice.reasonLabel.stringValue == "· " + reason)
                #expect(notice.engineTag.frame.height == 18)
                #expect(notice.reasonLabel.font?.pointSize == 12)
                #expect(notice.reasonLabel.textColor == notice.messageLabel.textColor)
                #expect(notice.accessibilityLabel() == "Copied 12 characters · " + engine + " · " + reason)
                expectLayoutFits(layoutLabelMeasure(notice.reasonLabel.stringValue,
                    font: try #require(notice.reasonLabel.font), frame: notice.reasonLabel.frame.size),
                    view: notice.reasonLabel, shown: reason, locale: locale, test: "issue1251NoticeReason")
                overlay.frame.size.width = 238
                overlay.layoutSubtreeIfNeeded()
                #expect(notice.frame.width == 198)
                #expect(notice.reasonLabel.frame.maxX <= notice.bounds.maxX - 14)
                #expect(notice.engineTag.frame.maxX <= notice.bounds.maxX - 14)
                #expect(!notice.messageLabel.frame.intersects(notice.engineTag.frame))
                #expect(!notice.engineTag.frame.intersects(notice.reasonLabel.frame))
                expectLayoutFits(layoutLabelMeasure(notice.reasonLabel.stringValue,
                    font: try #require(notice.reasonLabel.font), frame: notice.reasonLabel.frame.size),
                    view: notice.reasonLabel, shown: reason, locale: locale, test: "issue1251CompactReason")
                overlay.showPanel(text: "text", engine: engine, reason: reason,
                                  onEdit: nil, onCopy: nil, onClose: nil)
                overlay.layoutSubtreeIfNeeded()
                let panel = try #require(overlay.panelView)
                #expect(panel.reasonLabel.stringValue == "· " + reason)
                #expect(!panel.reasonLabel.frame.intersects(panel.closeButton.frame))
                #expect(!panel.titleLabel.frame.intersects(panel.engineTag.frame))
                #expect(!panel.engineTag.frame.intersects(panel.reasonLabel.frame))
                #expect(!panel.reasonLabel.frame.intersects(panel.scrollView.frame))
                #expect(panel.reasonLabel.frame.maxX <= panel.bounds.maxX - 12)
                #expect(panel.accessibilityLabel() == String(localized: "Recognised Text") +
                        " · " + engine + " · " + reason)
                expectLayoutFits(layoutLabelMeasure(panel.reasonLabel.stringValue,
                    font: try #require(panel.reasonLabel.font), frame: panel.reasonLabel.frame.size),
                    view: panel.reasonLabel, shown: reason, locale: locale, test: "issue1251PanelReason")
            }
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251CompleteNoticeAndPanelCopyFitsWithLocalisedTitles() throws {
    _ = NSApplication.shared
    for locale in ["en", "zh-Hans"] {
        let engine = locale == "en" ? "On-device Recognition" : try i1251Chinese("On-device Recognition")
        let message = locale == "en" ? "Copied 12 characters" :
            try i1251Chinese("Copied %lld characters").replacingOccurrences(of: "%lld", with: "12")
        let title = locale == "en" ? "Recognised Text" : try i1251Chinese("Recognised Text")
        for reasonKey in ["Baidu quota used up", "Baidu keys not valid", "No network", "Baidu timed out", "Baidu failed"] {
            let reason = locale == "en" ? reasonKey : try i1251Chinese(reasonKey)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let overlay = RecogniseTextOverlay(frame: NSRect(x: 0, y: 0, width: 238, height: 440))
                overlay.appearance = try #require(NSAppearance(named: appearance))
                overlay.showNotice(message: message, engine: engine, reason: reason, kind: .success, onOpen: {})
                overlay.layoutSubtreeIfNeeded()
                let notice = try #require(overlay.noticeView)
                for label in [notice.messageLabel, notice.reasonLabel] {
                    expectLayoutFits(layoutLabelMeasure(label.stringValue, font: try #require(label.font),
                        frame: label.frame.size), view: label, shown: label.stringValue,
                        locale: locale, test: "issue1251CompleteNotice")
                }
                #expect(notice.engineTag.frame.maxX <= notice.bounds.maxX - 14)
                overlay.showPanel(text: "text", engine: engine, reason: reason,
                                  onEdit: nil, onCopy: nil, onClose: nil)
                let panel = try #require(overlay.panelView)
                panel.titleLabel.stringValue = title
                overlay.layoutSubtreeIfNeeded()
                for label in [panel.titleLabel, panel.reasonLabel] {
                    expectLayoutFits(layoutLabelMeasure(label.stringValue, font: try #require(label.font),
                        frame: label.frame.size), view: label, shown: label.stringValue,
                        locale: locale, test: "issue1251CompletePanel")
                }
                #expect(!panel.titleLabel.frame.intersects(panel.closeButton.frame))
            }
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251PanelHeaderFitsAtEveryReasonSwitchWidth() throws {
    _ = NSApplication.shared
    var combinations = Set<String>()
    for locale in ["en", "zh-Hans"] {
        let engine = locale == "en" ? "On-device Recognition" : try i1251Chinese("On-device Recognition")
        for reasonKey in ["Baidu quota used up", "Baidu keys not valid", "No network", "Baidu timed out", "Baidu failed"] {
            let reason = locale == "en" ? reasonKey : try i1251Chinese(reasonKey)
            let overlay = RecogniseTextOverlay(frame: NSRect(x: 0, y: 0, width: 420, height: 520))
            overlay.showPanel(text: "text", engine: engine, reason: reason,
                              onEdit: nil, onCopy: nil, onClose: nil, onRecogniseTable: {})
            let panel = try #require(overlay.panelView)
            let switchWidth = Int(ceil(12 + panel.engineTag.intrinsicContentSize.width + 12 + 8 +
                (reason as NSString).size(withAttributes: [.font: try #require(panel.reasonLabel.font)]).width + 4 + 12))
            var widths = Set([198, 200, 238, 259, 260, 261, 300, 380])
            widths.formUnion([switchWidth - 1, switchWidth, switchWidth + 1].filter { (198...380).contains($0) })
            for width in widths.sorted() {
                overlay.frame.size.width = CGFloat(width + 40)
                overlay.layoutSubtreeIfNeeded()
                let control = RecogniseTextOverlay(frame: overlay.frame)
                control.showPanel(text: "text", engine: engine, onEdit: nil, onCopy: nil,
                                  onClose: nil, onRecogniseTable: {})
                control.layoutSubtreeIfNeeded()
                let noReason = try #require(control.panelView)
                let stackedHeader = panel.usesStackedHeader(at: CGFloat(width))
                let stackedFooter = width < 260
                combinations.insert("\(stackedHeader)-\(stackedFooter)")
                #expect(panel.frame.width == CGFloat(width))
                #expect(panel.reasonLabel.frame.maxX <= panel.bounds.maxX - 12, "\(locale) \(reasonKey) \(width)")
                #expect(!panel.engineTag.frame.intersects(panel.reasonLabel.frame))
                #expect(!panel.reasonLabel.frame.intersects(panel.scrollView.frame))
                #expect(panel.scrollView.frame.height == 150)
                #expect(panel.copyButton.frame.height == 26)
                #expect(panel.recogniseTableButton.frame.height == 26)
                #expect(panel.frame.maxX <= overlay.bounds.maxX)
                #expect(panel.frame.height == 242 + (stackedHeader ? 78 : 26) + (stackedFooter ? 32 : 0))
                #expect(noReason.frame.height == (stackedFooter ? 300 : 242))
                #expect(panel.scrollView.frame.minY - panel.footerLabel.frame.maxY ==
                        noReason.scrollView.frame.minY - noReason.footerLabel.frame.maxY,
                        "editor/footer gap: \(locale) \(reasonKey) \(width)")
                let items: [(String, NSRect)] = [
                    ("title", panel.titleLabel.frame), ("tag", panel.engineTag.frame),
                    ("reason", panel.reasonLabel.frame), ("close", panel.closeButton.frame),
                    ("editor", panel.scrollView.frame), ("hint", panel.footerLabel.frame),
                    ("table", panel.recogniseTableButton.frame), ("copy", panel.copyButton.frame)
                ]
                for (index, item) in items.enumerated() {
                    #expect(panel.bounds.contains(item.1), "\(locale) \(reasonKey) \(width): \(item.0) outside panel")
                    for other in items.dropFirst(index + 1) {
                        #expect(!item.1.intersects(other.1),
                                "\(locale) \(reasonKey) \(width): \(item.0) overlaps \(other.0)")
                    }
                }
                let controlItems: [(String, NSRect)] = [
                    ("title", noReason.titleLabel.frame), ("tag", noReason.engineTag.frame),
                    ("close", noReason.closeButton.frame), ("editor", noReason.scrollView.frame),
                    ("hint", noReason.footerLabel.frame), ("table", noReason.recogniseTableButton.frame),
                    ("copy", noReason.copyButton.frame)
                ]
                for (index, item) in controlItems.enumerated() {
                    #expect(noReason.bounds.contains(item.1), "no reason \(locale) \(width): \(item.0) outside panel")
                    for other in controlItems.dropFirst(index + 1) {
                        #expect(!item.1.intersects(other.1),
                                "no reason \(locale) \(width): \(item.0) overlaps \(other.0)")
                    }
                }
                expectLayoutFits(layoutLabelMeasure(panel.reasonLabel.stringValue,
                    font: try #require(panel.reasonLabel.font), frame: panel.reasonLabel.frame.size),
                    view: panel.reasonLabel, shown: reason, locale: locale, test: "issue1251SwitchReason")
            }
        }
    }
    #expect(combinations == ["false-false", "false-true", "true-false", "true-true"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251PanelFitsRealWindowMinimumAndInspectorColumn() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 238, height: 520),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentMinSize = NSSize(width: 238, height: 340)
    let overlay = RecogniseTextOverlay(frame: window.contentView!.bounds)
    overlay.autoresizingMask = [.width, .height]
    window.contentView?.addSubview(overlay)
    overlay.showPanel(text: "text", engine: "On-device Recognition", reason: "Baidu keys not valid",
                      onEdit: nil, onCopy: {}, onClose: {})
    overlay.layoutSubtreeIfNeeded()
    let panel = try #require(overlay.panelView)
    #expect(panel.frame.width == 198)
    #expect(panel.reasonLabel.frame.maxX <= panel.bounds.maxX - 12)
    #expect(panel.frame.maxX <= overlay.bounds.maxX)
    window.setContentSize(NSSize(width: 800, height: 520))
    overlay.placement = { RecogniseTextPlacement(trailingEdge: 320, obstacles: []) }
    overlay.layoutSubtreeIfNeeded()
    #expect(panel.frame.width == 280)
    #expect(panel.frame.maxX <= 320 - 20)
    #expect(panel.reasonLabel.frame.maxX <= panel.bounds.maxX - 12)
    #expect(!panel.reasonLabel.frame.intersects(panel.scrollView.frame))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1251PanelAndNoticeAccessibilityExposeEachPhraseOnce() throws {
    _ = NSApplication.shared
    let overlay = RecogniseTextOverlay(frame: NSRect(x: 0, y: 0, width: 420, height: 520))
    overlay.showNotice(message: "Copied 12 characters", engine: "On-device Recognition",
                       reason: "Baidu failed", kind: .success, onOpen: {})
    let notice = try #require(overlay.noticeView)
    #expect(notice.accessibilityLabel() == "Copied 12 characters · On-device Recognition · Baidu failed")
    #expect(notice.accessibilityChildren()?.isEmpty == true)
    overlay.showPanel(text: "text", engine: "On-device Recognition", reason: "Baidu failed",
                      onEdit: nil, onCopy: {}, onClose: {}, onRecogniseTable: {})
    let panel = try #require(overlay.panelView)
    let exposed = (panel.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
    #expect(panel.accessibilityLabel() == "Recognised Text · On-device Recognition · Baidu failed")
    #expect(!exposed.contains { $0 === panel.titleLabel || $0 === panel.engineTag || $0 === panel.reasonLabel })
    #expect(exposed.contains { $0 === panel.scrollView })
    #expect(panel.scrollView.documentView === panel.textView)
    #expect(panel.textView.isAccessibilityElement())
    #expect(exposed.contains { $0 === panel.copyButton })
    #expect(exposed.contains { $0 === panel.recogniseTableButton })
    #expect(exposed.contains { $0 === panel.closeButton })
}
