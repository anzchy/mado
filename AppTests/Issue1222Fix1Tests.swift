import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1222 fix1 (P7-11, EDIT-08; spec #1218; audit r1 F1): a save that left Annotate Mode for another image holds its HUD
// back for the one open request the leave let go on. It shows only when that request's image shows; it is dropped for
// good when that request fails, is superseded, ends without an image, or the window goes to the Grid. Every leave here is
// the real one: the open request itself asks, 存储 runs through the held save seam, and the request goes on as `retry`.
// Helpers from Issue1222SaveHUDTests.swift.

@MainActor private extension Issue1222Window {
    /// A real PNG in the folder (a copy of a.png) under `name`.
    func realPNG(_ name: String) throws -> URL {
        let url = context.file(name)
        try Data(contentsOf: context.first).write(to: url)
        return url
    }
    /// A mark, then `open` (an open request) asks to leave; 存储, written as a real PNG named `name`: the request goes on.
    func leaveWithSave(for open: () -> Void, name: String = "a-annotated.png") async throws {
        context.mark()
        ui.answer = .save
        open()
        try await waitForSave()
        try await finish(.saved(try realPNG(name)))
        try #require(!annotating, "the leave went on")
    }
    func waitShowing(_ url: URL) async throws {
        try await issue1222Wait("\(url.lastPathComponent) shown") {
            self.controller.session.imageStatus == .showing && self.controller.session.imageLoader.fileURL == url
                && self.controller.session.mode == .viewing
        }
        try await context.settle()
    }
    /// No save HUD now and none later: nothing shown, nothing announced, also once the 3 s have passed.
    func expectNoHUDEver(_ note: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(savedHUD == nil && shownHUDs.isEmpty && announcements.isEmpty, "\(note): no HUD, no announcement",
                sourceLocation: sourceLocation)
        clock.advance(5)
        #expect(savedHUD == nil && shownHUDs.isEmpty && announcements.isEmpty, "\(note): nothing later",
                sourceLocation: sourceLocation)
    }
    /// The folder's watched snapshot lists `name`.
    func folderLists(_ name: String) -> Bool {
        controller.session.folderScan?.sourceSnapshot?.navigationEntries.contains { $0.url.lastPathComponent == name } == true
    }
}

@MainActor @Suite(.serialized) struct Issue1222Fix1Tests {

