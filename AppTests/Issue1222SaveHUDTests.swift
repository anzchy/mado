import AppKit
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoMacUI
import MadoInfrastructure

// #1222 (P7-11, EDIT-08, EDIT-07; spec #1218): the 存储 Result HUD for every Annotated Copy save (in Annotate Mode and on
// the viewer after a save that left it) and the save's busy state. Matrix .claude/tdd-guardian/tests-20261225-i1222.md
// (S1–S28) plus the spec adversary's gaps (attack-20261225-i1222.md). Time comes from #1221's hand clock; slow saves from
// a save-run seam that suspends; real files in a temporary folder where the written name matters; the Finder reveal is
// recorded and the pasteboard is the context's own.

/// The save, held until the test lets it go.
@MainActor final class Issue1222Save {
    private(set) var calls: [AnnotateSaveRequest] = []
    /// Bumped on the turn after the seam returns, after the window's own code that runs straight on from the await.
    private(set) var handled = 0
    private var waiting: [CheckedContinuation<AnnotateSaveResult, Never>] = []
    /// Runs inside the seam before it suspends: a system panel the save waits on.
    var inside: (@MainActor () async -> Void)?
    var seam: @MainActor (AnnotateSaveRequest) async -> AnnotateSaveResult {
        { [self] request in
            calls.append(request)
            if let inside { await inside() }
            let result = await withCheckedContinuation { waiting.append($0) }
            Task { @MainActor in self.handled += 1 }
            return result
        }
    }
    var pending: Int { waiting.count }
    func finish(_ result: AnnotateSaveResult) {
        guard !waiting.isEmpty else { Issue.record("no save is waiting"); return }
        waiting.removeFirst().resume(returning: result)
    }
    func finishAll() { while !waiting.isEmpty { finish(.panelCancelled) } }
}

/// The departure prompt, the panels and the alerts, recorded with what the window showed when the alert came.
@MainActor final class Issue1222UI: AnnotateNativeUI {
    var answer: AnnotateLeaveChoice?
    var pending: (@MainActor (AnnotateLeaveChoice) -> Void)?
    var asked: [AnnotateLeaveReason] = []
    /// `annotatedCopySaved`: an Annotated Copy was written (the HUD's own path).
    var copySaved: [URL] = []
    /// `showSaved`: the old surface (the top bar and its announcement); an Annotated Copy save never reaches it.
    var otherSaved: [URL] = []
    var failures: [AnnotatedCopyError] = []
    var hudAtFailure: [Bool] = []
    var spinnerAtFailure: [Bool] = []
    var panelChoice: URL?
    var holdPanel = false
    private(set) var panelRequests: [String] = []
    private(set) var regrantRequests = 0
    private var panelWaiting: CheckedContinuation<URL?, Never>?
    var panelOpen: Bool { panelWaiting != nil }
    weak var controller: CanvasWindowController?

    func askToLeave(_ prompt: EditDeparturePrompt, window: NSWindow?, answer reply: @escaping @MainActor (AnnotateLeaveChoice) -> Void) {
        asked.append(prompt.reason)
        if let answer { reply(answer) } else { pending = reply }
    }
    func chooseSaveLocation(folder: URL, name: String, type: UTType, window: NSWindow?) async -> URL? {
        panelRequests.append(name)
        guard holdPanel else { return panelChoice }
        return await withCheckedContinuation { panelWaiting = $0 }
    }
    func releasePanel(_ url: URL?) {
        panelWaiting?.resume(returning: url)
        panelWaiting = nil
    }
    func showSaved(_ url: URL, window: NSWindow?) { otherSaved.append(url) }
    func annotatedCopySaved(_ url: URL, window: NSWindow?) { copySaved.append(url) }
    func showSaveFailure(_ error: AnnotatedCopyError, window: NSWindow?) {
        failures.append(error)
        let content = controller?.window?.contentView
        hudAtFailure.append(issue1221Views(AnnotateResultHUD.self, in: content).contains { $0.superview != nil })
        spinnerAtFailure.append((issue1221Views(AnnotateStripView.self, in: content).first?.button(.save) as? NSButton)
            .map { $0.accessibilityLabel() == String(localized: "Saving") } ?? false)
    }
    func regrantFolder(_ folder: URL, purpose: FolderRegrantPurpose, window: NSWindow?) async -> URL? {
        regrantRequests += 1
        return nil
    }
}

/// One window in Annotate Mode with the clock, the held save and copy, the reveal and the announcements replaced.
@MainActor final class Issue1222Window {
    let context: Issue690Context
    let controller: CanvasWindowController
    let clock = Issue1221Clock()
    let saves = Issue1222Save()
    let render = Issue1221Render()
    let ui = Issue1222UI()
    var announcements: [String] = []
    var revealed: [URL] = []

    /// `seam: false` keeps the real save (plan, write, panels) so the written name is the real one.
    init(existing: [String] = [], grant: Bool = true, seam: Bool = true) async throws {
        context = try await Issue690Context(size: page39Size, existing: existing, grant: grant)
        controller = try await context.open()
        ui.controller = controller
        controller.annotateUI = ui
        controller.annotateFeedbackClock = clock
        controller.annotateCopyRender = render.seam
        if seam { controller.annotateSaveRun = saves.seam }
        // #1270: the controller outlives this helper (a save can end after the test); a late call is ignored.
        controller.annotateAnnounce = { [weak self] message, _ in self?.announcements.append(message) }
        controller.annotateRevealInFinder = { [weak self] in self?.revealed.append($0) }
        controller.annotateClipboardWrite = { pasteboard, objects in
            pasteboard.clearContents()
            return pasteboard.writeObjects(objects)
        }
        // #1237: the encode runs on the main actor here, so a result is written on the turn it is handled.
        controller.annotateCopyEncode = { image, limit in AnnotatedCopyClipboard.payload(for: image, limit: limit) }
        controller.enterAnnotateMode()
        controller.window?.makeFirstResponder(controller.canvas)
    }

