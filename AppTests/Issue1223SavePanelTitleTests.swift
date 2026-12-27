import AppKit
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1223 (P7-11, EDIT-08; spec #1218) WI-3: 存储 reads 「存储…」/“Save…” when a save started now would open the save panel,
// by the save's own rule (`AnnotatedCopyPlan.destination`). Matrix .claude/tdd-guardian/tests-20261225-i1223.md, cases
// A1–A24 (A20–A24 from the spec adversary, attack-20261225-i1223.md). Slow answers come from an access seam that
// suspends; saves are held by #1222's save seam; time is #1221's hand clock. Temporary folders only.

/// The title's access read: answers at once, or holds each ask until the test answers it.
@MainActor final class Issue1223Access {
    enum Mode { case hold, answer(AnnotatedCopyAccess?) }
    var mode: Mode
    private(set) var asked: [URL] = []
    /// Bumped on the turn after an answer was returned, after the window's own code that runs straight on.
    private(set) var handled = 0
    private var waiting: [Int: CheckedContinuation<AnnotatedCopyAccess?, Never>] = [:]
    init(_ mode: Mode) { self.mode = mode }

    var seam: @MainActor (URL) async -> AnnotatedCopyAccess? {
        { [self] url in
            let index = asked.count
            asked.append(url)
            let result: AnnotatedCopyAccess?
            switch mode {
            case .answer(let access): result = access
            case .hold: result = await withCheckedContinuation { waiting[index] = $0 }
            }
            Task { @MainActor in self.handled += 1 }
            return result
        }
    }
    var pending: [Int] { waiting.keys.sorted() }
    /// Answers ask `index` (the latest pending one by default) and waits until the window has handled it.
    func answer(_ access: AnnotatedCopyAccess?, index: Int? = nil) async throws {
        guard let index = index ?? pending.last, let continuation = waiting.removeValue(forKey: index) else {
            Issue.record("no ask \(String(describing: index)) is waiting (pending \(pending))")
            return
        }
        let before = handled
        continuation.resume(returning: access)
        try await issue1221Bounded("answer \(index) handled") { self.handled > before }
    }
    func waitForAsk(_ count: Int) async throws {
        try await issue1221Bounded("ask \(count) made") { self.asked.count >= count }
    }
    func finishAll() { for index in pending { waiting.removeValue(forKey: index)?.resume(returning: nil) } }
}

/// One window in Annotate Mode with the access read, the save, the clock and the announcements replaced.
@MainActor final class Issue1223Window {
    let context: Issue690Context
    let controller: CanvasWindowController
    let clock = Issue1221Clock()
    let saves = Issue1222Save()
    let ui = Issue1222UI()
    let access: Issue1223Access
    var announcements: [String] = []

    /// `seam: false` keeps the real save; `access: nil` keeps the real access read; `contextUI` keeps #690's fake UI
    /// (its re-grant answers).
    init(grant: Bool = true, seam: Bool = true, access: Issue1223Access.Mode? = .hold, contextUI: Bool = false,
         enter: Bool = true) async throws {
        context = try await Issue690Context(size: page39Size, grant: grant)
        controller = try await context.open()
        self.access = Issue1223Access(access ?? .hold)
        ui.controller = controller
        if !contextUI { controller.annotateUI = ui }
        controller.annotateFeedbackClock = clock
        if seam { controller.annotateSaveRun = saves.seam }
        if access != nil { controller.annotateSaveAccessRead = self.access.seam }
        // #1270: the controller outlives this helper (a real save can end after the test); a late call is ignored.
        controller.annotateAnnounce = { [weak self] message, _ in self?.announcements.append(message) }
        controller.annotateRevealInFinder = { _ in }
        if enter { try await self.enter() }
    }

    func enter() async throws {
        controller.enterAnnotateMode()
        controller.window?.makeFirstResponder(controller.canvas)
        try #require(controller.session.isAnnotating)
    }

    func close() {
        ui.answer = .discard
        ui.releasePanel(nil)
        access.finishAll()
        saves.finishAll()
        context.close()
    }

    var window: NSWindow { controller.window! }
    var saveButton: NSButton { get throws { try context.strip().button(.save) } }
    static let rest = String(localized: "Save")
    static let panel = String(localized: "Save…")

    /// The shown title, its frame, tooltip and (when not busy) accessible name agree with `opensPanel`.
    func expectTitle(_ opensPanel: Bool, _ note: String, busy: Bool = false,
                     sourceLocation: SourceLocation = #_sourceLocation) throws {
        let button = try saveButton
        let name = opensPanel ? Self.panel : Self.rest
        #expect(button.title == name, "\(note): title \(button.title)", sourceLocation: sourceLocation)
        #expect(button.frame.width == (opensPanel ? 44 : 40) && button.frame.minX == (opensPanel ? 2 : 4),
                "\(note): frame \(button.frame)", sourceLocation: sourceLocation)
        #expect(button.toolTip == "\(name) ⌘S", "\(note): tooltip \(String(describing: button.toolTip))",
                sourceLocation: sourceLocation)
        if !busy {
            #expect(button.accessibilityLabel() == name, "\(note): label \(String(describing: button.accessibilityLabel()))",
                    sourceLocation: sourceLocation)
        }
    }
    func waitForTitle(_ opensPanel: Bool, _ note: String) async throws {
        try await issue1221Bounded(note) { (try? self.saveButton.title) == (opensPanel ? Self.panel : Self.rest) }
        try expectTitle(opensPanel, note)
    }
    /// The window was made key again (the delegate gets the notification as AppKit sends it).
    func becomeKey() {
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }
    /// A mark, 存储, and the save held at the seam.
    func startSave() async throws {
        context.mark(CGRect(x: 100 + CGFloat(saves.calls.count) * 10, y: 100, width: 200, height: 200))
        controller.syncAnnotateUI()
        try saveButton.performClick(nil)
        try await issue1221Bounded("save reached") { self.saves.pending >= 1 }
    }
    func finish(_ result: AnnotateSaveResult) async throws {
        let before = saves.handled
        saves.finish(result)
        try await issue1221Bounded("save result handled") { self.saves.handled > before }
    }
    /// A few turns of the main queue, for checks that something did NOT happen.
    func turns(_ count: Int = 5) async {
        for _ in 0..<count { await Task.yield(); try? await Task.sleep(for: .milliseconds(1)) }
    }
    /// The real read has reported (no access seam).
    func waitForRealRead(_ expected: AnnotatedCopyAccess) async throws {
        try await issue1221Bounded("real access read \(expected)") { self.controller.annotateViews.saveAccess == expected }
    }
    func leave() throws {
        try context.escape()
        try #require(!controller.session.isAnnotating)
    }
    func show(_ url: URL) async throws {
        controller.openInput([url])
        try await issue1221Bounded("\(url.lastPathComponent) shown") {
            self.controller.session.imageStatus == .showing && self.controller.session.imageLoader.fileURL == url
        }
    }
}

