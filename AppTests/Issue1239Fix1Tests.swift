import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1239 fix1 (OPEN-05; audit r1 F1, M1): while a single-file open's probe is out, the user's newest choice wins. A grid
// item, a sidebar folder and Return to Folder retire the probe: it opens nothing later, shows no notice and leaves the
// loader alone. Automatic folder-scan work does not retire it: a folder refresh that reopens a failed image (the event
// that changes the loader generation after a truncated PNG fails) and a deleted image's refresh leave it to open.
// Only 1 fails before this fix: a first folder entry (2, and 3 once its root lookup ends) already ends input navigation
// through beginFolderEntry; 2 and 3 guard that, and the Session's fence makes 3 hold from the moment of the choice.
// The window is Issue690Context's: a granted folder Trip with a.png, b.png and d.png, a.png shown.

@MainActor private final class Issue1239Window {
    let context: Issue690Context
    let controller: CanvasWindowController
    let gate = Issue1222ProbeGate("d.png")
    var finished: [[URL]] = []
    var d: URL { context.file("d.png") }

    /// `prepare` runs after the folder's files are written and before the window opens and scans it.
    init(prepare: (Issue690Context) throws -> Void = { _ in }) async throws {
        context = try await Issue690Context(existing: ["d.png"])
        try prepare(context)
        controller = try await context.open()
        let gate = gate
        controller.inputProbeHold = { url in await gate.pass(url) }
        controller.inputOpenFinished = { [weak self] urls in self?.finished.append(urls) }
    }
    func close() { gate.release(); context.close() }

    /// Opens d.png on its own and returns once its probe is held.
    func holdD() async throws {
        controller.openInput([d])
        try await issue1222Wait("d.png's probe is out") { self.gate.reached }
    }
    /// Lets d.png's probe go on and returns once its open has ended.
    func releaseD() async throws {
        gate.release()
        try await issue1222Wait("d.png's open ended") { self.finished.contains([self.d]) }
    }
    var shown: String? { controller.session.imageLoader.fileURL?.resolvingSymlinksInPath().lastPathComponent }
    func showing(_ name: String) -> Bool {
        controller.session.mode == .viewing && controller.session.imageStatus == .showing && shown == name
    }
    func lists(_ name: String) -> Bool {
        controller.session.folderScan?.sourceSnapshot?.navigationEntries.contains { $0.url.lastPathComponent == name } == true
    }
    func onGrid() -> Bool { controller.session.mode == .browsing && controller.session.imageLoader.fileURL == nil }
    /// The grid of `folder`, read to the end and showing its thumbnails.
    func gridShows(_ folder: URL) -> Bool {
        guard onGrid(), controller.gridSearchAvailable, let scan = controller.session.folderScan, !scan.isScanning,
              let source = scan.sourceSnapshot, source.isComplete,
              source.version.folder.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath() else { return false }
        return context.views(GridBrowserView.self).first?.displayedItemIDs.isEmpty == false
    }
    func toGrid() async throws {
        controller.session.returnToSource()
        try await issue1222Wait("the folder's grid") { self.gridShows(self.context.folder) }
    }
    /// The late probe opened nothing and showed nothing: no notice sheet, the loader not on d.png.
    func expectRetired(_ note: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(shown != "d.png", "\(note): d.png never opens", sourceLocation: sourceLocation)
        #expect(controller.window?.representedURL?.lastPathComponent != "d.png", "\(note): not the window's file",
                sourceLocation: sourceLocation)
        #expect(controller.window?.attachedSheet == nil, "\(note): no notice", sourceLocation: sourceLocation)
    }
}

@MainActor @Suite(.serialized) struct Issue1239Fix1Tests {