    func close() {
        ui.answer = .discard
        ui.releasePanel(nil)
        saves.finishAll()
        render.finishAll()
        context.close()
    }

    var window: NSWindow { controller.window! }
    var strip: AnnotateStripView { get throws { try context.strip() } }
    var saveButton: NSButton { get throws { try strip.button(.save) } }
    var hud: AnnotateResultHUD? { controller.annotateViews.resultHUD }
    var savedHUD: AnnotateResultHUD? { hud.flatMap { $0.kind == .saved ? $0 : nil } }
    var shownHUDs: [AnnotateResultHUD] { context.views(AnnotateResultHUD.self).filter { $0.superview != nil } }
    var busy: Bool { controller.annotateViews.busy != nil }
    var spinner: Bool { get throws { try saveButton.accessibilityLabel() == String(localized: "Saving") } }
    var annotating: Bool { controller.session.isAnnotating }
    func sentence(_ name: String) -> String { String(format: String(localized: "Saved as %@"), name) }

    /// A written copy in the folder for the seam to return.
    func written(_ name: String) throws -> URL {
        let url = context.file(name)
        try Data([0]).write(to: url)
        return url
    }
    /// 存储 as the strip shows it after the last change (a mark added straight on the Session is synced first).
    func clickSave() throws {
        controller.syncAnnotateUI()
        try saveButton.performClick(nil)
    }
    /// Waits until the save has reached the held seam (`count` saves in all).
    func waitForSave(_ count: Int = 1) async throws {
        try await issue1221Bounded("save \(count) reached") { self.saves.calls.count >= count && self.saves.pending >= 1 }
    }
    /// Lets the oldest save finish and waits until the window has handled it.
    func finish(_ result: AnnotateSaveResult) async throws {
        let before = saves.handled
        saves.finish(result)
        try await issue1221Bounded("save result handled") { self.saves.handled > before }
    }
    /// A mark (unsaved), 存储, and the seam's success with `name`: the save HUD.
    @discardableResult func saveNow(_ name: String = "a-annotated.png") async throws -> AnnotateResultHUD {
        context.mark(CGRect(x: 100 + CGFloat(saves.calls.count) * 10, y: 100, width: 200, height: 200))
        controller.syncAnnotateUI()
        try clickSave()
        try await waitForSave(saves.calls.count + 1)
        try await finish(.saved(try written(name)))
        return try #require(savedHUD, "the save HUD shows")
    }
    /// A copy through the held render, finished: the copied HUD.
    func copyNow() async throws {
        try strip.button(.copy).performClick(nil)
        try await issue1221Bounded("render reached") { self.render.pending >= 1 }
        let before = render.handled
        render.finish(.success(try issue1221Image()))
        try await issue1221Bounded("copy handled") { self.render.handled > before }
    }
    func tab(shift: Bool = false) throws {
        try context.key(shift ? "\u{19}" : "\t", code: 48, modifiers: shift ? [.shift] : [])
    }
    /// A real pointer move onto the HUD, or out of it.
    func hover(_ hud: AnnotateResultHUD) throws {
        hud.mouseMoved(with: try context.mouse(hud, .mouseMoved, CGPoint(x: hud.bounds.midX, y: hud.bounds.midY)))
    }
    func unhover(_ hud: AnnotateResultHUD) throws {
        let location = hud.convert(CGPoint(x: -20, y: -20), to: nil)
        hud.mouseExited(with: try #require(NSEvent.enterExitEvent(with: .mouseExited, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
    }
    /// Esc, then 存储 in the departure prompt.
    func leaveWithSave() throws {
        ui.answer = .save
        try context.escape()
    }
    /// The canvas has the keys (never the window, never nil).
    func expectCanvasFocus(_ note: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(window.firstResponder === controller.canvas, "\(note): \(String(describing: window.firstResponder))",
                sourceLocation: sourceLocation)
    }
}

/// A wait bounded by its own deadline also in a timed test (`waitUntil` waits for the time limit there), so a run that
/// never reaches the state fails in seconds, not minutes.
@MainActor func issue1222Wait(_ what: String, seconds: Double = 30, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int(seconds * 1000)))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out waiting: \(what)")
            throw Issue1221WaitError(description: "timed out waiting: \(what)")
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private let longName = "2026-12-24 京都伏见稻荷大社 千本鸟居 清晨长曝光 第三组 DSC_0342-annotated.jpg"

@MainActor @Suite(.serialized) struct Issue1222SaveHUDTests {

