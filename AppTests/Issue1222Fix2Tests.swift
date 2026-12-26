import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1222 fix2 (P7-11, EDIT-08; spec #1218; confirm audit F1 PARTIAL): a new open request's first image gets the held-back
// save HUD whatever File Preview Set was shown before, also the same members again; a step in the set shown at the leave
// still drops it. The window starts in Annotate Mode on a.png with nothing drawn. Helpers from Issue1222SaveHUDTests.swift.

@MainActor private extension Issue1222Window {
    func png2(_ name: String) throws -> URL {
        let url = context.file(name)
        try Data(contentsOf: context.first).write(to: url)
        return url
    }
    /// A mark, then `open` asks to leave; 存储, written as a real PNG: the request goes on.
    func leave2(for open: () -> Void) async throws {
        context.mark()
        ui.answer = .save
        open()
        try await waitForSave()
        try await finish(.saved(try png2("a-annotated.png")))
        try #require(!annotating, "the leave went on")
    }
    func shows2(_ url: URL) async throws {
        try await issue1222Wait("\(url.lastPathComponent) shown") {
            self.controller.session.imageStatus == .showing && self.shown2 == url.resolvingSymlinksInPath().path
                && self.controller.session.mode == .viewing
        }
        try await context.settle()
    }
    var shown2: String? { controller.session.imageLoader.fileURL?.resolvingSymlinksInPath().path }
    /// Opens [d, e] as a File Preview Set with nothing drawn (Annotate Mode leaves without asking) and shows d.
    func openSet(_ files: [URL]) async throws {
        controller.openInput(files)
        try await shows2(files[0])
        try #require(controller.session.filePreviewSet?.members == files, "a File Preview Set")
    }
    func expectHUDOn(_ note: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(savedHUD?.placement == .viewer && savedHUD?.fileName == "a-annotated.png", "\(note): the HUD shows",
                sourceLocation: sourceLocation)
        #expect(announcements == [sentence("a-annotated.png")], "\(note): announced once", sourceLocation: sourceLocation)
    }
}

@MainActor @Suite(.serialized) struct Issue1222Fix2Tests {

    /// 1. The audit's trace: [d, e] open, → to e, ⌘E, a mark, Open… [d, e] again, 存储: the HUD shows on d.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix2ReopenTheSameSetFromALaterMember() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let d = try w.png2("d.png"), e = try w.png2("e.png")
        try await w.openSet([d, e])
        _ = w.controller.route(.next, from: .key)
        try await w.shows2(e)
        w.controller.enterAnnotateMode()
        try #require(w.annotating)
        try await w.leave2(for: { w.controller.openInput([d, e]) })
        try await w.shows2(d)
        #expect(w.controller.session.filePreviewSet?.index == 0, "the new request's set, from its first file")
        w.expectHUDOn("the same set reopened from e")
    }

    /// 2. The same set reopened from its first member: [d, e] open on d, ⌘E, a mark, Open… [d, e], 存储: the HUD on d.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix2ReopenTheSameSetFromItsFirstMember() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let d = try w.png2("d.png"), e = try w.png2("e.png")
        try await w.openSet([d, e])
        w.controller.enterAnnotateMode()
        try #require(w.annotating)
        try await w.leave2(for: { w.controller.openInput([d, e]) })
        try await w.shows2(d)
        w.expectHUDOn("the same set reopened from d")
    }

    /// 3. A step in the set shown at the leave while the request is pending still drops the HUD. A multi-file request
    /// sets its set and opens its first file at once (nothing to wait on), so the pending request here is a single
    /// file, b.png, whose probe is held: [d, e] open on d, ⌘E, a mark, Open… b.png, 存储; → steps the old set to e.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix2StepInTheOldSetWhileTheRequestIsPending() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let d = try w.png2("d.png"), e = try w.png2("e.png")
        try await w.openSet([d, e])
        w.controller.enterAnnotateMode()
        try #require(w.annotating)
        let gate = Issue1222ProbeGate("b.png")
        defer { gate.release() }
        w.controller.inputProbeHold = { url in await gate.pass(url) }
        try await w.leave2(for: { w.controller.openInput([w.context.second]) })
        try await issue1222Wait("b.png's probe is out") { gate.reached }
        _ = w.controller.route(.next, from: .key)
        try await w.shows2(e)
        #expect(w.savedHUD == nil, "none over e.png")
        gate.release()
        try await w.context.settle()
        try await Task.sleep(for: .milliseconds(600))
        #expect(w.savedHUD == nil && w.shownHUDs.isEmpty && w.announcements.isEmpty, "none after the release either")
        w.clock.advance(5)
        #expect(w.savedHUD == nil && w.shownHUDs.isEmpty && w.announcements.isEmpty, "nothing later")
    }
}
