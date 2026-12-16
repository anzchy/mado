import AppKit
import Testing
import MadoApplication

@MainActor private func issue1060SheetModel(_ format: ExportFormat = .jpeg) -> ExportOptionsModel {
    ExportOptionsModel(source: URL(fileURLWithPath: "/synthetic/image.heic"), recipe: .identity,
                       inspection: .init(defaultFormat: format,
                                         originalDimensions: .init(width: 4032, height: 3024)),
                       estimator: { _, _, _ in 1_234_567 })
}

@MainActor private func issue1060Sheet(_ model: ExportOptionsModel,
                                       submitted: @escaping (ExportSubmission) -> Void = { _ in },
                                       cancelled: @escaping () -> Void = {}) -> ExportOptionsSheet {
    ExportOptionsSheet(model: model, localize: { $0 }, onCancel: cancelled, onSubmit: submitted)
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct Issue1060ExportOptionsSheetTests {

@Test @MainActor func issue1060SheetCompiledExportSizeLabelMatchesApprovedCopy() throws {
    let appURL = Bundle(for: ExportOptionsSheet.self).bundleURL
        .deletingLastPathComponent().appendingPathComponent("Mado.app")
    let app = try #require(Bundle(url: appURL))
    for (locale, expected, globalSize) in [("en", "Size", "Size"), ("zh-Hans", "尺寸", "大小")] {
        let languageURL = try #require(app.url(forResource: locale, withExtension: "lproj"))
        let languageBundle = try #require(Bundle(url: languageURL))
        func compiled(_ key: String) -> String {
            languageBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        }
        #expect(compiled("Export Size") == expected)
        #expect(compiled("Size") == globalSize)
        let model = issue1060SheetModel()
        let sheet = ExportOptionsSheet(model: model, localize: { key in
            compiled(key == "Size" ? "Export Size" : key)
        }, onCancel: {}, onSubmit: { _ in })
        sheet.view.layoutSubtreeIfNeeded()
        #expect(sheet.sizeLabel.stringValue == expected)
        #expect(sheet.sizePopup.accessibilityLabel() == expected)
        expectLayoutFits(layoutLabelMeasure(sheet.sizeLabel.stringValue,
            font: sheet.sizeLabel.font ?? .systemFont(ofSize: 13), frame: sheet.sizeLabel.frame.size),
            view: sheet.sizeLabel, shown: sheet.sizeLabel.stringValue, locale: locale,
            test: "issue1060SheetCompiledExportSizeLabelMatchesApprovedCopy")
        model.close()
    }
}

@Test @MainActor func issue1060SheetShowsActualOptionsAndConditionalJPEGControls() throws {
    let model = issue1060SheetModel()
    let sheet = issue1060Sheet(model)
    _ = sheet.view
    #expect(sheet.formatPopup.numberOfItems == 2)
    #expect(sheet.formatPopup.indexOfSelectedItem == 0)
    #expect(sheet.sizePopup.numberOfItems == 4)
    #expect(sheet.sizePopup.titleOfSelectedItem?.contains("4032 × 3024") == true)
    #expect(sheet.qualitySlider.integerValue == 85)
    #expect(!sheet.qualityRow.isHidden)
    #expect(!sheet.estimateLabel.isHidden)
    #expect(sheet.metadataPopup.indexOfSelectedItem == 0)
    sheet.formatPopup.selectItem(at: 1)
    if let action = sheet.formatPopup.action {
        _ = NSApp.sendAction(action, to: sheet.formatPopup.target, from: sheet.formatPopup)
    }
    #expect(model.format == .png)
    #expect(sheet.qualityRow.isHidden)
    #expect(sheet.estimateLabel.isHidden)
    #expect(sheet.qualitySlider.window == nil || sheet.qualitySlider.isHiddenOrHasHiddenAncestor)
    model.close()
}

@Test @MainActor func issue1060SheetSubmitsCurrentPopupChoicesOnce() throws {
    let model = issue1060SheetModel()
    var submissions: [ExportSubmission] = []
    let sheet = issue1060Sheet(model, submitted: { submissions.append($0) })
    _ = sheet.view
    sheet.formatPopup.selectItem(at: 1)
    sheet.sizePopup.selectItem(at: 2)
    sheet.metadataPopup.selectItem(at: 2)
    sheet.qualitySlider.integerValue = 45
    sheet.submit()
    sheet.submit()
    #expect(submissions.count == 1)
    #expect(submissions.first?.options.format == .png)
    #expect(submissions.first?.options.size == .percent50)
    #expect(submissions.first?.options.metadata == .removeAll)
    #expect(submissions.first?.options.jpegQuality == 45)
}

@Test @MainActor func issue1060SheetCancelClosesOnlyItsModel() {
    let model = issue1060SheetModel()
    var cancelCount = 0
    var submitCount = 0
    let sheet = issue1060Sheet(model, submitted: { _ in submitCount += 1 },
                               cancelled: { cancelCount += 1 })
    _ = sheet.view
    sheet.cancel()
    sheet.submit()
    #expect(cancelCount == 1)
    #expect(submitCount == 0)
    #expect(model.estimate == .hidden)
}

@Test @MainActor func issue1060SheetMeasuresNativeRowsAndActions() {
    let model = issue1060SheetModel()
    let sheet = issue1060Sheet(model)
    let view = sheet.view
    #expect(view.frame.width == 456)
    #expect(sheet.formatPopup.frame.minX >= 24)
    #expect(sheet.metadataPopup.frame.maxX <= view.frame.width - 24)
    #expect(sheet.cancelButton.frame.height >= 28)
    #expect(sheet.exportButton.frame.height >= 28)
    #expect(sheet.exportButton.frame.minX - sheet.cancelButton.frame.maxX >= 8)
    #expect(sheet.formatPopup.frame.minY > sheet.sizePopup.frame.minY)
    #expect(sheet.sizePopup.frame.minY > sheet.qualityRow.frame.minY)
    #expect(sheet.qualityRow.frame.minY > sheet.metadataPopup.frame.minY)
    #expect(sheet.metadataPopup.frame.minY - sheet.exportButton.frame.maxY >= 24)
    print("i1060 native frames JPEG: content=\(view.frame) format=\(sheet.formatPopup.frame) size=\(sheet.sizePopup.frame) quality=\(sheet.qualityRow.frame) metadata=\(sheet.metadataPopup.frame) actions=\(sheet.exportButton.frame)")
    model.close()
}

@Test @MainActor func issue1060SheetBothLocalesAndAppearancesFitNativeControls() {
    let chinese: [String: String] = [
        "Export": "导出", "Format": "格式", "Size": "尺寸", "Original Size": "原始尺寸",
        "JPEG Quality": "JPEG 质量", "Metadata": "元数据",
        "Remove GPS, Keep Other Metadata": "去除 GPS，其余保留", "Keep All": "保留全部",
        "Remove All": "去除全部", "Cancel": "取消", "Export…": "导出…",
        "Estimated Size": "预计大小", "Estimating size…": "正在估算大小…",
        "Size estimate unavailable": "无法估算大小"
    ]
    for locale in ["en", "zh-Hans"] {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for format in [ExportFormat.jpeg, .png] {
                let model = issue1060SheetModel(format)
                let sheet = ExportOptionsSheet(model: model,
                    localize: { locale == "zh-Hans" ? (chinese[$0] ?? $0) : $0 },
                    onCancel: {}, onSubmit: { _ in })
                sheet.view.appearance = NSAppearance(named: appearance)
                sheet.view.layoutSubtreeIfNeeded()
                let labels = [sheet.titleLabel, sheet.formatLabel, sheet.sizeLabel,
                              sheet.metadataLabel] + (format == .jpeg ? [sheet.qualityLabel] : [])
                for label in labels {
                    expectLayoutFits(layoutLabelMeasure(label.stringValue,
                        font: label.font ?? .systemFont(ofSize: 13), frame: label.frame.size),
                        view: label, shown: label.stringValue, locale: locale,
                        test: "issue1060SheetBothLocalesAndAppearancesFitNativeControls")
                }
                for button in [sheet.cancelButton, sheet.exportButton] {
                    let font = button.font ?? .systemFont(ofSize: 13)
                    let textWidth = (button.title as NSString).size(withAttributes: [.font: font]).width
                    expectLayoutFits(layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                        textWidth: textWidth, frame: button.frame.size), view: button,
                        shown: button.title, locale: locale,
                        test: "issue1060SheetBothLocalesAndAppearancesFitNativeControls")
                }
                for popup in [sheet.sizePopup, sheet.metadataPopup] {
                    let font = popup.font ?? .systemFont(ofSize: 13)
                    for title in popup.itemTitles {
                        let width = (title as NSString).size(withAttributes: [.font: font]).width
                        expectLayoutFits(layoutButtonMeasure(intrinsicWidth: width + 24,
                            textWidth: width, frame: popup.frame.size), view: popup,
                            shown: title, locale: locale,
                            test: "issue1060SheetBothLocalesAndAppearancesFitNativeControls")
                    }
                }
                #expect(sheet.view.frame.width == 456)
                #expect(sheet.view.frame.height == (format == .jpeg ? 334 : 266))
                #expect(sheet.qualityRow.isHidden == (format == .png))
                #expect(sheet.formatPopup.nextKeyView === sheet.sizePopup)
                #expect(sheet.sizePopup.nextKeyView === (format == .jpeg ? sheet.qualitySlider : sheet.metadataPopup))
                #expect(sheet.metadataPopup.nextKeyView === sheet.cancelButton)
                #expect(sheet.cancelButton.nextKeyView === sheet.exportButton)
                #expect(sheet.formatPopup.accessibilityLabel() == (locale == "zh-Hans" ? "格式" : "Format"))
                print("i1060 native frames \(locale) \(appearance.rawValue) \(format): content=\(sheet.view.frame) metadata=\(sheet.metadataPopup.frame) actions=\(sheet.exportButton.frame)")
                model.close()
            }
        }
    }
}

