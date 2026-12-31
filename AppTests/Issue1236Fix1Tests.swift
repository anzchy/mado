import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1236 fix1 (P7-11, EDIT-07, EDIT-08; audit r1 F1, M1). The shared departure prompt over an unsaved rotation while
// the window is in Annotate Mode with no unsaved marks.
// F1: while the prompt or its 保存副本 is up, nothing changes the marks or the tool: not the redaction options (both
//     segments, the slider, the link) and not a mark's accessibility actions (select, press, Delete). The options and
//     the strip's Undo, Redo, 拷贝 and 存储 look disabled meanwhile. After the save fails they all work again.
// M1: a successful 保存副本 shows the viewer's 「已存储为」 bar as before #1236 (the mode was left before the copy was
//     written): with the real in-window feedback, the bar is up when the image change's open starts and when the
//     window closes; one bar, for the written copy.

private enum Issue1236Fix1Leave: CaseIterable { case close, changeImage }

@MainActor private func issue1236Fix1Elements(_ overlay: AnnotationOverlayView) -> [NSAccessibilityElement] {
    (overlay.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
}

/// Annotate Mode with the redaction tool over an unsaved quarter turn and one saved, selected mosaic redaction.
@MainActor private final class Issue1236Fix1Window {
    let w: Issue1221Window
    var controller: CanvasWindowController { w.controller }
    var context: Issue690Context { w.context }
    var results: [SaveEditedCopyResult] = []

    init() async throws {
        w = try await Issue1221Window()
        let controller = w.controller
        controller.editedCopyFeedback = { [weak self] in self?.results.append($0) }
        controller.leaveAnnotateMode(.escape, proceed: {})
        try #require(!controller.session.isAnnotating)
        controller.rotate(.right, actionName: "Rotate Right")
        controller.enterAnnotateMode()
        try #require(controller.session.isAnnotating)
        controller.session.selectAnnotateTool(.redact)
        controller.session.addAnnotationMark(.redaction(rect: CGRect(x: 40, y: 40, width: 120, height: 80),
                                                        style: .mosaic(strength: 24)))
        controller.syncAnnotateUI()
        // The redaction is saved (⌘S through the save seam), so the departure asks only about the rotation.
        let saved = w.context.file("a-annotated.png")
        controller.annotateSaveRun = { _ in .saved(saved) }
        controller.saveAnnotatedCopy()
        try await waitUntil("the redaction is saved", timeout: .seconds(30)) {
            controller.session.annotateMode?.isSaving == false && controller.annotateSaveTask == nil
                && controller.session.annotateMode?.needsPrompt == false
        }
        controller.session.selectAnnotationMark(0)
        controller.syncAnnotateUI()
        try #require(controller.editRecipeUnsaved)
        try #require(controller.session.annotateMode?.selectedMark == 0)
        try #require(try options().isHidden == false, "the redaction options are shown")
    }

    func close() { w.close() }

    var marks: [AnnotationMark] { controller.session.annotateMode?.document.marks ?? [] }
    func options() throws -> AnnotateRedactionOptionsView {
        try #require(context.views(AnnotateRedactionOptionsView.self).first, "the redaction options")
    }
    func element(_ index: Int) throws -> NSAccessibilityElement {
        try #require(issue1236Fix1Elements(try context.overlay()).dropFirst(index).first, "mark \(index)'s element")
    }

    func startLeave(_ leave: Issue1236Fix1Leave) throws {
        w.ui.answer = nil
        w.ui.pending = nil
        switch leave {
        case .close: #expect(!controller.windowShouldClose(try #require(controller.window)), "the prompt holds the close")
        case .changeImage: controller.openInput([context.second])
        }
        #expect(w.ui.pending != nil, "\(leave): the shared prompt is open")
    }
    func answerSave() throws {
        let reply = try #require(w.ui.pending)
        w.ui.pending = nil
        reply(.save)
    }

    /// Every redaction option and every accessibility action of mark 0.
    func useEveryControl() throws {
        let options = try options()
        options.solidButton.performClick(nil)
        options.mosaicButton.performClick(nil)
        options.slider.integerValue = 40
        if let action = options.slider.action { _ = NSApp.sendAction(action, to: options.slider.target, from: options.slider) }
        _ = options.textView(options.hintView, clickedOnLink: "mado-annotate:solid", at: 0)
        let mark = try element(0)
        mark.setAccessibilitySelected(false)
        _ = mark.accessibilityPerformPress()
        _ = try element(0).accessibilityCustomActions()?.first?.handler?()
    }
    /// The options and the strip's Undo, Redo, 拷贝 and 存储 (the controls with a disabled look).
    func controlsEnabled() throws -> [Bool] {
        let options = try options(), strip = try context.strip()
        return [options.solidButton.isEnabled, options.mosaicButton.isEnabled, options.slider.isEnabled]
            + (try [AnnotateStripItem.undo, .copy, .save].map { try strip.button($0).isEnabled })
    }
}

/// The 「已存储为」 bars on the window when the image change's open starts or the window closes.
@MainActor private final class Issue1236Fix1Bars {
    let context: Issue690Context
    var shown: [String]?
    init(_ context: Issue690Context) { self.context = context }
    func record() { shown = context.views(AnnotateSaveConfirmationView.self).map(\.fileName) }
}

@MainActor @Suite(.serialized) struct Issue1236Fix1Tests {
    /// F1: a held 保存副本 with a selected redaction: no option or accessibility action changes the marks, the
    /// selection or the tool, and they look disabled; after the save fails each works again.
    @Test(.timeLimit(.minutes(5))) func issue1236Fix1HeldSaveIgnoresRedactionOptionsAndMarkActions() async throws {
        for leave in Issue1236Fix1Leave.allCases {
            let what = "\(leave)"
            let t = try await Issue1236Fix1Window()
            defer { t.close() }
            let controller = t.controller
            let hold = Issue1065Hold()
            controller.editedCopyWriterHook = { step, _ in
                if step == .move {
                    await hold.wait()
                    throw ExportWriteError.diskFull
                }
            }
            let before = t.marks
            #expect(try t.controlsEnabled() == Array(repeating: true, count: 6), "\(what): usable before the leave")
            try t.startLeave(leave)
            try t.answerSave()
            try await waitUntil("\(what): departure save held", timeout: .seconds(30)) { await hold.entered }
            #expect(controller.session.isAnnotating, "\(what): Annotate Mode holds while the save runs")
            #expect(try t.controlsEnabled() == Array(repeating: false, count: 6), "\(what): they look disabled")
            try t.useEveryControl()
            #expect(t.marks == before, "\(what): no option or action changed the marks: \(t.marks)")
            #expect(controller.session.annotateMode?.selectedMark == 0, "\(what): the selection stayed")
            #expect(controller.session.annotateMode?.tool == .redact, "\(what): the tool stayed")
            #expect(controller.session.annotateMode?.document.canUndo == true
                    && controller.session.annotateMode?.document.hasUnsavedMarks == false, "\(what): nothing to undo added")

            await hold.release()
            try await waitUntil("\(what): departure ended", timeout: .seconds(60)) {
                !controller.departureAlertShown && controller.editedCopyTask == nil
            }
            #expect(t.results == [.failed(.write(.diskFull))], "\(what): \(t.results)")
            #expect(controller.session.isAnnotating, "\(what): still in Annotate Mode after the failure")
            #expect(try t.controlsEnabled() == Array(repeating: true, count: 6), "\(what): usable again")
            // Each works again.
            let options = try t.options()
            options.solidButton.performClick(nil)
            #expect(t.marks.first?.redaction == .solid, "\(what): 实色块 restyles the redaction")
            options.mosaicButton.performClick(nil)
            #expect({ if case .mosaic? = t.marks.first?.redaction { true } else { false } }(), "\(what): 马赛克 restyles it back")
            options.slider.integerValue = 40
            if let action = options.slider.action { _ = NSApp.sendAction(action, to: options.slider.target, from: options.slider) }
            #expect(t.marks.first?.redaction == .mosaic(strength: 40), "\(what): the slider sets the strength")
            _ = options.textView(options.hintView, clickedOnLink: "mado-annotate:solid", at: 0)
            #expect(t.marks.first?.redaction == .solid, "\(what): the link restyles it")
            try t.element(0).setAccessibilitySelected(false)
            #expect(controller.session.annotateMode?.selectedMark == nil, "\(what): accessibility deselects")
            _ = try t.element(0).accessibilityPerformPress()
            #expect(controller.session.annotateMode?.selectedMark == 0, "\(what): accessibility press selects")
            #expect(try t.element(0).accessibilityCustomActions()?.first?.handler?() == true)
            #expect(t.marks.isEmpty, "\(what): accessibility Delete deletes the mark")
        }
    }

    /// M1: with the window's own feedback, a successful 保存副本 shows the viewer's 「已存储为」 bar for the copy
    /// before the image change's open starts, and before the window closes: one bar.
    @Test(.timeLimit(.minutes(5))) func issue1236Fix1SuccessfulSaveShowsTheViewerSavedBar() async throws {
        for leave in Issue1236Fix1Leave.allCases {
            let what = "\(leave)"
            let context = try await Issue690Context(size: page39Size)
            defer { context.close() }
            let controller = try await context.open(fakeUI: false)
            controller.rotate(.right, actionName: "Rotate Right")
            controller.enterAnnotateMode()
            try #require(controller.session.isAnnotating)
            controller.session.selectAnnotateTool(.arrow)
            controller.syncAnnotateUI()
            try #require(controller.editRecipeUnsaved && controller.editedCopyFeedback == nil)
            let bars = Issue1236Fix1Bars(context)
            let second = context.second.lastPathComponent
            controller.inputProbeHold = { url in
                if url.lastPathComponent == second { await bars.record() }
            }
            var closes = 0
            let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                  object: controller.window, queue: nil) { _ in
                MainActor.assumeIsolated { closes += 1; bars.record() }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            switch leave {
            case .close: #expect(!controller.windowShouldClose(try #require(controller.window)), "the prompt holds the close")
            case .changeImage: controller.openInput([context.second])
            }
            try #require(context.alerts.count == 1, "\(what): the shared prompt is open")
            context.answerAlert(.save)
            switch leave {
            case .close: try await waitUntil("\(what): the window closed", timeout: .seconds(60)) { closes == 1 }
            case .changeImage:
                try await waitUntil("\(what): b.png shown", timeout: .seconds(60)) {
                    controller.session.imageStatus == .showing && issue1065Showing(context, context.second)
                }
            }
            #expect(context.exists("a-edited.png"), "\(what): the copy was written")
            #expect(!controller.session.isAnnotating, "\(what): Annotate Mode ended")
            #expect(bars.shown == ["a-edited.png"], "\(what): one 「已存储为」 bar for the copy: \(String(describing: bars.shown))")
        }
    }
}
