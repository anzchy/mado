import AppKit
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoMacUI
import MadoInfrastructure

// #1221 (P7-11, EDIT-07, EDIT-08; spec #1218): the 拷贝 Result HUD and the window's busy state in Annotate Mode.
// Matrix .claude/tdd-guardian/tests-20261225-i1221.md, cases C1–C17 (one per lifecycle row of the brief). Time comes from
// a hand-advanced clock and the slow copy from a render seam that suspends; no test waits real time for 0.3 s or 1.2 s.
// Every test uses the context's own named pasteboard, never `.general`.

/// The feedback clock, advanced by hand.
@MainActor final class Issue1221Clock: AnnotateFeedbackClock {
    private(set) var now: TimeInterval = 0
    private var scheduled: [(at: TimeInterval, timer: AnnotateFeedbackTimer, action: @MainActor () -> Void)] = []
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AnnotateFeedbackTimer {
        let timer = AnnotateFeedbackTimer()
        scheduled.append((now + seconds, timer, action))
        return timer
    }
    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while let next = scheduled.enumerated().filter({ $0.element.at <= end + 1e-9 }).min(by: { $0.element.at < $1.element.at }) {
            scheduled.remove(at: next.offset)
            now = max(now, next.element.at)
            if !next.element.timer.isCancelled { next.element.action() }
        }
        now = end
    }
}

/// The copy's render, held until the test lets it go.
@MainActor final class Issue1221Render {
    struct Call { let source: URL, marks: [AnnotationMark], crop: CGRect? }
    private(set) var calls: [Call] = []
    /// Counts results the window has handled: bumped on the turn after the seam returns, which is after the window's
    /// own code that runs straight on from the await.
    private(set) var handled = 0
    /// fix1 M2: renders whose task was cancelled while they waited.
    private(set) var cancelled = 0
    private var waiting: [CheckedContinuation<Result<CGImage, AnnotatedCopyError>, Never>] = []
    var seam: @MainActor (URL, [AnnotationMark], CGRect?) async -> Result<CGImage, AnnotatedCopyError> {
        { [self] source, marks, crop in
            calls.append(Call(source: source, marks: marks, crop: crop))
            let result = await withTaskCancellationHandler {
                await withCheckedContinuation { waiting.append($0) }
            } onCancel: {
                Task { @MainActor in self.cancelled += 1 }
            }
            Task { @MainActor in self.handled += 1 }
            return result
        }
    }
    var pending: Int { waiting.count }
    /// Lets the oldest render finish.
    func finish(_ result: Result<CGImage, AnnotatedCopyError>) {
        guard !waiting.isEmpty else { Issue.record("no render is waiting"); return }
        waiting.removeFirst().resume(returning: result)
    }
    func finishAll() { while !waiting.isEmpty { finish(.failure(.accessLost)) } }
}