/// Counts calls from any thread.
final class Issue1223Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@MainActor @Suite(.serialized) struct Issue1223SavePanelTitleTests {

    /// A1 (L1): a file inside an Access Root reads 存储, by the real read.
    @Test(.timeLimit(.minutes(2))) func issue1223RootReadsSave() async throws {
        let w = try await Issue1223Window(grant: true, access: nil)
        defer { w.close() }
        try await w.waitForRealRead(.accessRoot)
        try w.expectTitle(false, "inside an Access Root")
    }

    /// A2 (L2): a single file without a covering root reads 存储…, by the real read; nothing is opened.
    @Test(.timeLimit(.minutes(2))) func issue1223FileGrantReadsSaveEllipsis() async throws {
        let w = try await Issue1223Window(grant: false, access: nil)
        defer { w.close() }
        try await w.waitForTitle(true, "a File Grant")
        #expect(w.controller.annotateViews.saveAccess == .fileGrant)
        #expect(w.ui.panelRequests.isEmpty && w.ui.regrantRequests == 0 && w.context.alerts.isEmpty)
    }

    /// A3 (L3): until the answer comes the title is 存储; a root's answer keeps it, a File Grant's changes it once.
    @Test(.timeLimit(.minutes(2))) func issue1223UnknownReadsSaveThenTheAnswer() async throws {
        for answer in [AnnotatedCopyAccess.accessRoot, .fileGrant] {
            let w = try await Issue1223Window(access: .hold)
            defer { w.close() }
            try await w.access.waitForAsk(1)
            try w.expectTitle(false, "\(answer): pending")
            await w.turns()
            try w.expectTitle(false, "\(answer): still pending")
            try await w.access.answer(answer)
            try w.expectTitle(answer == .fileGrant, "\(answer): answered")
        }
    }