@Test @MainActor func issue1060SheetBeginsWithFormatFocusAndRestoresPresenter() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 680),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let presenter = NSTextField(frame: NSRect(x: 20, y: 20, width: 120, height: 24))
    window.contentView?.addSubview(presenter)
    window.makeFirstResponder(presenter)
    let previousResponder = window.firstResponder
    let model = issue1060SheetModel()
    let sheet = issue1060Sheet(model)
    sheet.show(for: window)
    #expect(window.attachedSheet?.firstResponder === sheet.formatPopup)
    sheet.cancel()
    #expect(window.attachedSheet == nil)
    #expect(window.firstResponder === previousResponder)
}

@Test @MainActor func issue1060SheetClosesBeforeHostReceivesSubmission() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 680),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let model = issue1060SheetModel()
    var callbackSawClosedSheet = false
    let sheet = issue1060Sheet(model, submitted: { _ in
        callbackSawClosedSheet = window.attachedSheet == nil
    })
    sheet.show(for: window)
    #expect(window.attachedSheet != nil)
    sheet.submit()
    #expect(callbackSawClosedSheet)
    #expect(window.attachedSheet == nil)
}

@Test @MainActor func issue1060SheetEstimateUsesActualResultAndNeverInventsUnavailableBytes() async {
    let model = issue1060SheetModel()
    let sheet = issue1060Sheet(model)
    _ = sheet.view
    for _ in 0..<1000 where model.estimate != .bytes(1_234_567) { await Task.yield() }
    sheet.refresh()
    #expect(sheet.estimateLabel.stringValue.contains("1.2"))
    model.chooseFormat(.png)
    sheet.refresh()
    #expect(sheet.estimateLabel.isHidden)
    #expect(sheet.estimateLabel.stringValue.isEmpty)
    model.close()

    enum Failed: Error { case estimate }
    let unavailable = ExportOptionsModel(source: URL(fileURLWithPath: "/synthetic/failed.jpg"),
        recipe: .identity, inspection: .init(defaultFormat: .jpeg,
        originalDimensions: .init(width: 10, height: 10)),
        estimator: { _, _, _ in throw Failed.estimate })
    let failedSheet = issue1060Sheet(unavailable)
    _ = failedSheet.view
    for _ in 0..<1000 where unavailable.estimate != .unavailable { await Task.yield() }
    failedSheet.refresh()
    #expect(failedSheet.estimateLabel.stringValue == "Size estimate unavailable")
    unavailable.close()
}
}
