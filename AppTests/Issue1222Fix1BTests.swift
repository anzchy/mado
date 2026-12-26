import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1222 fix1b (P7-11, EDIT-08; spec #1218; audit r1 F1, browsing): the held-back save HUD is dropped when the request
// the leave let go on ends without its image, and when any navigation other than that request's own load comes first.
// A's folder holds a-annotated.png (the written copy), a.png, b.png and the request's own images (d.png, e.png, junk.png),
// so → from a.png is b.png. Browsing uses the window's real route. Helpers from Issue1222SaveHUDTests.swift.

/// Holds an input open's probe for one file name until released (through the window's test-only probe hold).
@MainActor final class Issue1222ProbeGate {
    let name: String
    private(set) var reached = false
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ name: String) { self.name = name }
    func pass(_ url: URL) async {
        guard url.lastPathComponent == name, !released else { return }
        reached = true
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        released = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@MainActor private extension Issue1222Window {
    func png1b(_ name: String) throws -> URL {
        let url = context.file(name)
        try Data(contentsOf: context.first).write(to: url)
        return url
    }
    /// A mark, then `open` asks to leave; 存储, written as a real PNG: the request goes on.
    func leave1b(for open: () -> Void) async throws {
        context.mark()
        ui.answer = .save
        open()
        try await waitForSave()
        try await finish(.saved(try png1b("a-annotated.png")))
        try #require(!annotating, "the leave went on")
    }
    func shows1b(_ url: URL) async throws {
        try await issue1222Wait("\(url.lastPathComponent) shown") {
            // A browse loads the folder's own URL for the file (another spelling of the same path): compare resolved paths.
            self.controller.session.imageStatus == .showing && self.shown1b == url.resolvingSymlinksInPath().path
                && self.controller.session.mode == .viewing
        }
        try await context.settle()
    }
    var shown1b: String? { controller.session.imageLoader.fileURL?.resolvingSymlinksInPath().path }
    func browse(_ command: CommandID) {
        _ = controller.route(command, from: .key)
    }
    func expectNoHUD1b(_ note: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(savedHUD == nil && shownHUDs.isEmpty && announcements.isEmpty, "\(note): no HUD, no announcement",
                sourceLocation: sourceLocation)
        clock.advance(5)
        #expect(savedHUD == nil && shownHUDs.isEmpty && announcements.isEmpty, "\(note): nothing later",
                sourceLocation: sourceLocation)
    }
}

@MainActor @Suite(.serialized) struct Issue1222Fix1BTests {

    /// 1. The leave went on to B, which is unsupported (a notice; no load, a.png stays); → to b.png within the 3 s:
    /// no HUD, no announcement.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1BUnsupportedRequestThenBrowse() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let junk = w.context.file("junk.png")
        try Data("not an image".utf8).write(to: junk)
        let left = w.controller.session.imageLoader.generation
        try await w.leave1b(for: { w.controller.openInput([junk]) })
        try await w.context.settle()
        try await Task.sleep(for: .milliseconds(600))
        try #require(w.controller.session.imageLoader.generation == left && w.savedHUD == nil, "a.png stays, no HUD")
        w.clock.advance(1)
        w.browse(.next)
        try await w.shows1b(w.context.second)
        w.expectNoHUD1b("→ after B ended without an image")
    }

    /// 2. → to b.png while B's probe is held: no HUD; B does not show later either.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1BBrowseWhileTheProbeIsOut() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let gate = Issue1222ProbeGate("d.png")
        defer { gate.release() }
        w.controller.inputProbeHold = { url in await gate.pass(url) }
        let d = try w.png1b("d.png")
        try await w.leave1b(for: { w.controller.openInput([d]) })
        try await issue1222Wait("d.png's probe is out") { gate.reached }
        w.browse(.next)
        try await w.shows1b(w.context.second)
        #expect(w.savedHUD == nil, "none over b.png")
        gate.release()
        try await w.context.settle()
        try await Task.sleep(for: .milliseconds(600))
        #expect(w.shown1b == w.context.second.resolvingSymlinksInPath().path, "B does not show later")
        w.expectNoHUD1b("→ while the probe was out")
    }

    /// 3. B opens normally and the HUD shows on it; ← within the 3 s goes to b.png and removes it.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1BRequestShowsThenBrowse() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let d = try w.png1b("d.png")
        try await w.leave1b(for: { w.controller.openInput([d]) })
        try await w.shows1b(d)
        let hud = try #require(w.savedHUD, "shown on B")
        #expect(hud.placement == .viewer && w.announcements == [w.sentence("a-annotated.png")])
        w.clock.advance(1)
        w.browse(.previous)
        try await w.shows1b(w.context.second)
        #expect(w.savedHUD == nil && hud.superview == nil, "the browse removes it")
        w.clock.advance(5)
        #expect(w.shownHUDs.isEmpty && w.announcements.count == 1)
    }

    /// 4. A multi-file open (a File Preview Set) for the leave: the HUD shows on its first file; stepping in the set
    /// removes it.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1BFilePreviewSetRequest() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let d = try w.png1b("d.png"), e = try w.png1b("e.png")
        try await w.leave1b(for: { w.controller.openInput([d, e]) })
        try await w.shows1b(d)
        try #require(w.controller.session.filePreviewSet?.members == [d, e], "a File Preview Set")
        let hud = try #require(w.savedHUD, "shown on its first file")
        #expect(hud.fileName == "a-annotated.png" && w.announcements.count == 1)
        w.clock.advance(1)
        w.browse(.next)
        try await w.shows1b(e)
        #expect(w.savedHUD == nil && hud.superview == nil, "stepping in the set removes it")
        w.clock.advance(5)
        #expect(w.shownHUDs.isEmpty && w.announcements.count == 1)
    }
}