    /// A4 (L4): a refused direct write reads 存储… from the moment that save ends; today's alert is unchanged.
    @Test(.timeLimit(.minutes(2))) func issue1223RefusedWriteReadsSaveEllipsisAtTheEnd() async throws {
        let w = try await Issue1223Window(access: .answer(.accessRoot))
        defer { w.close() }
        try await w.access.waitForAsk(1)
        try await w.waitForTitle(false, "root")
        try await w.startSave()
        try w.expectTitle(false, "while the save runs", busy: true)
        try await w.finish(.failed(.permissionDenied))
        try w.expectTitle(true, "the save ended refused")
        #expect(w.ui.failures == [.permissionDenied])
    }

    /// A5 (L5): a root that refuses the write (stored read-only) reads 存储 until the first refused write, then 存储…;
    /// real write, real refusal, the re-grant and the panel cancelled.
    @Test(.timeLimit(.minutes(3))) func issue1223ReadOnlyRootReadsSaveUntilRefused() async throws {
        let w = try await Issue1223Window(grant: true, seam: false, access: nil)
        defer { w.close() }
        try await w.waitForRealRead(.accessRoot)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: w.context.folder.path)
        let names = try w.context.names()
        w.ui.panelChoice = nil
        w.context.mark()
        w.controller.syncAnnotateUI()
        try w.expectTitle(false, "before the refusal")
        try w.saveButton.performClick(nil)
        try await issue1221Bounded("refused save ended") { w.ui.failures.count == 1 && w.controller.annotateViews.busy == nil }
        #expect(w.controller.session.annotateMode?.directRefused == true)
        try await w.waitForTitle(true, "after the refusal")
        #expect(w.ui.regrantRequests == 1 && w.ui.panelRequests.count == 1)
        #expect(try w.context.names() == names, "nothing written")
    }

    /// A6 (L6): the re-grant succeeds and the copy is written: the title follows the rule (存储).
    @Test(.timeLimit(.minutes(3))) func issue1223RegrantedWriteKeepsSave() async throws {
        let w = try await Issue1223Window(grant: true, seam: false, access: nil, contextUI: true)
        defer { w.close() }
        try await w.waitForRealRead(.accessRoot)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: w.context.folder.path)
        let folder = w.context.folder
        w.context.ui.regrant = { _ in
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            return folder
        }
        w.context.mark()
        w.controller.syncAnnotateUI()
        try w.saveButton.performClick(nil)
        try await issue1221Bounded("copy written") {
            w.context.exists("a-annotated.png") && w.controller.annotateViews.busy == nil
                && w.controller.session.annotateMode?.isSaving == false
        }
        await w.turns()
        #expect(w.context.ui.regrantRequests.count == 1 && w.context.ui.failures.isEmpty)
        #expect(w.controller.session.annotateMode?.directRefused == false)
        try w.expectTitle(false, "after the re-granted write")
    }

    /// A7 (L7, OQ-1): a grant that changes while annotating shows when the window becomes key again, not before (no
    /// polling): a real grant (another window) and a lost grant.
    @Test(.timeLimit(.minutes(2))) func issue1223GrantChangesFollowOnKey() async throws {
        // Granted for real, as another window does.
        let a = try await Issue1223Window(grant: false, access: nil)
        defer { a.close() }
        try await a.waitForTitle(true, "File Grant")
        _ = try await a.context.services.files.grant(folder: a.context.folder)
        a.controller.syncAnnotateUI()
        await a.turns()
        try a.expectTitle(true, "granted, no trigger yet")
        a.becomeKey()
        try await a.waitForTitle(false, "granted, key again")
        // Lost (the answer changes).
        let b = try await Issue1223Window(access: .answer(.accessRoot))
        defer { b.close() }
        try await b.access.waitForAsk(1)
        try await b.waitForTitle(false, "root")
        b.access.mode = .answer(.fileGrant)
        b.controller.syncAnnotateUI()
        await b.turns()
        try b.expectTitle(false, "lost, no trigger yet")
        b.becomeKey()
        try await b.waitForTitle(true, "lost, key again")
    }

    /// A8 (L8): the check opens no panel or alert, decodes nothing, writes nothing, and never blocks the main actor.
    @Test(.timeLimit(.minutes(2))) func issue1223CheckHasNoSideEffects() async throws {
        let flattened = Issue1223Counter()
        var decoded = 0
        let w = try await Issue1223Window(grant: false, access: nil, enter: false)
        defer { w.close() }
        w.controller.annotateFlatten = { image, _, _, _ in flattened.bump(); return image }
        w.controller.annotateRedactionSourceRead = { _ in decoded += 1; return nil }
        let names = try w.context.names()
        let dates = try names.map { try FileManager.default.attributesOfItem(atPath: w.context.file($0).path)[.modificationDate] as? Date }
        try await w.enter()
        try await w.waitForTitle(true, "File Grant")
        w.becomeKey()
        await w.turns()
        #expect(flattened.value == 0 && decoded == 0)
        #expect(w.ui.panelRequests.isEmpty && w.ui.regrantRequests == 0 && w.ui.failures.isEmpty && w.context.alerts.isEmpty)
        #expect(try w.context.names() == names)
        #expect(try names.map { try FileManager.default.attributesOfItem(atPath: w.context.file($0).path)[.modificationDate] as? Date } == dates)
        // A held answer does not hold the main actor.
        let held = try await Issue1223Window(access: .hold)
        defer { held.close() }
        try await held.access.waitForAsk(1)
        let ran = Issue1223Counter()
        Task { @MainActor in ran.bump() }
        try await issue1221Bounded("main actor ran") { ran.value == 1 }
        held.controller.session.selectAnnotateTool(.arrow)
        held.controller.syncAnnotateUI()
        #expect(try held.context.strip().button(.arrow).state == .on, "the strip still follows the Session")
        #expect(held.access.pending == [0])
    }

    /// A9 (L9): an answer that comes after leaving, or after entering again for another image or the same one, is ignored.
    @Test(.timeLimit(.minutes(3))) func issue1223StaleAnswersIgnored() async throws {
        // (a) After leaving.
        let a = try await Issue1223Window(access: .hold)
        defer { a.close() }
        try await a.access.waitForAsk(1)
        try a.leave()
        try await a.access.answer(.fileGrant, index: 0)
        #expect(!a.controller.session.isAnnotating && a.context.views(AnnotateStripView.self).isEmpty)
        // (b) Another image, both orders.
        for (first, second) in [(AnnotatedCopyAccess.fileGrant, AnnotatedCopyAccess.accessRoot), (.accessRoot, .fileGrant)] {
            let w = try await Issue1223Window(access: .hold)
            defer { w.close() }
            try await w.access.waitForAsk(1)
            try w.leave()
            try await w.show(w.context.second)
            try await w.enter()
            try await w.access.waitForAsk(2)
            #expect(w.access.asked.map(\.lastPathComponent) == ["a.png", "b.png"])
            try await w.access.answer(first, index: 0)
            try w.expectTitle(false, "b.png: a.png's answer \(first) ignored")
            try await w.access.answer(second, index: 1)
            try w.expectTitle(second == .fileGrant, "b.png's own answer \(second)")
        }
        // (c) The same image entered again, the old answer first.
        let c = try await Issue1223Window(access: .hold)
        defer { c.close() }
        try await c.access.waitForAsk(1)
        try c.leave()
        try await c.enter()
        try await c.access.waitForAsk(2)
        try await c.access.answer(.fileGrant, index: 0)
        try c.expectTitle(false, "the old session's answer ignored")
        try await c.access.answer(.accessRoot, index: 1)
        try c.expectTitle(false, "the new session's answer")
    }

    /// A20 (L9, adversary gap 1): the same image entered again, the new answer first; the old one never applies.
    @Test(.timeLimit(.minutes(2))) func issue1223StaleSameFileAnswerAfterTheNewOne() async throws {
        let w = try await Issue1223Window(access: .hold)
        defer { w.close() }
        try await w.access.waitForAsk(1)
        try w.leave()
        try await w.enter()
        try await w.access.waitForAsk(2)
        try await w.access.answer(.accessRoot, index: 1)
        try w.expectTitle(false, "the new answer")
        try await w.access.answer(.fileGrant, index: 0)
        try w.expectTitle(false, "the old answer after it is ignored")
    }

    /// A10 (L10): the grant changes between the title and the click: the save decides for itself, as today.
    @Test(.timeLimit(.minutes(3))) func issue1223SaveDecidesForItself() async throws {
        // The title says 存储… but the folder is a root: written directly, no panel, no error.
        let a = try await Issue1223Window(grant: true, seam: false, access: .answer(.fileGrant))
        defer { a.close() }
        try await a.access.waitForAsk(1)
        try await a.waitForTitle(true, "a stale File Grant answer")
        a.context.mark()
        a.controller.syncAnnotateUI()
        try a.saveButton.performClick(nil)
        try await issue1221Bounded("written directly") {
            a.context.exists("a-annotated.png") && a.controller.session.annotateMode?.isSaving == false
        }
        #expect(a.ui.panelRequests.isEmpty && a.ui.failures.isEmpty && a.ui.regrantRequests == 0)
        // The title says 存储 but only the file is granted: one panel, no second prompt.
        let b = try await Issue1223Window(grant: false, seam: false, access: .answer(.accessRoot))
        defer { b.close() }
        try await b.access.waitForAsk(1)
        try await b.waitForTitle(false, "a stale root answer")
        let out = b.context.base.appendingPathComponent("Out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        b.ui.panelChoice = out.appendingPathComponent("chosen.png")
        b.context.mark()
        b.controller.syncAnnotateUI()
        try b.saveButton.performClick(nil)
        try await issue1221Bounded("written through the panel") {
            FileManager.default.fileExists(atPath: out.appendingPathComponent("chosen.png").path)
                && b.controller.session.annotateMode?.isSaving == false
        }
        #expect(b.ui.panelRequests.count == 1 && b.ui.failures.isEmpty && b.ui.regrantRequests == 0
                && b.context.alerts.isEmpty)
    }

    /// A11 + A22 (L11, OQ-2): from the click until the save ends the title and frame stay, before and after the busy
    /// ring; the save end asks again and its answer, not one from during the save, is shown.
    @Test(.timeLimit(.minutes(3))) func issue1223FrozenDuringASaveAndAskedAgainAtTheEnd() async throws {
        for endAnswer in [AnnotatedCopyAccess.fileGrant, .accessRoot] {
            let w = try await Issue1223Window(access: .answer(.accessRoot))
            defer { w.close() }
            try await w.access.waitForAsk(1)
            try await w.waitForTitle(false, "root")
            w.access.mode = .hold
            try await w.startSave()
            w.becomeKey()
            try await w.access.waitForAsk(2)
            try await w.access.answer(.fileGrant)
            try w.expectTitle(false, "answered during the save, before the ring", busy: true)
            w.clock.advance(0.31)
            #expect(try w.saveButton.accessibilityLabel() == String(localized: "Saving"))
            w.becomeKey()
            try await w.access.waitForAsk(3)
            try await w.access.answer(.fileGrant)
            try w.expectTitle(false, "answered during the save, with the ring", busy: true)
            try await w.finish(.panelCancelled)
            try await w.access.waitForAsk(4)
            try await w.access.answer(endAnswer)
            try w.expectTitle(endAnswer == .fileGrant, "the save end's own answer \(endAnswer)")
        }
    }

    /// A21 (L11, adversary gap 2): the entering ask, still pending at the click, answers during the save: no change
    /// until the save ends; before and after the ring.
    @Test(.timeLimit(.minutes(3))) func issue1223AskPendingAcrossTheClickChangesNothing() async throws {
        for ring in [false, true] {
            let w = try await Issue1223Window(access: .hold)
            defer { w.close() }
            try await w.access.waitForAsk(1)
            try await w.startSave()
            if ring { w.clock.advance(0.31) }
            try await w.access.answer(.fileGrant, index: 0)
            try w.expectTitle(false, "ring=\(ring): the old ask answered during the save", busy: true)
            try await w.finish(.panelCancelled)
            try await w.access.waitForAsk(2)
            try await w.access.answer(.fileGrant)
            try w.expectTitle(true, "ring=\(ring): after the save")
        }
    }

    /// A24 (L7): the save end asks again whatever the result.
    @Test(.timeLimit(.minutes(3))) func issue1223SaveEndAsksForEveryResult() async throws {
        let results: [(String, (Issue1223Window) throws -> AnnotateSaveResult)] = [
            ("saved", { w in
                let url = w.context.file("a-annotated.png")
                try Data([0]).write(to: url)
                return .saved(url)
            }),
            ("cancelled", { _ in .panelCancelled }),
            ("write failed", { _ in .failed(.writeFailed) }),
        ]
        for (name, result) in results {
            let w = try await Issue1223Window(access: .answer(.accessRoot))
            defer { w.close() }
            try await w.access.waitForAsk(1)
            try await w.waitForTitle(false, "\(name): root")
            try await w.startSave()
            let asked = w.access.asked.count
            w.access.mode = .answer(.fileGrant)
            try await w.finish(try result(w))
            try await w.waitForTitle(true, "\(name): asked again at the end")
            #expect(w.access.asked.count == asked + 1, "\(name): one ask at the end")
        }
    }

    /// A23 (L3, L7, adversary gap 4): asking again does not reset the title while the answer is out.
    @Test(.timeLimit(.minutes(2))) func issue1223ReaskDoesNotFlicker() async throws {
        let w = try await Issue1223Window(access: .answer(.fileGrant))
        defer { w.close() }
        try await w.access.waitForAsk(1)
        try await w.waitForTitle(true, "File Grant")
        w.access.mode = .hold
        w.becomeKey()
        try await w.access.waitForAsk(2)
        await w.turns()
        try w.expectTitle(true, "while the new ask is out")
        try await w.access.answer(.fileGrant)
        try w.expectTitle(true, "after the same answer")
    }

    /// A12 (L12): keyboard focus stays where it is when the title changes.
    @Test(.timeLimit(.minutes(2))) func issue1223FocusStaysWhenTheTitleChanges() async throws {
        let w = try await Issue1223Window(access: .hold)
        defer { w.close() }
        try await w.access.waitForAsk(1)
        #expect(w.window.makeFirstResponder(w.controller.canvas))
        try await w.access.answer(.fileGrant)
        try w.expectTitle(true, "answered")
        #expect(w.window.firstResponder === w.controller.canvas)
    }

    /// A13 (L13, L14): the tooltip and accessible name follow the title; the change is not announced; after the ring the
    /// name is the current title, not the one from before.
    @Test(.timeLimit(.minutes(3))) func issue1223TooltipNameAndAfterBusy() async throws {
        #expect(try issue690CatalogValue("Save…", "zh-Hans") == "存储…")
        for start in [AnnotatedCopyAccess.fileGrant, .accessRoot] {
            let w = try await Issue1223Window(access: .answer(start))
            defer { w.close() }
            try await w.access.waitForAsk(1)
            try await w.waitForTitle(start == .fileGrant, "\(start)")
            #expect(w.announcements.isEmpty, "the title is not announced: \(w.announcements)")
            try await w.startSave()
            w.clock.advance(0.31)
            #expect(try w.saveButton.accessibilityLabel() == String(localized: "Saving"))
            w.access.mode = .answer(.fileGrant)
            try await w.finish(.panelCancelled)
            try await w.waitForTitle(true, "\(start): after the ring")
            #expect(try w.saveButton.accessibilityLabel() == Issue1223Window.panel)
            #expect(w.announcements.isEmpty, "\(start): \(w.announcements)")
        }
    }

    /// A14 (L15): ⌘S and the File menu item are unchanged by the title.
    @Test(.timeLimit(.minutes(2))) func issue1223MenuAndShortcutUnchanged() async throws {
        let w = try await Issue1223Window(access: .hold)
        defer { w.close() }
        try await w.access.waitForAsk(1)
        w.context.mark()
        w.controller.syncAnnotateUI()
        func look() throws -> [String] {
            let item = try w.context.item("annotate.save.menu")
            return [item.title, item.keyEquivalent, "\(item.keyEquivalentModifierMask.rawValue)",
                    "\(try w.context.enabled("annotate.save.menu"))"]
        }
        let before = try look()
        try await w.access.answer(.fileGrant)
        try w.expectTitle(true, "answered")
        #expect(try look() == before)
        #expect(before[1] == "s" && before[3] == "true")
        try w.context.perform("annotate.save.menu")
        try await issue1221Bounded("one save") { w.saves.calls.count == 1 }
    }

    /// A15 (L16): two windows are independent.
    @Test(.timeLimit(.minutes(3))) func issue1223TwoWindowsIndependent() async throws {
        let a = try await Issue1223Window(access: .answer(.accessRoot))
        defer { a.close() }
        try await a.access.waitForAsk(1)
        let b = try await Issue1223Window(access: .answer(.fileGrant))
        defer { b.close() }
        try await b.access.waitForAsk(1)
        try await a.waitForTitle(false, "A")
        try await b.waitForTitle(true, "B")
        let bAsked = b.access.asked.count
        a.access.mode = .answer(.fileGrant)
        a.becomeKey()
        try await a.waitForTitle(true, "A after its key")
        await b.turns()
        #expect(b.access.asked.count == bAsked)
        try b.expectTitle(true, "B unchanged")
    }

    /// A16 (law a): with three asks out, every answer order: the latest ask wins, and an older answer never shows after it.
    @Test(.timeLimit(.minutes(3))) func issue1223LatestAskWins() async throws {
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        let w = try await Issue1223Window(access: .answer(.accessRoot))
        defer { w.close() }
        try await w.access.waitForAsk(1)
        try await w.waitForTitle(false, "root")
        for latest in [AnnotatedCopyAccess.fileGrant, .accessRoot] {
            let older: AnnotatedCopyAccess = latest == .fileGrant ? .accessRoot : .fileGrant
            for order in orders {
                // Start from the older answer's title.
                w.access.mode = .answer(older)
                let before = w.access.asked.count
                w.becomeKey()
                try await w.access.waitForAsk(before + 1)
                try await w.waitForTitle(older == .fileGrant, "start \(order)")
                w.access.mode = .hold
                let first = w.access.asked.count
                for n in 1...3 {
                    w.becomeKey()
                    try await w.access.waitForAsk(first + n)
                }
                var latestApplied = false
                for position in order {
                    try await w.access.answer(position == 2 ? latest : older, index: first + position)
                    if position == 2 { latestApplied = true }
                    let shown = try w.saveButton.title == Issue1223Window.panel
                    if latestApplied {
                        #expect(shown == (latest == .fileGrant), "\(order) latest=\(latest): older applied after latest")
                    }
                }
                try w.expectTitle(latest == .fileGrant, "\(order) latest=\(latest)")
            }
        }
    }

    /// A17 (OQ-3): an answer that cannot be read shows 存储, also after 存储…; no alert.
    @Test(.timeLimit(.minutes(2))) func issue1223UnreadableReadsSave() async throws {
        let w = try await Issue1223Window(access: .answer(nil))
        defer { w.close() }
        try await w.access.waitForAsk(1)
        await w.turns()
        try w.expectTitle(false, "unreadable")
        w.access.mode = .answer(.fileGrant)
        w.becomeKey()
        try await w.waitForTitle(true, "File Grant")
        w.access.mode = .answer(nil)
        w.becomeKey()
        try await w.waitForTitle(false, "unreadable again")
        #expect(w.ui.failures.isEmpty && w.context.alerts.isEmpty)
    }

    /// A18 (law b): with the real read and the real save, 存储… shows exactly when the click opens the panel without a
    /// direct write first: a root, a File Grant, and a root after a real refusal.
    @Test(.timeLimit(.minutes(4))) func issue1223TitlePredictsTheRealSave() async throws {
        // A root: 存储, written directly.
        let root = try await Issue1223Window(grant: true, seam: false, access: nil)
        defer { root.close() }
        try await root.waitForRealRead(.accessRoot)
        root.context.mark()
        root.controller.syncAnnotateUI()
        #expect(try root.saveButton.title == Issue1223Window.rest)
        try root.saveButton.performClick(nil)
        try await issue1221Bounded("root: written") { root.context.exists("a-annotated.png") }
        #expect(root.ui.panelRequests.isEmpty && root.ui.regrantRequests == 0)
        // A File Grant: 存储…, one panel, no direct attempt.
        let grant = try await Issue1223Window(grant: false, seam: false, access: nil)
        defer { grant.close() }
        try await grant.waitForTitle(true, "File Grant")
        let out = grant.context.base.appendingPathComponent("Out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        grant.ui.panelChoice = out.appendingPathComponent("x.png")
        grant.context.mark()
        grant.controller.syncAnnotateUI()
        try grant.saveButton.performClick(nil)
        try await issue1221Bounded("grant: written") { FileManager.default.fileExists(atPath: out.appendingPathComponent("x.png").path) }
        #expect(grant.ui.panelRequests.count == 1 && grant.ui.regrantRequests == 0)
        // A root after a refusal: 存储…, the next click goes to the panel without trying the folder first.
        let refused = try await Issue1223Window(grant: true, seam: false, access: nil)
        defer { refused.close() }
        try await refused.waitForRealRead(.accessRoot)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: refused.context.folder.path)
        refused.ui.panelChoice = nil
        refused.context.mark()
        refused.controller.syncAnnotateUI()
        try refused.saveButton.performClick(nil)
        try await issue1221Bounded("refused") { refused.ui.failures.count == 1 && refused.controller.annotateViews.busy == nil }
        try await refused.waitForTitle(true, "after the refusal")
        let refusedOut = refused.context.base.appendingPathComponent("Out")
        try FileManager.default.createDirectory(at: refusedOut, withIntermediateDirectories: true)
        refused.ui.panelChoice = refusedOut.appendingPathComponent("y.png")
        refused.context.mark(CGRect(x: 300, y: 300, width: 40, height: 40))
        refused.controller.syncAnnotateUI()
        try refused.saveButton.performClick(nil)
        try await issue1221Bounded("refused: written through the panel") {
            FileManager.default.fileExists(atPath: refusedOut.appendingPathComponent("y.png").path)
        }
        #expect(refused.ui.panelRequests.count == 2 && refused.ui.regrantRequests == 1, "no second direct attempt")
    }

    /// A19: the catalog and the runtime layout in both languages: whole, one line, 12 pt, ≥2 pt free each side in 44.
    @Test(.timeLimit(.minutes(2))) func issue1223CatalogAndLayoutFitBothLanguages() async throws {
        #expect(try issue690CatalogValue("Save…", "en") == "Save…")
        #expect(try issue690CatalogValue("Save…", "zh-Hans") == "存储…")
        #expect(try issue690CatalogValue("Save", "zh-Hans") == "存储")
        let w = try await Issue1223Window(access: .answer(.fileGrant))
        defer { w.close() }
        try await w.access.waitForAsk(1)
        try await w.waitForTitle(true, "File Grant")
        let button = try w.saveButton
        for language in ["en", "zh-Hans"] {
            let title = try issue690CatalogValue("Save…", language)
            button.title = title
            let font = try #require(button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            #expect(font.pointSize == 12, "\(language)")
            let text = ceil((title as NSString).size(withAttributes: [.font: font]).width)
            let measure = layoutButtonMeasure(intrinsicWidth: text, textWidth: text, frame: button.frame.size)
            expectLayoutFits(measure, view: button, shown: title, locale: language,
                             test: "issue1223CatalogAndLayoutFitBothLanguages")
            #expect(text + 4 <= button.frame.width && button.frame.width == 44, "\(language): \(text) in \(button.frame)")
        }
    }
}