/// The departure prompt and the failure alert, recorded with what the window showed when the alert came.
@MainActor final class Issue1221UI: AnnotateNativeUI {
    var answer: AnnotateLeaveChoice?
    var pending: (@MainActor (AnnotateLeaveChoice) -> Void)?
    var asked: [AnnotateLeaveReason] = []
    var failures: [AnnotatedCopyError] = []
    var saved: [URL] = []
    /// Whether a Result HUD and the spinner were showing when each failure alert came.
    var hudAtFailure: [Bool] = []
    var spinnerAtFailure: [Bool] = []
    weak var controller: CanvasWindowController?
    func askToLeave(_ prompt: EditDeparturePrompt, window: NSWindow?, answer reply: @escaping @MainActor (AnnotateLeaveChoice) -> Void) {
        asked.append(prompt.reason)
        if let answer { reply(answer) } else { pending = reply }
    }
    /// fix1 F1: holds the save panel open until `releasePanel` (which cancels it).
    var holdPanel = false
    private(set) var panelWaiting: CheckedContinuation<URL?, Never>?
    func chooseSaveLocation(folder: URL, name: String, type: UTType, window: NSWindow?) async -> URL? {
        guard holdPanel else { return nil }
        return await withCheckedContinuation { panelWaiting = $0 }
    }
    func releasePanel() {
        panelWaiting?.resume(returning: nil)
        panelWaiting = nil
    }
    func showSaved(_ url: URL, window: NSWindow?) { saved.append(url) }
    func showSaveFailure(_ error: AnnotatedCopyError, window: NSWindow?) {
        failures.append(error)
        let content = controller?.window?.contentView
        hudAtFailure.append(issue1221Views(AnnotateResultHUD.self, in: content).contains { $0.superview != nil })
        spinnerAtFailure.append((issue1221Views(AnnotateStripView.self, in: content).first?.button(.copy) as? NSButton)
            .map { $0.accessibilityLabel() != issue1221CopyName() } ?? false)
    }
    func regrantFolder(_ folder: URL, purpose: FolderRegrantPurpose, window: NSWindow?) async -> URL? { nil }
}

@MainActor func issue1221Views<T: NSView>(_ type: T.Type, in root: NSView?) -> [T] {
    guard let root else { return [] }
    func walk(_ view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(walk) }
    return walk(root)
}

@MainActor private func issue1221CopyName() -> String { String(localized: "Copy") }

/// A 4×4 opaque image the render seam returns.
func issue1221Image() throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    return try #require(context.makeImage())
}

private let copyAction = NSSelectorFromString("copy:")

struct Issue1221WaitError: Error, CustomStringConvertible { let description: String }