    /// 1. The leave went on to B; B fails to load (a truncated PNG: admitted, then its decode fails); C shows within the
    /// 3 s: no HUD over the failure or over C, no announcement, now or later.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1FailedRequestThenAnotherImage() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let broken = w.context.file("broken.png")
        let data = try Data(contentsOf: w.context.first)
        try data.prefix(data.count / 3).write(to: broken)
        try await w.leaveWithSave(for: { w.controller.openInput([broken]) })
        try await issue1222Wait("broken.png failed") {
            if case .failed = w.controller.session.imageStatus { return w.controller.session.imageLoader.fileURL == broken }
            return false
        }
        #expect(w.savedHUD == nil, "no HUD over the failure")
        // An open whose probe sees another load start drops itself (ViewerInputAdmission); let the failure settle first.
        try await w.context.settle()
        try await Task.sleep(for: .milliseconds(1500))
        w.controller.openInput([w.context.second])
        try await w.waitShowing(w.context.second)
        w.expectNoHUDEver("C after the failed B")
    }

    /// 1b. The leave went on to B; B ends without an image (nobody may read it: no load starts, a.png stays); C shows
    /// within the 3 s: no HUD over a.png or over C.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1RequestEndsWithoutAnImage() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let shut = try w.realPNG("shut.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: shut.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: shut.path) }
        let left = w.controller.session.imageLoader.generation
        try await w.leaveWithSave(for: { w.controller.openInput([shut]) })
        try await w.context.settle()
        try await Task.sleep(for: .milliseconds(600))
        #expect(w.controller.session.imageLoader.generation == left && w.savedHUD == nil, "a.png stays, no HUD")
        w.controller.openInput([w.context.second])
        try await w.waitShowing(w.context.second)
        w.expectNoHUDEver("C after B ended without an image")
    }

    /// 2. The leave went on to B; C supersedes B before B shows: no HUD over C.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1SupersededRequest() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let c = try w.realPNG("c.png")
        try await w.leaveWithSave(for: { w.controller.openInput([w.context.second]) })
        w.controller.openInput([c])
        try await w.waitShowing(c)
        w.expectNoHUDEver("C superseded B")
        #expect(w.controller.session.imageLoader.fileURL == c, "B never shows after it was superseded")
    }

    /// 3. B superseded by C, then B opened again within the 3 s: no HUD over the second B (another request).
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1SupersededThenTheSameImageAgain() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let c = try w.realPNG("c.png")
        try await w.leaveWithSave(for: { w.controller.openInput([w.context.second]) })
        w.controller.openInput([c])
        try await w.waitShowing(c)
        #expect(w.savedHUD == nil, "none over C")
        w.clock.advance(1)
        w.controller.openInput([w.context.second])
        try await w.waitShowing(w.context.second)
        w.expectNoHUDEver("B opened again")
    }

    /// 4. A folder open instead of an image: the folder opens on its Grid, which drops the HUD for good; entering one of
    /// its images within the 3 s (b.png, another load than the image the save left) shows none either.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1FolderOpenDropsIt() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let content = w.context.content
        try await w.leaveWithSave(for: { w.controller.openGrantedFolder(w.context.folder) })
        try await issue1222Wait("the grid") {
            w.controller.gridSearchAvailable && (issue1221Views(GridBrowserView.self, in: content).first?.displayedItemIDs.count ?? 0) > 0
        }
        #expect(w.savedHUD == nil && w.shownHUDs.isEmpty, "none on the Grid")
        let grid = try #require(issue1221Views(GridBrowserView.self, in: content).first)
        let entry = try #require(w.controller.session.folderScan?.sourceSnapshot?.navigationEntries
            .first { $0.url.lastPathComponent == "b.png" })
        w.controller.session.select(entry.itemID)
        grid.synchronizeSelection(w.controller.session.selection)
        w.clock.advance(1)
        _ = w.controller.route(.enter, from: .key)
        try await issue1222Wait("b.png in the viewer") {
            w.controller.session.mode == .viewing && w.controller.session.imageStatus == .showing
                && w.controller.session.imageLoader.fileURL?.lastPathComponent == "b.png"
        }
        try await w.context.settle()
        w.expectNoHUDEver("the folder's image after the Grid")
    }

    /// 5. B shows normally: the HUD shows once on B, names the copy, survives the folder refreshes around it (the
    /// written copy's, and another after it shows), and goes 3 s after the write.
    @Test(.timeLimit(.minutes(3))) func issue1222Fix1RequestedImageShowsIt() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        try await w.leaveWithSave(for: { w.controller.openInput([w.context.second]) })
        try await w.waitShowing(w.context.second)
        try await issue1222Wait("the folder lists the written copy") { w.folderLists("a-annotated.png") }
        try await w.context.settle()
        let hud = try #require(w.savedHUD, "shown on B")
        #expect(hud.placement == .viewer && hud.fileName == "a-annotated.png")
        #expect(w.announcements == [w.sentence("a-annotated.png")])
        try Data(contentsOf: w.context.first).write(to: w.context.file("later.png"))
        try await issue1222Wait("the folder lists later.png") { w.folderLists("later.png") }
        try await w.context.settle()
        #expect(w.savedHUD === hud && w.announcements.count == 1, "the refresh keeps it")
        w.clock.advance(2.99)
        #expect(w.savedHUD === hud)
        w.clock.advance(0.02)
        #expect(w.hud == nil, "3 s from the write")
    }
}
