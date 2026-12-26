import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1222 r1b (P7-11, EDIT-08; spec #1218): the two risks the delegator asked to settle before the audit.
// 1. A save while leaving writes into the open folder, so the watcher's refresh within the 3 s is the normal case: the
//    viewer HUD keeps its 3 s, its hold and its focus through it (also when the refresh comes before the HUD shows, and
//    for the image change of OQ-4). The refreshes are the real FSEvents watcher's, waited for until the folder lists the
//    copy. Only another image, ⌘E, the Grid, the viewer's top bar or the window closing remove it (Issue1222SaveHUDTests).
// 2. With the viewer sidebar or the Inspector taking room, the HUD centres in the area the viewer shows the image in
//    (the canvas), not in the whole window, and follows when that area changes.
// Helpers from Issue1222SaveHUDTests.swift.

@MainActor private extension Issue1222Window {
    /// The folder's watched snapshot lists `name` (the refresh has come).
    func listed(_ name: String) -> Bool {
        controller.session.folderScan?.sourceSnapshot?.navigationEntries.contains { $0.url.lastPathComponent == name } == true
    }
    /// Writes a real PNG named `name` into the open folder and waits until the watcher's refresh lists it.
    func addToFolder(_ name: String) async throws -> URL {
        let url = context.file(name)
        try Data(contentsOf: context.first).write(to: url)
        try await issue1222Wait("the folder lists \(name)") { self.listed(name) }
        try await context.settle()
        return url
    }
    /// The canvas: the area the viewer shows the image in, in the content's top-left points.
    var imageArea: CGRect { context.topLeft(controller.canvas) }
}

@MainActor @Suite(.serialized) struct Issue1222R1BTests {

    /// Risk 1: the refresh adding the written copy comes while the viewer HUD shows, held by the pointer and focused:
    /// the same HUD stays, held and focused; released after its 3 s it goes at once. A second save whose refresh comes
    /// unheld still gets its full 3 s.
    @Test(.timeLimit(.minutes(3))) func issue1222R1BRefreshWhileTheViewerHUDShows() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try w.leaveWithSave()
        try await w.waitForSave()
        let url = w.context.file("a-annotated.png")
        try await w.finish(.saved(url))
        let hud = try #require(w.savedHUD, "the viewer HUD")
        try #require(hud.placement == .viewer && !w.annotating && !w.listed("a-annotated.png"))
        w.window.makeFirstResponder(w.controller.canvas)
        try w.tab()
        try #require(w.window.firstResponder === hud.finderButton)
        try w.hover(hud)
        let shown = w.controller.session.imageLoader.generation
        _ = try await w.addToFolder("a-annotated.png")
        #expect(w.controller.session.imageLoader.generation == shown && w.controller.session.imageLoader.fileURL == w.context.first,
                "the same image stays shown")
        #expect(w.savedHUD === hud && hud.superview != nil, "the refresh keeps the HUD")
        #expect(w.window.firstResponder === hud.finderButton && hud.isHeld, "and its focus and hold")
        w.clock.advance(4)
        try w.unhover(hud)
        #expect(w.savedHUD === hud, "focus still holds it")
        try w.tab()
        #expect(w.hud == nil && hud.superview == nil, "released after 3 s: gone at once")
        w.expectCanvasFocus("after the release")
        // Unheld: the refresh changes nothing of its 3 s.
        w.controller.enterAnnotateMode()
        w.context.mark(CGRect(x: 300, y: 300, width: 100, height: 100))
        try w.leaveWithSave()
        try await w.waitForSave(2)
        try await w.finish(.saved(w.context.file("a-annotated-2.png")))
        let second = try #require(w.savedHUD)
        w.clock.advance(1)
        _ = try await w.addToFolder("a-annotated-2.png")
        w.clock.advance(1.99)
        #expect(w.savedHUD === second, "2.99 s after the write")
        w.clock.advance(0.02)
        #expect(w.hud == nil, "3 s after the write")
    }

    /// Risk 1: the refresh comes before the HUD shows (while the save is still being handled in Annotate Mode): the
    /// HUD shows on the viewer and keeps its full 3 s; a later refresh does not remove it either.
    @Test(.timeLimit(.minutes(3))) func issue1222R1BRefreshBeforeTheViewerHUDShows() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        try w.leaveWithSave()
        try await w.waitForSave()
        let url = try await w.addToFolder("a-annotated.png")
        try #require(w.annotating && w.savedHUD == nil)
        try await w.finish(.saved(url))
        let hud = try #require(w.savedHUD, "shown on the viewer after the refresh")
        #expect(hud.placement == .viewer && !w.annotating)
        _ = try await w.addToFolder("later.png")
        w.clock.advance(2.99)
        #expect(w.savedHUD === hud, "a refresh after it shows changes nothing")
        w.clock.advance(0.02)
        #expect(w.hud == nil)
    }

    /// Risk 1, OQ-4: a save that left for another image; the refresh comes while the save is still held, before the
    /// new image is there, and another one after the HUD shows on it: the HUD shows once, names the copy, and goes 3 s
    /// after the write. fix1 F1: the open request itself asks to leave and goes on (the HUD belongs to that request).
    @Test(.timeLimit(.minutes(3))) func issue1222R1BRefreshAroundAnImageChange() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.context.mark()
        w.ui.answer = .save
        w.controller.openInput([w.context.second])
        try await w.waitForSave()
        let url = try await w.addToFolder("a-annotated.png")
        try #require(w.annotating && w.savedHUD == nil, "the refresh came while the save is held")
        try await w.finish(.saved(url))
        #expect(!w.annotating && w.savedHUD == nil, "still waiting for the new image")
        try await issue1222Wait("b.png shown") {
            w.controller.session.imageStatus == .showing && w.controller.session.imageLoader.fileURL == w.context.second
        }
        try await w.context.settle()
        let hud = try #require(w.savedHUD, "shown once b.png is there")
        #expect(hud.fileName == "a-annotated.png" && w.announcements == [w.sentence("a-annotated.png")])
        _ = try await w.addToFolder("later.png")
        #expect(w.savedHUD === hud && w.announcements.count == 1, "the refresh keeps it; no second announcement")
        w.clock.advance(2.99)
        #expect(w.savedHUD === hud)
        w.clock.advance(0.02)
        #expect(w.hud == nil, "3 s from the write")
    }

    /// Risk 2 (M1): the viewer sidebar shown before Annotate Mode is back after a save that left it; the HUD centres in
    /// the canvas beside it, never over it, and follows when the sidebar hides and when the Inspector opens; neither
    /// removes it.
    @Test(.timeLimit(.minutes(3))) func issue1222R1BViewerHUDCentresInTheImageArea() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let content = w.context.content
        try w.context.escape()
        try await issue1222Wait("left with nothing to save") { !w.annotating }
        // The viewer sidebar belongs to a viewing entered from the folder's grid (#444).
        w.controller.openGrantedFolder(w.context.folder)
        try await issue1222Wait("the grid") {
            w.controller.gridSearchAvailable && (issue1221Views(GridBrowserView.self, in: content).first?.displayedItemIDs.count ?? 0) > 0
        }
        let grid = try #require(issue1221Views(GridBrowserView.self, in: content).first)
        w.controller.session.select(try #require(grid.displayedItemIDs.first))
        grid.synchronizeSelection(w.controller.session.selection)
        _ = w.controller.route(.enter, from: .key)
        try await issue1222Wait("a.png in the viewer") {
            w.controller.session.mode == .viewing && w.controller.session.previewSet != nil
                && w.controller.session.imageLoader.phase == .settled && w.controller.hasImage
        }
        try #require(w.controller.session.imageLoader.fileURL?.lastPathComponent == "a.png")
        try #require(w.controller.session.canToggleViewerSidebar, "the folder's image has a viewer sidebar")
        w.controller.session.perform(intent: .toggleSidebar)
        try await issue1222Wait("the sidebar takes room") {
            content.layoutSubtreeIfNeeded()
            return w.controller.session.isViewerSidebarShown && w.imageArea.minX > 0
        }
        w.controller.enterAnnotateMode()
        try #require(w.annotating)
        w.window.makeFirstResponder(w.controller.canvas)
        w.context.mark()
        try w.leaveWithSave()
        try await w.waitForSave()
        try await w.finish(.saved(try w.written("a-annotated.png")))
        try await issue1222Wait("saved and left") { !w.annotating && w.savedHUD != nil }
        let hud = try #require(w.savedHUD)
        try await issue1222Wait("the sidebar is back") {
            content.layoutSubtreeIfNeeded()
            return w.controller.session.isViewerSidebarShown && w.imageArea.minX > 0
        }
        func expectCentred(_ note: String, sourceLocation: SourceLocation = #_sourceLocation) {
            content.layoutSubtreeIfNeeded()
            let area = w.imageArea, frame = w.context.topLeft(hud)
            #expect(abs(frame.midX - area.midX) <= 0.5 && abs(frame.midY - area.midY) <= 0.5,
                    "\(note): \(frame) in \(area)", sourceLocation: sourceLocation)
            #expect(area.insetBy(dx: 15.5, dy: 15.5).contains(frame), "\(note): inside with margins \(frame) in \(area)",
                    sourceLocation: sourceLocation)
            #expect(w.savedHUD === hud, "\(note): the panels never remove it", sourceLocation: sourceLocation)
        }
        expectCentred("beside the sidebar")
        w.controller.session.perform(intent: .toggleSidebar)
        try await issue1222Wait("the sidebar hidden") {
            content.layoutSubtreeIfNeeded()
            return !w.controller.session.isViewerSidebarShown && w.imageArea.minX == 0
        }
        expectCentred("the sidebar hidden")
        let whole = w.imageArea
        #expect(w.controller.route(.inspector, from: .key))
        try await issue1222Wait("the Inspector takes room") {
            content.layoutSubtreeIfNeeded()
            return w.imageArea.width < whole.width
        }
        expectCentred("the Inspector open")
    }
}