    /// S1 (+gap 12): 存储, ⌘S and File › the annotated save take one path: the HUD comes only once the file is on disk and
    /// names the file written (a taken name gets -2, -3); one announcement each, the whole sentence; no top bar; the
    /// button reveals that file.
    @Test(.timeLimit(.minutes(3))) func issue1222ThreeEntriesShowTheWrittenName() async throws {
        let w = try await Issue1222Window(seam: false)
        defer { w.close() }
        let entries: [(String, () throws -> Void)] = [("存储", w.clickSave), ("⌘S", w.controller.saveAnnotatedCopy),
                                                      ("File menu", { try w.context.perform("annotate.save.menu") })]
        let names = ["a-annotated.png", "a-annotated-2.png", "a-annotated-3.png"]
        for (index, (entry, run)) in entries.enumerated() {
            try w.context.drag(from: CGPoint(x: 400 + CGFloat(index) * 40, y: 200), to: CGPoint(x: 500, y: 300))
            try run()
            #expect(w.savedHUD == nil, "\(entry): no HUD before the write")
            try await issue1222Wait("\(entry): saved") { w.savedHUD != nil }
            let hud = try #require(w.savedHUD)
            #expect(w.context.exists(names[index]), "\(entry): on disk")
            #expect(hud.fileName == names[index] && hud.nameField?.stringValue == names[index], "\(entry)")
            #expect(["Saved as", "已存储为"].contains(hud.title))
            #expect(hud.placement == .annotate)
            let frame = w.context.topLeft(hud)
            #expect(abs(frame.midX - 608) <= 0.5 && abs(frame.midY - 400) <= 0.5, "\(entry): \(frame)")
            #expect(w.announcements.count == index + 1 && w.announcements.last == w.sentence(names[index]),
                    "\(entry): \(w.announcements)")
            #expect(hud.accessibilityLabel() == w.sentence(names[index]))
            #expect(w.ui.copySaved.count == index + 1 && w.ui.otherSaved.isEmpty, "no second announcement from showSaved")
            #expect(w.context.views(AnnotateSaveConfirmationView.self).isEmpty, "\(entry): no top bar")
            #expect(w.shownHUDs.count == 1)
            try #require(hud.finderButton).performClick(nil)
            #expect(w.revealed.last?.resolvingSymlinksInPath() == w.context.file(names[index]).resolvingSymlinksInPath())
            #expect(w.annotating)
        }
    }

    /// S2, S4 (+gap 12): the name chosen in the save panel; a cancelled panel shows nothing and restores the button; a
    /// refused write whose re-grant and panel are cancelled keeps today's refusal alert, with no HUD.
    @Test(.timeLimit(.minutes(3))) func issue1222PanelNameCancelAndRefusal() async throws {
        let w = try await Issue1222Window(grant: false, seam: false)
        defer { w.close() }
        let elsewhere = w.context.base.appendingPathComponent("Out")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let chosen = elsewhere.appendingPathComponent("chosen name.png")
        w.ui.panelChoice = chosen
        w.context.mark()
        try w.clickSave()
        try await issue1222Wait("panel save") { w.savedHUD != nil }
        #expect(FileManager.default.fileExists(atPath: chosen.path))
        #expect(w.savedHUD?.fileName == "chosen name.png")
        try #require(w.savedHUD?.finderButton).performClick(nil)
        #expect(w.revealed.map { $0.resolvingSymlinksInPath() } == [chosen.resolvingSymlinksInPath()])
        // Cancelled.
        w.ui.panelChoice = nil
        w.context.mark(CGRect(x: 300, y: 300, width: 50, height: 50))
        w.controller.syncAnnotateUI()
        try w.clickSave()
        try await issue1222Wait("panel cancelled") { w.ui.panelRequests.count == 2 && !w.busy }
        #expect(w.savedHUD == nil && w.shownHUDs.isEmpty && w.ui.failures.isEmpty)
        #expect(try !w.spinner && w.annotating && w.announcements.count == 1)
    }

    @Test(.timeLimit(.minutes(3))) func issue1222RefusedWriteKeepsTheRefusalAlert() async throws {
        let w = try await Issue1222Window(seam: false)
        defer { w.close() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: w.context.folder.path)
        w.context.mark()
        try w.clickSave()
        try await issue1222Wait("refusal reported") { w.ui.failures == [.permissionDenied] }
        #expect(w.ui.hudAtFailure == [false] && w.ui.spinnerAtFailure == [false])
        #expect(w.savedHUD == nil && w.announcements.isEmpty && !w.busy)
    }

    /// S3: a failing save: the old HUD goes and the button is restored before the existing alert; never ✓.
    @Test(.timeLimit(.minutes(3))) func issue1222FailureRemovesHUDRestoresButtonThenAlert() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try await w.copyNow()
        #expect(w.hud?.kind == .copied, "an old HUD is showing")
        try w.clickSave()
        try await w.waitForSave()
        w.clock.advance(0.5)
        #expect(try w.spinner)
        try await w.finish(.failed(.writeFailed))
        #expect(w.ui.failures == [.writeFailed])
        #expect(w.ui.hudAtFailure == [false], "the old HUD is gone before the alert")
        #expect(w.ui.spinnerAtFailure == [false], "the button is restored before the alert")
        #expect(w.hud == nil && w.shownHUDs.isEmpty && w.ui.copySaved.isEmpty && !w.busy)
        #expect(w.announcements.count == 1, "only the copy's")
    }

    /// S5: a save done within 0.3 s never shows the spinner; a longer one shows it in 存储 until the end, named
    /// 「正在存储」/“Saving”, frames unchanged, 存储 not greyed.
    @Test(.timeLimit(.minutes(3))) func issue1222SpinnerOnlyPast0_3s() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let strip = try w.strip
        let frames = AnnotateStripItem.allCases.map { strip.button($0).frame }
        w.context.mark()
        try w.clickSave()
        try await w.waitForSave()
        #expect(w.busy, "busy from the click")
        w.clock.advance(0.29)
        #expect(try !w.spinner)
        try await w.finish(.saved(try w.written("a-annotated.png")))
        w.clock.advance(1)
        #expect(try !w.spinner && !w.busy, "never, also after 0.3 s")
        // Longer.
        w.context.mark(CGRect(x: 300, y: 300, width: 40, height: 40))
        w.controller.syncAnnotateUI()
        try w.clickSave()
        try await w.waitForSave(2)
        w.clock.advance(0.3)
        #expect(try w.spinner, "past 0.3 s")
        #expect(["Saving", "正在存储"].contains(try w.saveButton.accessibilityLabel() ?? ""))
        #expect(try w.saveButton.isEnabled, "the button keeps its look")
        #expect((try w.strip.button(.copy)).accessibilityLabel() == String(localized: "Copy"))
        #expect(AnnotateStripItem.allCases.map { strip.button($0).frame } == frames)
        w.clock.advance(5)
        #expect(try w.spinner, "until the end")
        try await w.finish(.saved(try w.written("a-annotated-2.png")))
        #expect(try !w.spinner && !w.busy)
        #expect(AnnotateStripItem.allCases.map { strip.button($0).frame } == frames)
    }

    /// S5 (OQ-1): no spinner while a system panel waits; the 0.3 s counts again from its answer; the dropped actions
    /// stay dropped throughout (gap 11b). The real save path waits on its panels the same way.
    @Test(.timeLimit(.minutes(3))) func issue1222PanelWaitPausesTheSpinner() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.ui.holdPanel = true
        w.saves.inside = { [w] in
            _ = await w.controller.annotateAwaitingPanel {
                await w.ui.chooseSaveLocation(folder: w.context.folder, name: "a-annotated.png", type: .png, window: nil)
            }
        }
        w.context.mark()
        try w.clickSave()
        w.clock.advance(0.2)
        try await issue1221Bounded("panel open") { w.ui.panelOpen }
        w.clock.advance(1)
        #expect(try !w.spinner, "no spinner while the panel waits")
        #expect(w.busy)
        try w.strip.button(.copy).performClick(nil)
        w.controller.saveAnnotatedCopy()
        #expect(w.render.calls.isEmpty && w.saves.calls.count == 1, "dropped while the panel waits")
        w.ui.releasePanel(w.context.file("a-annotated.png"))
        try await w.waitForSave()
        w.clock.advance(0.29)
        #expect(try !w.spinner, "counted again from the answer")
        w.clock.advance(0.02)
        #expect(try w.spinner)
        try await w.finish(.saved(try w.written("a-annotated.png")))
        #expect(try !w.spinner)
    }

    @Test(.timeLimit(.minutes(3))) func issue1222RealPanelWaitShowsNoSpinner() async throws {
        let w = try await Issue1222Window(grant: false, seam: false)
        defer { w.close() }
        w.ui.holdPanel = true
        w.context.mark()
        try w.clickSave()
        try await issue1222Wait("panel open") { w.ui.panelOpen }
        w.clock.advance(2)
        #expect(try !w.spinner && w.busy)
        let chosen = w.context.base.appendingPathComponent("picked.png")
        w.ui.releasePanel(chosen)
        try await issue1222Wait("saved") { w.savedHUD != nil }
        #expect(w.savedHUD?.fileName == "picked.png" && !w.busy)
    }

    /// S6 (+gap 10): while saving, 拷贝, 存储, 完成, ⌘C, ⌘S, File menu and Esc are dropped from the click on and not
    /// queued: no crop dropped, no prompt, no second save, no copy; the File menu item stays enabled (no beep).
    @Test(.timeLimit(.minutes(3))) func issue1222DropsActionsWhileSaving() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try w.clickSave()
        try await w.waitForSave()
        try w.context.key("c", code: 8)
        try w.context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        let pending = try #require(w.context.pendingCrop())
        let marks = w.context.marks()
        try w.strip.button(.copy).performClick(nil)
        try w.clickSave()
        try w.strip.button(.done).performClick(nil)
        _ = w.window.firstResponder?.tryToPerform(NSSelectorFromString("copy:"), with: nil)
        #expect(try w.context.enabled("annotate.save.menu"), "⌘S is used up silently, not beeped")
        try w.context.perform("annotate.save.menu")
        w.controller.saveAnnotatedCopy()
        try w.context.escape()
        #expect(w.controller.routeAnnotateEscape(), "the menu's Esc is used up")
        #expect(w.context.pendingCrop() == pending && w.context.crop() == nil, "no crop applied or dropped")
        #expect(w.context.marks() == marks && w.ui.asked.isEmpty && w.annotating)
        #expect(w.saves.calls.count == 1 && w.render.calls.isEmpty)
        try await w.finish(.saved(try w.written("a-annotated.png")))
        #expect(w.saves.calls.count == 1 && w.render.calls.isEmpty && w.ui.asked.isEmpty, "nothing queued")
        try w.context.escape()
        #expect(w.context.pendingCrop() == nil, "Esc drops the pending crop again")
    }

    /// S6/S7: clicks dropped while saving commit no typed text; ⌘C goes to the text; Esc ends the typing.
    @Test(.timeLimit(.minutes(3))) func issue1222TypingWhileSaving() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try w.clickSave()
        try await w.waitForSave()
        try w.context.key("t", code: 17)
        try w.context.click(CGPoint(x: 600, y: 400))
        try w.context.type("ab")
        let overlay = try w.context.overlay()
        for item in [AnnotateStripItem.copy, .save, .done] {
            try w.strip.button(item).performClick(nil)
            #expect(overlay.isEditingText && overlay.textEditor?.stringValue == "ab", "\(item) committed nothing")
        }
        var responder = w.window.firstResponder
        while let r = responder, !r.responds(to: NSSelectorFromString("copy:")) { responder = r.nextResponder }
        #expect(responder is NSTextView, "⌘C copies the selected text")
        try w.context.escape()
        #expect(!overlay.isEditingText && w.context.marks().last?.text == "ab", "Esc ended the typing")
        #expect(w.saves.calls.count == 1 && w.render.calls.isEmpty && w.ui.asked.isEmpty)
    }

    /// S8: edits while saving: the request has the click's marks; the new ones stay unsaved and 完成 asks afterwards.
    @Test(.timeLimit(.minutes(3))) func issue1222EditsWhileSavingStayUnsaved() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        let atClick = w.context.marks()
        try w.clickSave()
        try await w.waitForSave()
        try w.context.key("r", code: 15)
        try w.context.drag(from: CGPoint(x: 500, y: 300), to: CGPoint(x: 600, y: 400))
        w.controller.undo(nil)
        w.controller.redo(nil)
        #expect(w.context.marks().count == 2)
        try await w.finish(.saved(try w.written("a-annotated.png")))
        #expect(w.saves.calls.first?.marks == atClick)
        #expect(w.controller.session.annotateMode?.needsPrompt == true, "the new mark is unsaved")
        try w.strip.button(.done).performClick(nil)
        #expect(w.ui.asked == [.escape] && w.annotating, "完成 asks")
    }

    /// S9 (+gap 2a), S11: 3 s counted from the write, also after a slow save; a HUD shown under a resting pointer goes
    /// at 3 s.
    @Test(.timeLimit(.minutes(3))) func issue1222ThreeSecondsFromTheWrite() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try w.clickSave()
        try await w.waitForSave()
        w.clock.advance(1.5) // a slow save
        try await w.finish(.saved(try w.written("a-annotated.png")))
        let hud = try #require(w.savedHUD)
        w.clock.advance(2.99)
        #expect(w.savedHUD === hud, "still shown 2.99 s after the write")
        w.clock.advance(0.02)
        #expect(w.hud == nil, "gone 3 s after the write")
        try await issue1221Bounded("left the window") { hud.superview == nil }
        // Shown under a pointer that does not move: an enter alone does not hold it.
        let second = try await w.saveNow("a-annotated-2.png")
        let location = second.convert(CGPoint(x: second.bounds.midX, y: second.bounds.midY), to: nil)
        second.mouseEntered(with: try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: w.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        w.clock.advance(3.01)
        #expect(w.hud == nil)
    }

    /// S10 (OQ-2, gap 5): a pointer move or the button's focus holds it past 3 s; released after 3 s it goes at once;
    /// released before, it goes at the 3 s mark; the two holds are one.
    @Test(.timeLimit(.minutes(3))) func issue1222HoldByPointerAndFocus() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let first = try await w.saveNow()
        try w.hover(first)
        w.clock.advance(4)
        #expect(w.savedHUD === first, "held past 3 s")
        try w.unhover(first)
        #expect(w.hud == nil, "released after 3 s: gone at once")
        // Released before 3 s.
        let second = try await w.saveNow("a-annotated-2.png")
        w.clock.advance(1)
        try w.hover(second)
        w.clock.advance(1)
        try w.unhover(second)
        #expect(w.savedHUD === second)
        w.clock.advance(0.99)
        #expect(w.savedHUD === second)
        w.clock.advance(0.02)
        #expect(w.hud == nil, "at the 3 s mark")
        // Focus.
        let third = try await w.saveNow("a-annotated-3.png")
        try w.tab()
        #expect(w.window.firstResponder === third.finderButton)
        try w.hover(third)
        w.clock.advance(4)
        try w.unhover(third)
        #expect(w.savedHUD === third, "the focus still holds it")
        try w.tab()
        #expect(w.hud == nil, "focus left after 3 s: gone at once")
        w.expectCanvasFocus("Tab back to the canvas")
    }

    /// S12 (+gap 12): showing never moves the focus; Tab from the canvas reaches the button, Tab/Shift-Tab from it the
    /// canvas; Space and Return reveal the written file (-2 after a taken name); the HUD stays by its rules.
    @Test(.timeLimit(.minutes(3))) func issue1222TabAndKeysOnTheButton() async throws {
        let w = try await Issue1222Window(existing: ["a-annotated.png"], seam: false)
        defer { w.close() }
        w.context.mark()
        w.controller.syncAnnotateUI()
        try w.clickSave()
        try await issue1222Wait("saved") { w.savedHUD != nil }
        let hud = try #require(w.savedHUD)
        let button = try #require(hud.finderButton)
        w.expectCanvasFocus("showing does not move the focus")
        try w.tab()
        #expect(w.window.firstResponder === button, "Tab reaches the HUD's button")
        try w.context.key(" ", code: 49)
        try w.context.key("\r", code: 36)
        let written = w.context.file("a-annotated-2.png").resolvingSymlinksInPath()
        #expect(w.revealed.map { $0.resolvingSymlinksInPath() } == [written, written])
        #expect(w.savedHUD === hud)
        try w.tab(shift: true)
        w.expectCanvasFocus("Shift-Tab from the button")
        try w.tab()
        try w.tab()
        w.expectCanvasFocus("Tab from the button")
    }

    /// S13 (+gaps 3, 4): the HUD goes while its button has focus, by any route: the focus returns to the canvas; a
    /// pointer hold does not stop a mark change from removing it.
    @Test(.timeLimit(.minutes(3))) func issue1222FocusReturnsOnEveryRemoval() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let routes: [(String, () async throws -> Void)] = [
            ("mark", { w.context.mark(CGRect(x: 600, y: 600, width: 30, height: 30)); w.controller.syncAnnotateUI() }),
            ("undo", { w.controller.undo(nil) }),
            ("crop", {
                // A pending crop is proposed with the crop tool only.
                w.controller.session.selectAnnotateTool(.crop)
                w.controller.session.setPendingCrop(CGRect(x: 10, y: 10, width: 500, height: 500))
                _ = w.controller.session.applyPendingCrop()
                w.controller.syncAnnotateUI()
            }),
            ("copy replaces", { try await w.copyNow() }),
        ]
        for (index, (route, change)) in routes.enumerated() {
            let hud = try await w.saveNow("a-annotated-\(index + 2).png")
            try w.tab()
            try #require(w.window.firstResponder === hud.finderButton, "\(route): the button has focus")
            try await change()
            #expect(w.savedHUD == nil && hud.superview == nil, "\(route): gone at once")
            w.expectCanvasFocus(route)
            w.clock.advance(2)
        }
        let held = try await w.saveNow("a-annotated-9.png")
        try w.hover(held)
        w.context.mark(CGRect(x: 700, y: 700, width: 30, height: 30))
        w.controller.syncAnnotateUI()
        #expect(w.savedHUD == nil && held.superview == nil, "a hold does not keep a stale HUD")
    }

    /// S16 (+gap 13): every document change removes the save HUD at once (move, delete, redo, replace); selecting and
    /// changing tool keep it.
    @Test(.timeLimit(.minutes(3))) func issue1222DocumentChangesRemoveSelectionAndToolKeep() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let hud = try await w.saveNow()
        w.controller.session.selectAnnotationMark(0)
        w.controller.session.selectAnnotateTool(.arrow)
        w.controller.syncAnnotateUI()
        #expect(w.savedHUD === hud, "selection and tool keep it")
        let changes: [(String, () -> Void)] = [
            ("move", { w.controller.session.selectAnnotationMark(0); w.controller.nudgeAnnotation(dx: 1, dy: 0) }),
            ("replace", { w.controller.session.replaceAnnotationMark(at: 0, with: AnnotationMark(rect: CGRect(x: 1, y: 1, width: 9, height: 9))) }),
            ("delete", { w.controller.session.selectAnnotationMark(0); w.controller.session.deleteSelectedAnnotation() }),
            ("redo", { w.controller.undo(nil); w.controller.redo(nil) }),
        ]
        for (index, (name, change)) in changes.enumerated() {
            let shown = index == 0 ? hud : try await w.saveNow("a-annotated-\(index + 2).png")
            change()
            w.controller.syncAnnotateUI()
            #expect(w.savedHUD == nil && shown.superview == nil, "\(name): gone at once")
        }
    }

    /// S14, S18: Esc with the HUD (also from its button) drops a pending crop as without it; the next Esc with nothing
    /// to save leaves, the HUD goes and none shows on the viewer.
    @Test(.timeLimit(.minutes(3))) func issue1222EscActsAsWithoutTheHUD() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let hud = try await w.saveNow()
        try w.context.key("c", code: 8)
        try w.context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        #expect(w.context.pendingCrop() != nil && w.savedHUD === hud, "a pending crop is no document change")
        try w.tab()
        try #require(w.window.firstResponder === hud.finderButton)
        try w.context.escape()
        #expect(w.context.pendingCrop() == nil && w.annotating, "Esc dropped the pending crop")
        w.expectCanvasFocus("Esc from the button")
        try w.context.escape()
        #expect(!w.annotating && w.ui.asked.isEmpty, "nothing to save: it left")
        #expect(w.hud == nil && w.shownHUDs.isEmpty, "no HUD on the viewer")
        w.clock.advance(5)
        #expect(w.shownHUDs.isEmpty && w.announcements.count == 1)
    }

    /// S15 (OQ-3): a click on the HUD beside the button draws nothing.
    @Test(.timeLimit(.minutes(3))) func issue1222ClickBesideTheButtonDoesNothing() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let hud = try await w.saveNow()
        try w.context.key("r", code: 15)
        let marks = w.context.marks()
        let frame = w.context.topLeft(hud)
        let beside = CGPoint(x: frame.minX + 6, y: frame.minY + 6)
        let content = w.context.content
        let point = content.isFlipped ? beside : CGPoint(x: beside.x, y: content.bounds.height - beside.y)
        let hit = content.hitTest(content.convert(point, to: content.superview))
        #expect(hit === hud, "the HUD takes it: \(String(describing: hit))")
        let local = hud.convert(point, from: content)
        hud.mouseDown(with: try w.context.mouse(hud, .leftMouseDown, local))
        hud.mouseUp(with: try w.context.mouse(hud, .leftMouseUp, local))
        #expect(w.context.marks() == marks && w.savedHUD === hud && w.revealed.isEmpty)
    }

    /// S17: a copy replaces the save HUD; a new save gets a full 3 s; the old timer and the old hold cannot touch it.
    @Test(.timeLimit(.minutes(3))) func issue1222NewResultReplacesWithAFullLifetime() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let first = try await w.saveNow()
        w.clock.advance(1)
        try await w.copyNow()
        #expect(w.hud?.kind == .copied && first.superview == nil)
        w.clock.advance(1.3)
        #expect(w.hud == nil)
        // t0: HUD 1, held; t0+1: a mark removes it; t0+2: HUD 2.
        let second = try await w.saveNow("a-annotated-2.png")
        try w.hover(second)
        w.clock.advance(1)
        w.context.mark(CGRect(x: 650, y: 650, width: 20, height: 20))
        w.controller.syncAnnotateUI()
        w.clock.advance(1)
        let third = try await w.saveNow("a-annotated-3.png")
        w.clock.advance(1.01) // HUD 1's 3 s have passed
        #expect(w.savedHUD === third, "the first timer does not remove the new HUD")
        try w.unhover(second)
        #expect(w.savedHUD === third, "nor does the first HUD's hold")
        w.clock.advance(1.98)
        #expect(w.savedHUD === third)
        w.clock.advance(0.02)
        #expect(w.hud == nil)
        #expect(w.shownHUDs.allSatisfy { $0 === third } && w.announcements.count == 4)
    }

    /// S19 (+gaps 1, 3): leave prompt → 存储: it leaves, then the same HUD on the viewer, centred without the strip;
    /// one presentation and one announcement in all; 3 s, hold, Tab and Finder as in the mode.
    @Test(.timeLimit(.minutes(3))) func issue1222LeaveSaveShowsTheViewerHUD() async throws {
        let w = try await Issue1222Window(seam: false)
        defer { w.close() }
        w.context.mark()
        try w.leaveWithSave()
        try await issue1222Wait("saved and left") { !w.annotating && w.savedHUD != nil }
        let hud = try #require(w.savedHUD)
        #expect(hud.placement == .viewer && hud.fileName == "a-annotated.png")
        let frame = w.context.topLeft(hud)
        #expect(abs(frame.midX - 640) <= 0.5 && abs(frame.midY - 400) <= 0.5, "no strip reserve: \(frame)")
        #expect(w.announcements == [w.sentence("a-annotated.png")], "one HUD, one announcement: \(w.announcements)")
        #expect(w.ui.copySaved.count == 1 && w.ui.otherSaved.isEmpty)
        #expect(w.context.views(AnnotateSaveConfirmationView.self).isEmpty && w.shownHUDs.count == 1)
        try #require(hud.finderButton).performClick(nil)
        #expect(w.revealed.map { $0.resolvingSymlinksInPath() } == [w.context.file("a-annotated.png").resolvingSymlinksInPath()])
        w.window.makeFirstResponder(w.controller.canvas)
        try w.tab()
        #expect(w.window.firstResponder === hud.finderButton, "Tab reaches it on the viewer")
        try w.hover(hud)
        w.clock.advance(4)
        try w.unhover(hud)
        #expect(w.savedHUD === hud, "focus holds it")
        try w.tab()
        #expect(w.hud == nil && hud.superview == nil)
        w.expectCanvasFocus("the viewer's canvas")
        // 3 s without a hold.
        w.controller.enterAnnotateMode()
        w.context.mark()
        try w.leaveWithSave()
        try await issue1222Wait("saved and left again") { !w.annotating && w.savedHUD != nil }
        w.clock.advance(2.99)
        #expect(w.savedHUD != nil)
        w.clock.advance(0.02)
        #expect(w.hud == nil)
    }

    /// S20: leave prompt → 存储 that fails or whose panel is cancelled: still in Annotate, no HUD; the alert as today.
    @Test(.timeLimit(.minutes(3))) func issue1222LeaveSaveFailureOrCancelStays() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try w.leaveWithSave()
        try await w.waitForSave()
        try await w.finish(.failed(.writeFailed))
        #expect(w.annotating && w.savedHUD == nil && w.ui.failures == [.writeFailed] && !w.busy)
        try w.leaveWithSave()
        try await w.waitForSave(2)
        try await w.finish(.panelCancelled)
        #expect(w.annotating && w.savedHUD == nil && w.ui.failures == [.writeFailed] && w.announcements.isEmpty)
    }

    /// S21 (OQ-4, gaps 2b, 2c, 8b): leave prompt → 存储 for an image change: the request goes on; the HUD shows once the
    /// new image is there, names the copy written, and goes 3 s after the write (not after it appeared); past 3 s it
    /// never shows.
    @Test(.timeLimit(.minutes(3))) func issue1222ImageChangeSaveShowsTheHUDOnceTheImageIsThere() async throws {
        for late in [false, true] {
            let w = try await Issue1222Window()
            defer { w.close() }
            w.context.mark()
            w.ui.answer = .save
            // fix1 F1: the open request itself asks to leave and goes on once the copy is written.
            w.controller.openInput([w.context.second])
            try await w.waitForSave()
            try await w.finish(.saved(try w.written("a-annotated.png")))
            #expect(!w.annotating, "late=\(late): the request goes on")
            #expect(w.savedHUD == nil, "late=\(late): not before the new image is there")
            w.clock.advance(late ? 3.5 : 1)
            try await issue1222Wait("b.png shown") {
                w.controller.session.imageStatus == .showing && w.controller.session.imageLoader.fileURL == w.context.second
            }
            try await w.context.settle()
            if late {
                #expect(w.savedHUD == nil && w.shownHUDs.isEmpty && w.announcements.isEmpty, "past 3 s: never shown")
            } else {
                let hud = try #require(w.savedHUD, "shown once b.png is there")
                #expect(hud.placement == .viewer && hud.fileName == "a-annotated.png")
                #expect(w.announcements == [w.sentence("a-annotated.png")])
                w.clock.advance(1.99)
                #expect(w.savedHUD === hud)
                w.clock.advance(0.02)
                #expect(w.hud == nil, "3 s from the write")
            }
        }
    }

    /// S22 (+gaps 8a, 8c): leave prompt → 存储 because the window closes or the App quits: closes or quits, no HUD, no
    /// announcement, nothing fires later; a viewer HUD whose window closes leaves no timer behind.
    @Test(.timeLimit(.minutes(3))) func issue1222CloseOrQuitSaveShowsNoHUD() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        w.ui.answer = .save
        #expect(w.context.quit.shouldTerminate() == .terminateLater)
        try await w.waitForSave()
        try await w.finish(.saved(try w.written("a-annotated.png")))
        #expect(w.context.replies == [true], "quits")
        #expect(w.savedHUD == nil && w.shownHUDs.isEmpty && w.announcements.isEmpty)
        w.clock.advance(5)
        #expect(w.shownHUDs.isEmpty)

        let c = try await Issue1222Window()
        defer { c.close() }
        c.context.mark()
        c.ui.answer = .save
        #expect(!c.controller.windowShouldClose(c.window))
        try await c.waitForSave()
        try await c.finish(.saved(try c.written("a-annotated.png")))
        #expect(!c.window.isVisible && c.savedHUD == nil && c.announcements.isEmpty, "closed, no HUD")
        c.clock.advance(5)
        #expect(c.shownHUDs.isEmpty && c.announcements.isEmpty, "nothing fired after the close")

        let v = try await Issue1222Window(seam: false)
        defer { v.close() }
        v.context.mark()
        try v.leaveWithSave()
        try await issue1222Wait("viewer HUD") { v.savedHUD != nil }
        let hud = try #require(v.savedHUD)
        v.window.close()
        #expect(hud.superview == nil && v.hud == nil, "the HUD goes with the window")
        v.clock.advance(5)
        #expect(v.shownHUDs.isEmpty && v.announcements.count == 1, "no timer fired after the window closed")
    }

    /// S23: the viewer HUD goes on ⌘E, another image, or the Grid.
    @Test(.timeLimit(.minutes(3))) func issue1222ViewerHUDGoesOnEnterImageOrGrid() async throws {
        let w = try await Issue1222Window(seam: false)
        defer { w.close() }
        for exit in ["⌘E", "another image", "Grid"] {
            if !w.annotating { w.controller.enterAnnotateMode() }
            w.context.mark()
            try w.leaveWithSave()
            try await issue1222Wait("\(exit): viewer HUD") { !w.annotating && w.savedHUD != nil }
            let hud = try #require(w.savedHUD)
            switch exit {
            case "⌘E": w.controller.enterAnnotateMode()
            case "another image":
                w.controller.openInput([w.context.second])
                try await issue1222Wait("b.png") { w.controller.session.imageLoader.fileURL == w.context.second }
            default: w.controller.showGrid()
            }
            try await issue1221Bounded("\(exit): gone") { hud.superview == nil }
            #expect(w.savedHUD == nil, "\(exit)")
            if exit == "⌘E" { w.ui.answer = .discard; try w.strip.button(.done).performClick(nil) }
            if exit == "another image" {
                w.controller.openInput([w.context.first])
                try await issue1222Wait("a.png") {
                    w.controller.session.imageStatus == .showing && w.controller.session.imageLoader.fileURL == w.context.first
                }
            }
        }
    }

    /// S24: the viewer's own top bar (Export / Save Copy) replaces the viewer HUD; never both.
    @Test(.timeLimit(.minutes(3))) func issue1222ViewerTopBarReplacesTheHUD() async throws {
        let w = try await Issue1222Window(seam: false)
        defer { w.close() }
        w.window.makeKeyAndOrderFront(nil)
        w.context.mark()
        try w.leaveWithSave()
        try await issue1222Wait("viewer HUD") { !w.annotating && w.savedHUD != nil }
        let hud = try #require(w.savedHUD)
        w.controller.showViewerSavedConfirmation(w.context.file("exported.png"))
        #expect(w.context.views(AnnotateSaveConfirmationView.self).count == 1, "the top bar as today")
        #expect(hud.superview == nil && w.savedHUD == nil, "never both")
    }

    /// S25: marks changed during a save that was to leave: still in Annotate (today's refusal); the HUD shows there.
    @Test(.timeLimit(.minutes(3))) func issue1222MarksChangedDuringLeaveSaveStaysWithTheHUD() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try w.leaveWithSave()
        try await w.waitForSave()
        w.context.mark(CGRect(x: 500, y: 500, width: 30, height: 30))
        w.controller.syncAnnotateUI()
        try await w.finish(.saved(try w.written("a-annotated.png")))
        #expect(w.annotating)
        let hud = try #require(w.savedHUD)
        #expect(hud.placement == .annotate && w.announcements == [w.sentence("a-annotated.png")])
    }

    /// S26: two windows: HUD, hold, busy state, timers and focus are independent.
    @Test(.timeLimit(.minutes(3))) func issue1222TwoWindowsAreIndependent() async throws {
        let a = try await Issue1222Window()
        defer { a.close() }
        let b = try await Issue1222Window()
        defer { b.close() }
        a.context.mark()
        try a.clickSave()
        try await a.waitForSave()
        #expect(a.busy && !b.busy)
        a.clock.advance(0.3)
        #expect(try a.spinner && !b.spinner)
        let hudB = try await b.saveNow()
        #expect(a.savedHUD == nil && a.busy)
        try await a.finish(.saved(try a.written("a-annotated-2.png")))
        let hudA = try #require(a.savedHUD)
        try b.hover(hudB)
        a.clock.advance(3.01)
        #expect(a.hud == nil && b.savedHUD === hudB, "A's clock does not touch B")
        b.clock.advance(4)
        #expect(b.savedHUD === hudB, "B's hold is B's")
        // A's HUD fades out for 0.15 s once its 3 s have passed.
        try await issue1221Bounded("A's HUD left the window") { hudA.superview == nil }
        #expect(hudA.superview == nil && a.announcements.count == 1 && b.announcements.count == 1)
    }

    /// S27 (+gap 15): in both languages the title and the button are whole on one line, only the name is shortened in
    /// the middle; the accessible name and the announcement are the catalog's sentence.
    @Test(.timeLimit(.minutes(3))) func issue1222LayoutFitsBothLanguages() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        for language in ["en", "zh-Hans"] {
            let title = try issue690CatalogValue("Saved as", language)
            let finder = try issue690CatalogValue("Show in Finder", language)
            let probe = AnnotateResultHUD(kind: .saved, title: title, fileName: longName, finderTitle: finder)
            w.context.content.addSubview(probe)
            probe.present(animated: false)
            w.context.content.layoutSubtreeIfNeeded()
            for field in [try #require(probe.titleField)] {
                let font = try #require(field.font)
                let measure = layoutLabelMeasure(field.stringValue, font: font, frame: field.frame.size)
                expectLayoutFits(measure, view: field, shown: title, locale: language, test: "issue1222LayoutFitsBothLanguages")
            }
            let button = try #require(probe.finderButton)
            #expect(button.title == finder)
            let font = try #require(button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            let need = ceil((finder as NSString).size(withAttributes: [.font: font]).width) + 24
            #expect(button.frame.width >= need && button.frame.height == 24, "\(language): \(button.frame) vs \(need)")
            let name = try #require(probe.nameField)
            #expect(name.stringValue.contains("…") && name.stringValue.hasSuffix("-annotated.jpg"), "\(language)")
            #expect(w.context.topLeft(probe).width <= 360)
            probe.removeFromSuperview()
        }
        #expect(try issue690CatalogValue("Saved as %@", "zh-Hans") == "已存储为 %@")
        #expect(try issue690CatalogValue("Saved as", "zh-Hans") == "已存储为")
        #expect(try issue690CatalogValue("Saving", "zh-Hans") == "正在存储")
        let hud = try await w.saveNow()
        #expect(hud.title == String(localized: "Saved as"))
        #expect(hud.finderButton?.title == String(localized: "Show in Finder"))
        #expect(hud.accessibilityLabel() == w.announcements.last && w.announcements.last == w.sentence("a-annotated.png"))
    }
}