/// A wait for work this window starts at once (the seam is reached within a turn or two): 10 s of wall time, then the
/// test fails instead of sitting out its whole time limit.
@MainActor func issue1221Bounded(_ what: String, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out waiting: \(what)")
            throw Issue1221WaitError(description: "timed out waiting: \(what)")
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// One window in Annotate Mode with the clock, the held render, the write and the announcements replaced.
@MainActor final class Issue1221Window {
    let context: Issue690Context
    let controller: CanvasWindowController
    let clock = Issue1221Clock()
    let render = Issue1221Render()
    let ui = Issue1221UI()
    var announcements: [String] = []
    var writes = 0
    var writeSucceeds = true

    init(size: CGSize? = page39Size, grant: Bool = true) async throws {
        context = try await Issue690Context(size: size, grant: grant)
        controller = try await context.open()
        ui.controller = controller
        controller.annotateUI = ui
        controller.annotateFeedbackClock = clock
        controller.annotateCopyRender = render.seam
        // #1270: the controller outlives this helper (a copy can end after the test); a late call is ignored.
        controller.annotateAnnounce = { [weak self] message, _ in self?.announcements.append(message) }
        controller.annotateClipboardWrite = { [weak self] pasteboard, objects in
            guard let self else { return false }
            self.writes += 1
            guard self.writeSucceeds else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects(objects)
        }
        // #1237: the encode runs on the main actor here, so a result is written on the turn it is handled.
        controller.annotateCopyEncode = { image, limit in AnnotatedCopyClipboard.payload(for: image, limit: limit) }
        // A marker the copy replaces only after a successful write.
        context.pasteboard.clearContents()
        context.pasteboard.setString("before", forType: .string)
        controller.enterAnnotateMode()
    }

    func close() {
        ui.releasePanel()
        render.finishAll()
        context.close()
    }

    var strip: AnnotateStripView { get throws { try context.strip() } }
    var copyButton: NSButton { get throws { try strip.button(.copy) } }
    var hud: AnnotateResultHUD? { controller.annotateViews.resultHUD }
    var shownHUDs: [AnnotateResultHUD] { context.views(AnnotateResultHUD.self) }
    var busy: Bool { controller.annotateViews.busy != nil }
    var spinner: Bool { get throws { try copyButton.accessibilityLabel() != issue1221CopyName() } }
    var clipboardHasImage: Bool { context.pasteboard.canReadObject(forClasses: [NSImage.self], options: nil) }
    var clipboardMarker: String? { context.pasteboard.string(forType: .string) }

    /// Waits until the copy has reached the held render (`count` renders in all).
    func waitForRender(_ count: Int = 1) async throws {
        try await issue1221Bounded("render \(count) reached") { self.render.calls.count >= count && self.render.pending >= 1 }
    }
    /// Lets the oldest render finish and waits until the window has handled it.
    func finish(_ result: Result<CGImage, AnnotatedCopyError>) async throws {
        let before = render.handled
        render.finish(result)
        // A dropped result changes nothing visible, so wait on the seam's own count.
        try await issue1221Bounded("result handled") { self.render.handled > before }
    }
    func succeed() async throws { try await finish(.success(try issue1221Image())) }

    /// ⌘C and Edit › Copy: `copy:` from the first responder.
    func commandC() throws {
        let responder = try #require(controller.window?.firstResponder)
        #expect(responder.tryToPerform(copyAction, with: nil), "copy: reached a responder")
    }
    func clickCopy() throws { try copyButton.performClick(nil) }
    /// Edit › Copy: the menu's item (nil target, `copy:`) goes up the responder chain from the first responder.
    func editCopy() throws {
        func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        let main = try #require(NSApp.mainMenu)
        let item = try #require(all(main).first { $0.action == copyAction }, "Edit › Copy")
        #expect(item.target == nil)
        #expect(controller.validateMenuItem(item), "Edit › Copy is enabled")
        let responder = try #require(controller.window?.firstResponder)
        #expect(responder.tryToPerform(copyAction, with: item))
    }
}

@MainActor @Suite(.serialized) struct Issue1221CopyHUDTests {

    /// C1: 拷贝, ⌘C and Edit › Copy take one path: the clipboard is written, then the HUD shows for 1.2 s counted from
    /// the write; VoiceOver hears 「已拷贝」 once per success.
    @Test(.timeLimit(.minutes(3))) func issue1221ThreeEntriesWriteThenShowHUDFor1_2s() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        let entries: [(String, () throws -> Void)] = [("button", w.clickCopy), ("⌘C", w.commandC),
                                                      ("Edit › Copy", w.editCopy)]
        for (index, (name, entry)) in entries.enumerated() {
            try entry()
            try await w.waitForRender(index + 1)
            #expect(w.hud == nil || index > 0, "\(name): no HUD before the write")
            if index == 0 { #expect(w.clipboardMarker == "before", "\(name): clipboard untouched before the result") }
            w.clock.advance(0.1)
            try await w.succeed()
            #expect(w.clipboardHasImage, "\(name): the clipboard holds the image")
            let hud = try #require(w.hud, "\(name): the HUD shows after the write")
            #expect(hud.superview != nil && hud.kind == .copied)
            #expect(w.context.topLeft(hud) == CGRect(x: 534, y: 326, width: 148, height: 148), "\(name): \(w.context.topLeft(hud))")
            #expect(w.announcements.count == index + 1, "\(name): announced once")
            #expect(w.announcements.last == hud.title)
            #expect(["Copied", "已拷贝"].contains(hud.title))
            w.clock.advance(1.19)
            #expect(w.hud === hud, "\(name): still shown at 1.19 s after the write")
            w.clock.advance(0.02)
            #expect(w.hud == nil, "\(name): gone 1.2 s after the write")
            try await issue1221Bounded("\(name): the HUD left the window") { hud.superview == nil }
        }
        #expect(w.writes == 3 && w.ui.failures.isEmpty)
    }

    /// C2: a copy done within 0.3 s never shows the spinner; C3: a longer one shows it in 拷贝 until the end, named
    /// 「正在拷贝」/“Copying”, with no frame change.
    @Test(.timeLimit(.minutes(3))) func issue1221SpinnerOnlyPast0_3s() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        let strip = try w.strip
        let frames = AnnotateStripItem.allCases.map { strip.button($0).frame }, stripFrame = strip.frame
        // C2
        try w.clickCopy()
        try await w.waitForRender()
        w.clock.advance(0.29)
        #expect(try !w.spinner)
        try await w.succeed()
        w.clock.advance(1)
        #expect(try !w.spinner, "never, also after 0.3 s")
        #expect(w.controller.annotateViews.strip?.button(.copy).accessibilityLabel() == issue1221CopyName())
        // C3
        try w.clickCopy()
        try await w.waitForRender(2)
        w.clock.advance(0.3)
        #expect(try w.spinner, "past 0.3 s the spinner shows")
        #expect(["Copying", "正在拷贝"].contains(try w.copyButton.accessibilityLabel() ?? ""))
        #expect(AnnotateStripItem.allCases.map { strip.button($0).frame } == frames && strip.frame == stripFrame)
        w.clock.advance(5)
        #expect(try w.spinner, "until the end")
        try await w.succeed()
        #expect(try !w.spinner, "the button is restored")
        #expect(AnnotateStripItem.allCases.map { strip.button($0).frame } == frames && strip.frame == stripFrame)
    }

    /// C4: while copying, 拷贝, 存储, 完成, ⌘C, ⌘S and Esc are dropped from the click on (also before 0.3 s), not
    /// queued: no crop dropped, no prompt, no save, no second copy.
    @Test(.timeLimit(.minutes(3))) func issue1221DropsActionsWhileCopying() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.context.mark()
        try w.clickCopy()
        try await w.waitForRender()
        // Changing the tool and drawing a crop still work while copying.
        try w.context.key("c", code: 8)
        try w.context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        let pending = try #require(w.context.pendingCrop())
        let marks = w.context.marks()
        try w.clickCopy()
        try w.strip.button(.save).performClick(nil)
        try w.strip.button(.done).performClick(nil)
        try w.commandC()
        try w.context.perform("annotate.save.menu")
        w.controller.saveAnnotatedCopy()
        try w.context.escape()
        #expect(w.controller.routeAnnotateEscape(), "the menu's Esc is used up")
        #expect(w.context.pendingCrop() == pending && w.context.crop() == nil, "no crop applied or dropped")
        #expect(w.context.marks() == marks)
        #expect(w.ui.asked.isEmpty, "no prompt")
        #expect(w.controller.session.annotateMode?.isSaving == false && w.ui.saved.isEmpty, "no save")
        #expect(w.render.calls.count == 1, "no second copy, now or later")
        #expect(w.controller.session.isAnnotating)
        try await w.succeed()
        #expect(w.render.calls.count == 1 && w.ui.asked.isEmpty && w.ui.saved.isEmpty, "nothing was queued")
        // Once it has ended, the same actions work again.
        try w.context.escape()
        #expect(w.context.pendingCrop() == nil, "Esc drops the pending crop again")
    }

    /// C4 (typing): a click on 拷贝, 存储 or 完成 while copying commits no typed text.
    @Test(.timeLimit(.minutes(3))) func issue1221DroppedClicksCommitNoTypedText() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        try w.clickCopy()
        try await w.waitForRender()
        try w.context.key("t", code: 17)
        try w.context.click(CGPoint(x: 600, y: 400))
        try w.context.type("ab")
        let overlay = try w.context.overlay()
        #expect(overlay.isEditingText)
        for item in [AnnotateStripItem.copy, .save, .done] {
            try w.strip.button(item).performClick(nil)
            #expect(overlay.isEditingText && overlay.textEditor?.stringValue == "ab", "\(item) committed nothing")
        }
        #expect(w.context.marks().isEmpty && w.render.calls.count == 1 && w.ui.asked.isEmpty)
    }

    /// C5: drawing, editing, undo, redo, changing the tool and typing work while copying; the clipboard gets the marks
    /// and crop as they were at the click (a pending crop is applied at the click).
    @Test(.timeLimit(.minutes(3))) func issue1221EditsWhileCopyingUseTheClickSnapshot() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.context.mark(CGRect(x: 100, y: 100, width: 200, height: 200))
        try w.context.key("c", code: 8)
        try w.context.drag(from: CGPoint(x: 380, y: 180), to: CGPoint(x: 700, y: 600))
        let pending = try #require(w.context.pendingCrop())
        let marksAtClick = w.context.marks()
        try w.clickCopy()
        #expect(w.context.crop() == pending, "the click applied the pending crop")
        try await w.waitForRender()
        // Edits while copying.
        try w.context.key("r", code: 15)
        try w.context.drag(from: CGPoint(x: 500, y: 300), to: CGPoint(x: 600, y: 400))
        #expect(w.context.marks().count == 2)
        w.controller.undo(nil)
        #expect(w.context.marks().count == 1)
        w.controller.redo(nil)
        #expect(w.context.marks().count == 2)
        try w.context.key("t", code: 17)
        try w.context.click(CGPoint(x: 450, y: 250))
        try w.context.type("ab")
        try w.context.escape()
        #expect(w.context.marks().count == 3 && w.context.marks().last?.text == "ab", "typing committed with Esc")
        try await w.succeed()
        let call = try #require(w.render.calls.first)
        #expect(call.marks == marksAtClick, "the click's marks")
        #expect(call.crop == pending, "the click's crop")
        #expect(call.source == w.context.first)
        #expect(w.clipboardHasImage && w.hud != nil)
    }

    /// C6: while a text mark is typed, ⌘C goes to the text (it copies the selection), also while a copy runs; Esc keeps
    /// its meaning in the editor.
    @Test(.timeLimit(.minutes(3))) func issue1221TypingKeepsCommandCAndEsc() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        func copyTarget() throws -> NSResponder? {
            var responder = w.controller.window?.firstResponder
            while let r = responder, !r.responds(to: copyAction) { responder = r.nextResponder }
            return responder
        }
        try w.context.key("t", code: 17)
        try w.context.click(CGPoint(x: 600, y: 400))
        try w.context.type("ab")
        let editor = try #require(w.controller.window?.firstResponder as? NSTextView)
        #expect(try copyTarget() === editor, "⌘C copies the selected text")
        try w.context.escape()
        try w.clickCopy()
        try await w.waitForRender()
        try w.context.click(CGPoint(x: 650, y: 450))
        try w.context.type("cd")
        let editor2 = try #require(w.controller.window?.firstResponder as? NSTextView)
        #expect(try copyTarget() === editor2, "also while a copy runs")
        try w.context.escape()
        let overlay = try w.context.overlay()
        #expect(!overlay.isEditingText && w.context.marks().last?.text == "cd", "Esc ended the typing while copying")
        #expect(w.render.calls.count == 1)
    }

    /// C7: a failing render, or `writeObjects` returning false: the old HUD is removed and the button restored before
    /// the existing alert; never ✓; a failure before the write leaves the clipboard alone (OQ-1 .writeFailed, OQ-2).
    @Test(.timeLimit(.minutes(3))) func issue1221FailuresRemoveHUDRestoreButtonThenAlert() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        try w.clickCopy()
        try await w.waitForRender()
        try await w.succeed()
        #expect(w.hud != nil, "an old HUD is showing")
        w.context.pasteboard.clearContents()
        w.context.pasteboard.setString("before", forType: .string)
        // Render (access, decode or flatten) fails.
        for (index, error) in [AnnotatedCopyError.sourceMissing, .accessLost, .encodeFailed].enumerated() {
            try w.clickCopy()
            try await w.waitForRender(index + 2)
            w.clock.advance(0.5)
            try await w.finish(.failure(error))
            try await issue1221Bounded("alert \(error)") { w.ui.failures.count == index + 1 }
            // #1237: a copy never shows the text about a file; a failed encode says the copy's own text.
            #expect(w.ui.failures.last == (error == .encodeFailed ? .clipboardRefused : error))
            #expect(w.ui.hudAtFailure.last == false, "\(error): the old HUD is gone before the alert")
            #expect(w.ui.spinnerAtFailure.last == false, "\(error): the button is restored before the alert")
            #expect(w.hud == nil && w.shownHUDs.allSatisfy { $0.superview == nil }, "never ✓")
            #expect(w.clipboardMarker == "before" && !w.clipboardHasImage, "\(error): the clipboard is untouched")
            #expect(!w.busy)
        }
        // writeObjects refuses.
        w.writeSucceeds = false
        try w.clickCopy()
        try await w.waitForRender(5)
        try await w.succeed()
        try await issue1221Bounded("write failure alert") { w.ui.failures.count == 4 }
        #expect(w.ui.failures.last == .clipboardRefused, "#1237: the copy's own text (was OQ-1's closest reason)")
        #expect(w.hud == nil && w.announcements.count == 1, "no ✓ and no announcement for a refused write")
        #expect(try !w.spinner && !w.busy)
    }

    /// C8: closing the window or changing image while copying is not blocked: the unsaved prompt applies, then it
    /// leaves; the late result does not touch the clipboard, shows no HUD and no alert.
    @Test(.timeLimit(.minutes(3))) func issue1221CloseOrChangeImageWhileCopyingDropsTheResult() async throws {
        for reason in ["close", "change image"] {
            let w = try await Issue1221Window()
            defer { w.close() }
            w.context.mark()
            try w.clickCopy()
            try await w.waitForRender()
            w.clock.advance(0.5)
            w.ui.answer = .discard
            if reason == "close" {
                let window = try #require(w.controller.window)
                #expect(w.controller.windowShouldClose(window), "close is not blocked by the busy state")
            } else {
                var retried = false
                _ = w.controller.annotateAllowsImageChange { retried = true }
                #expect(retried, "the image change goes on after 不存储")
            }
            #expect(w.ui.asked.count == 1, "\(reason): the unsaved prompt applied")
            #expect(!w.controller.session.isAnnotating, "\(reason): it left")
            if reason == "close" { w.controller.window?.close() }
            try await w.succeed()
            #expect(w.writes == 0 && w.clipboardMarker == "before", "\(reason): the late result never touches the clipboard")
            #expect(w.hud == nil && w.shownHUDs.isEmpty, "\(reason): no HUD")
            #expect(w.ui.failures.isEmpty && w.announcements.isEmpty, "\(reason): no alert, no announcement")
            w.clock.advance(2)
            #expect(w.shownHUDs.isEmpty)
        }
    }

    /// C9: that prompt → 取消: still in Annotate, the copy finishes normally. C10: → 存储: saves and leaves; the copy
    /// result is dropped once the mode has ended.
    @Test(.timeLimit(.minutes(3))) func issue1221PromptCancelFinishesSaveDrops() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.context.mark()
        try w.clickCopy()
        try await w.waitForRender()
        w.ui.answer = nil
        let window = try #require(w.controller.window)
        #expect(!w.controller.windowShouldClose(window))
        let cancel = try #require(w.ui.pending)
        cancel(.cancel)
        #expect(w.controller.session.isAnnotating)
        try await w.succeed()
        #expect(w.clipboardHasImage && w.hud != nil, "C9: the copy finished normally")
        // C10
        w.context.pasteboard.clearContents()
        w.context.pasteboard.setString("before", forType: .string)
        w.clock.advance(2)
        try w.clickCopy()
        try await w.waitForRender(2)
        w.ui.pending = nil
        _ = w.controller.annotateAllowsImageChange {}
        let save = try #require(w.ui.pending)
        save(.save)
        try await waitUntil("saved and left", timeout: .seconds(60)) { !w.controller.session.isAnnotating }
        #expect(w.ui.saved.count == 1)
        let writes = w.writes
        try await w.succeed()
        #expect(w.writes == writes && w.clipboardMarker == "before", "C10: dropped once the mode ended")
        #expect(w.hud == nil && w.ui.failures.isEmpty)
    }

    /// C11: leaving and re-entering Annotate before the old copy ends: the old result is dropped and cannot end or alter
    /// the new session's busy state or HUD.
    @Test(.timeLimit(.minutes(3))) func issue1221ReenteredSessionIgnoresTheOldCopy() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        try w.clickCopy()
        try await w.waitForRender()
        w.controller.leaveAnnotateMode(.changeImage, proceed: {})
        #expect(!w.controller.session.isAnnotating)
        w.controller.enterAnnotateMode()
        #expect(!w.busy, "the new session starts idle")
        try w.clickCopy()
        try await w.waitForRender(2)
        try await w.succeed() // the old render
        #expect(w.busy, "the old result did not end the new copy")
        #expect(w.writes == 0 && w.hud == nil, "and wrote nothing")
        w.clock.advance(0.3)
        #expect(try w.spinner, "the new copy's spinner still comes")
        try await w.succeed()
        #expect(w.writes == 1 && w.hud != nil && !w.busy)
    }

    /// C12: copying again while the HUD shows replaces it with a full 1.2 s; the first timer cannot remove it.
    @Test(.timeLimit(.minutes(3))) func issue1221SecondCopyReplacesHUDWithAFullLifetime() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        try w.clickCopy()
        try await w.waitForRender()
        try await w.succeed()
        let first = try #require(w.hud)
        w.clock.advance(1.0)
        try w.clickCopy()
        try await w.waitForRender(2)
        try await w.succeed()
        let second = try #require(w.hud)
        #expect(second !== first && first.superview == nil, "replaced")
        #expect(w.shownHUDs.filter { $0.superview != nil }.count == 1)
        w.clock.advance(0.3) // the first HUD's 1.2 s has passed
        #expect(w.hud === second && second.superview != nil, "the first timer did not remove it")
        w.clock.advance(0.89)
        #expect(w.hud === second)
        w.clock.advance(0.02)
        #expect(w.hud == nil)
    }

    /// C13: leaving Annotate while the copied HUD shows removes it; C14: a mark change keeps it for its 1.2 s.
    @Test(.timeLimit(.minutes(3))) func issue1221HUDLeavesWithTheModeAndSurvivesMarkChanges() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        try w.clickCopy()
        try await w.waitForRender()
        try await w.succeed()
        let hud = try #require(w.hud)
        w.context.mark()
        w.controller.syncAnnotateUI()
        w.clock.advance(0.5)
        #expect(w.hud === hud && hud.superview != nil, "C14: a mark change keeps it")
        w.ui.answer = .discard
        try w.context.escape()
        #expect(!w.controller.session.isAnnotating)
        #expect(hud.superview == nil && w.hud == nil, "C13: leaving removes it")
        w.clock.advance(2)
        #expect(w.shownHUDs.isEmpty)
    }

    /// C15: shown or hidden, the HUD leaves the first responder alone; Esc and keys act as without it; a click goes
    /// through to the overlay.
    @Test(.timeLimit(.minutes(3))) func issue1221HUDLeavesFocusKeysAndClicksAlone() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        let window = try #require(w.controller.window)
        let responder = window.firstResponder
        try w.clickCopy()
        try await w.waitForRender()
        try await w.succeed()
        let hud = try #require(w.hud)
        #expect(window.firstResponder === responder, "shown: first responder unchanged")
        let centre = NSPoint(x: w.context.topLeft(hud).midX, y: w.context.topLeft(hud).midY)
        let content = w.context.content
        let point = content.isFlipped ? centre : NSPoint(x: centre.x, y: content.bounds.height - centre.y)
        let hit = content.hitTest(content.convert(point, to: content.superview))
        #expect(hit === (try w.context.overlay()), "a click through the HUD reaches the overlay: \(String(describing: hit))")
        // Esc with a pending crop drops the crop, as without the HUD.
        try w.context.key("c", code: 8)
        try w.context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        #expect(w.context.pendingCrop() != nil)
        try w.context.escape()
        #expect(w.context.pendingCrop() == nil && w.controller.session.isAnnotating)
        try w.context.key("r", code: 15)
        #expect(w.controller.session.annotateMode?.tool == .rectangle, "letters still choose tools")
        let before = window.firstResponder
        w.clock.advance(1.3)
        #expect(w.hud == nil && window.firstResponder === before, "hidden: first responder unchanged")
    }

    /// C16: two windows: busy state, HUD and timers are independent.
    @Test(.timeLimit(.minutes(3))) func issue1221TwoWindowsAreIndependent() async throws {
        let a = try await Issue1221Window()
        defer { a.close() }
        let b = try await Issue1221Window()
        defer { b.close() }
        try a.clickCopy()
        try await a.waitForRender()
        #expect(a.busy && !b.busy)
        try b.clickCopy()
        try await b.waitForRender()
        #expect(b.render.calls.count == 1, "B copies while A is busy")
        a.clock.advance(0.3)
        #expect(try a.spinner && !b.spinner)
        try await b.succeed()
        #expect(b.hud != nil && a.hud == nil && a.busy)
        a.clock.advance(5)
        #expect(b.hud != nil, "A's clock does not touch B's HUD")
        try await a.succeed()
        #expect(a.hud != nil && b.announcements.count == 1 && a.announcements.count == 1)
        b.clock.advance(1.3)
        #expect(b.hud == nil && a.hud != nil)
    }

    /// C17: the title fits on one line in both languages, measured at runtime; the HUD stays centred on resize and
    /// never overlaps the strip at the smallest window.
    @Test(.timeLimit(.minutes(3))) func issue1221HUDFitsBothLanguagesAndResizes() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        try w.clickCopy()
        try await w.waitForRender()
        try await w.succeed()
        let hud = try #require(w.hud)
        for language in ["en", "zh-Hans"] {
            let text = try issue690CatalogValue("Copied", language)
            let probe = AnnotateResultHUD(kind: .copied, title: text)
            w.context.content.addSubview(probe)
            probe.present(animated: false)
            w.context.content.layoutSubtreeIfNeeded()
            let field = try #require(probe.titleField)
            let font = try #require(field.font)
            let measure = layoutLabelMeasure(text, font: font, frame: field.frame.size)
            expectLayoutFits(measure, view: field, shown: text, locale: language, test: "issue1221HUDFitsBothLanguagesAndResizes")
            let line: CGFloat = (font.ascender - font.descender + font.leading).rounded(.up)
            #expect(measure.required.height <= line + 1, "\(language): one line (\(measure.required.height) vs \(line))")
            probe.removeFromSuperview()
        }
        let window = try #require(w.controller.window)
        window.setContentSize(NSSize(width: 1000, height: 600))
        w.context.content.layoutSubtreeIfNeeded()
        #expect(w.context.topLeft(hud) == CGRect(x: 394, y: 226, width: 148, height: 148), "\(w.context.topLeft(hud))")
        window.setContentSize(NSSize(width: 238, height: 168))
        w.context.content.layoutSubtreeIfNeeded()
        let size = w.context.content.bounds.size
        let strip = try w.context.topLeft(w.strip)
        #expect(!w.context.topLeft(hud).intersects(strip), "\(size): HUD \(w.context.topLeft(hud)) vs strip \(strip)")
    }
}