    /// 1. In the folder grid, b.png opened (↩ on the selected thumbnail) while d.png's probe is out: b.png stays.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix1ThumbnailDuringProbe() async throws {
        let w = try await Issue1239Window()
        defer { w.close() }
        try await w.toGrid()
        let names = w.controller.session.folderScan?.sourceSnapshot?.navigationEntries.map(\.url.lastPathComponent)
        let entry = try #require(w.controller.session.folderScan?.sourceSnapshot?.navigationEntries
            .first { $0.url.lastPathComponent == "b.png" }, "the grid lists b.png: \(String(describing: names))")
        try await w.holdD()
        w.controller.session.select(entry.itemID)
        let grid = try #require(w.context.views(GridBrowserView.self).first)
        grid.synchronizeSelection(w.controller.session.selection)
        #expect(w.controller.route(.enter, from: .key))
        try await issue1222Wait("b.png in the viewer") { w.showing("b.png") }
        try await w.releaseD()
        #expect(w.showing("b.png"), "the thumbnail's image stays")
        w.expectRetired("thumbnail")
    }

    /// 2. A sidebar folder chosen while d.png's probe is out: its grid stays.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix1FolderChoiceDuringProbe() async throws {
        let w = try await Issue1239Window(prepare: { context in
            let sub = context.folder.appendingPathComponent("Sub")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data(contentsOf: context.first).write(to: sub.appendingPathComponent("s.png"))
        })
        defer { w.close() }
        try await w.holdD()
        let shell = try #require(w.context.views(GridShellView.self).first)
        shell.onSelectFolder?(w.context.folder.appendingPathComponent("Sub"))
        let sub = w.context.folder.appendingPathComponent("Sub")
        try await issue1222Wait("Sub's grid") { w.gridShows(sub) }
        try await w.releaseD()
        #expect(w.onGrid() && w.lists("s.png"), "the chosen folder's grid stays, no image over it")
        w.expectRetired("sidebar folder")
    }

    /// 3. Return to Folder (返回网格 on an image opened on its own) while d.png's probe is out: the folder's grid stays.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix1ReturnToFolderDuringProbe() async throws {
        let w = try await Issue1239Window()
        defer { w.close() }
        try await w.holdD()
        w.controller.session.perform(intent: .returnToGrid)
        try await issue1222Wait("the folder's grid") { w.gridShows(w.context.folder) }
        try await w.releaseD()
        #expect(w.onGrid(), "the grid stays, no image over it")
        w.expectRetired("return to folder")
    }

    /// 4. The shown a.png deleted while d.png's probe is out: the folder refresh that follows is automatic work and is
    /// not a choice; d.png, the newest choice, still opens.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix1DeletionRefreshKeepsProbe() async throws {
        let w = try await Issue1239Window()
        defer { w.close() }
        try await w.holdD()
        try FileManager.default.removeItem(at: w.context.first)
        try await issue1222Wait("the refresh without a.png") { !w.lists("a.png") && w.lists("b.png") }
        try await w.releaseD()
        try await issue1222Wait("d.png shown") { w.showing("d.png") }
        #expect(w.controller.window?.attachedSheet == nil, "no notice")
    }

    /// 5. (M1) A truncated PNG fails; d.png is opened at once and its probe is held. A file added to the folder makes
    /// the watched folder refresh, and the refresh reopens the failed image (`observeGridSnapshot`, a folder-scan open):
    /// the loader generation changes while the probe is out, as it did ~1.5 s after the failure in the ticket.
    /// d.png still opens.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix1RefreshReopeningFailedImageKeepsProbe() async throws {
        let w = try await Issue1239Window(prepare: { context in
            let data = try Data(contentsOf: context.first)
            try data.prefix(data.count / 3).write(to: context.file("broken.png"))
        })
        defer { w.close() }
        let broken = w.context.file("broken.png")
        w.controller.openInput([broken])
        try await issue1222Wait("broken.png failed with its folder scanned") {
            guard case .failed = w.controller.session.imageStatus else { return false }
            return w.shown == "broken.png" && w.controller.session.folderScan?.sourceSnapshot?.isComplete == true
        }
        try await w.holdD()
        let generation = w.controller.session.imageLoader.generation
        try Data(contentsOf: w.context.second).write(to: w.context.file("new.png"))
        try await issue1222Wait("the refresh reopened broken.png") {
            guard w.lists("new.png"), w.controller.session.imageLoader.generation != generation else { return false }
            if case .failed = w.controller.session.imageStatus { return w.shown == "broken.png" }
            return false
        }
        try await w.releaseD()
        try await issue1222Wait("d.png shown") { w.showing("d.png") }
        #expect(w.controller.window?.attachedSheet == nil, "no notice")
    }
}
