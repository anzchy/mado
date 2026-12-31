import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1239 fix2 (OPEN-05; audit r2 F1, F2; delegator F3): while a single-file open's probe is out,
// F1: Quick Look chosen from the grid's context menu is the user's newest choice: it retires the probe when it is
//     chosen, before its asynchronous access step; a newer choice made during that step wins, so a late Quick Look
//     does not show. Get Info retires nothing.
// F2: an automatic folder entry (access recovery's readable-root fallback opens its folder inside
//     `presentAutomatically`) keeps the probe, also when it ends in a pre-scan failure, whose Cancel-Reading-like
//     restore runs later, outside that scope. The user's open then shows, with no grid or reading state left.
// F3: a load that ends as cancelled without the user (the window's imageLoadFailed with a cancellation) keeps the
//     probe; the user's Cancel retires it.
// The window is Issue690Context's, as in fix1: a granted folder Trip with a.png, b.png and d.png, a.png shown; d.png's
// probe is held at its root check.

/// Fix1's Issue1239Window, which is private to its file.
@MainActor private final class Issue1239Fix2Window {
    let context: Issue690Context
    let controller: CanvasWindowController
    let gate = Issue1222ProbeGate("d.png")
    var finished: [[URL]] = []
    var d: URL { context.file("d.png") }

    init() async throws {
        context = try await Issue690Context(existing: ["d.png"])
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

@MainActor private extension Issue1239Fix2Window {
    func gridItem(_ name: String) -> ItemID? {
        controller.session.folderScan?.sourceSnapshot?.navigationEntries.first { $0.url.lastPathComponent == name }?.itemID
    }
    /// The grid's context menu on `name` once it offers `action`.
    func menuItem(_ action: GridImageContextMenu.Action, on name: String) async throws -> NSMenuItem {
        var item: NSMenuItem?
        try await issue1222Wait("the grid's menu offers \(action) on \(name)") {
            guard let id = self.gridItem(name), let menu = self.controller.makeGridImageContextMenu(for: id)
            else { return false }
            item = menu.items.first { $0.representedObject as? String == action.rawValue && $0.isEnabled }
            return item != nil
        }
        return try #require(item)
    }
    /// Chooses `action` from the grid's context menu on `name`, as AppKit sends a chosen item's action.
    func choose(_ action: GridImageContextMenu.Action, on name: String) async throws {
        let item = try await menuItem(action, on: name)
        _ = NSApp.sendAction(try #require(item.action), to: item.target, from: item)
    }
    /// Return to Folder, and its own read of the folder ended. toGrid can see the grid before the return's
    /// asynchronous folder entry runs; that read then hides it again, drops a menu action chosen meanwhile, and is
    /// retired by an input begun before it ends.
    func toSettledGrid() async throws {
        final class Ended { var events: [FolderOpenLifecycleEvent] = [] }
        let ended = Ended()
        controller.folderOpenLifecycleObserver = { event in
            if [.completed, .rejected, .threw].contains(event.kind) { ended.events.append(event) }
        }
        defer { controller.folderOpenLifecycleObserver = nil }
        try await toGrid()
        try await issue1222Wait("Return to Folder's read ended") { !ended.events.isEmpty }
        #expect(ended.events.map(\.kind) == [.completed], "the return's read completed: \(ended.events)")
        try await issue1222Wait("the folder's grid") { self.gridShows(self.context.folder) }
        _ = try await menuItem(.quickLook, on: "b.png")
    }
    var previewing: String? {
        guard let id = controller.session.previewSet?.currentItemID else { return nil }
        return controller.session.folderScan?.sourceSnapshot?.navigationEntries
            .first { $0.itemID == id }?.url.lastPathComponent
    }
    var root: AccessRootID {
        get async throws { try #require(await context.services.files.rootCovering(context.first), "Trip's root") }
    }
    /// The user's open shows and nothing of a folder entry is left: no grid, no reading state, no notice.
    func expectShowsD(_ note: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        guard shown == "d.png" else {
            Issue.record("\(note): the user's open did not land; the loader is on \(shown ?? "nothing")",
                         sourceLocation: sourceLocation)
            return
        }
        try await issue1222Wait("\(note): d.png shown") { self.showing("d.png") }
        #expect(!onGrid(), "\(note): no grid over d.png", sourceLocation: sourceLocation)
        #expect(controller.session.folderScan?.isReadingFolder != true, "\(note): not reading a folder",
                sourceLocation: sourceLocation)
        #expect(controller.window?.representedURL?.lastPathComponent == "d.png", "\(note): the window's file",
                sourceLocation: sourceLocation)
        #expect(controller.window?.attachedSheet == nil, "\(note): no notice", sourceLocation: sourceLocation)
    }
}

@MainActor @Suite(.serialized) struct Issue1239Fix2Tests {

    /// F1. Quick Look on b.png from the grid's context menu while d.png's probe is out: b.png's preview stays.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2MenuQuickLookRetiresProbe() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        try await w.toSettledGrid()
        try await w.holdD()
        try await w.choose(.quickLook, on: "b.png")
        await w.controller.waitForGridImageContextAction()
        try await issue1222Wait("b.png's Quick Look") { w.previewing == "b.png" && w.showing("b.png") }
        try await w.releaseD()
        #expect(w.showing("b.png") && w.previewing == "b.png", "the Quick Look stays")
        w.expectRetired("menu Quick Look")
    }

    /// F1. Quick Look on b.png is chosen, then d.png is opened before Quick Look's access step ends: the newer open
    /// wins; the late Quick Look does not show.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2NewerChoiceBeatsLateQuickLook() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        try await w.toSettledGrid()
        try await w.choose(.quickLook, on: "b.png")
        try await w.holdD()
        await w.controller.waitForGridImageContextAction()
        #expect(w.controller.session.previewSet == nil && w.onGrid(), "the late Quick Look does not show")
        try await w.releaseD()
        try await w.expectShowsD("newer open")
        #expect(w.controller.session.previewSet == nil, "no Quick Look under d.png")
    }

    /// F1. Get Info from the grid's context menu is no choice of another image: d.png still opens.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2MenuGetInfoKeepsProbe() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        try await w.toSettledGrid()
        try await w.holdD()
        try await w.choose(.getInfo, on: "b.png")
        await w.controller.waitForGridImageContextAction()
        #expect(w.controller.session.inspectorFocus.isVisible, "Get Info showed the inspector")
        try await w.releaseD()
        try await w.expectShowsD("get info")
    }

    /// F2. Access recovery's fallback opens the folder inside `presentAutomatically` while d.png's probe is out, and
    /// its grid is read first: d.png still opens over it.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2AutomaticFolderEntryKeepsProbe() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        let root = try await w.root
        try await w.holdD()
        w.controller.session.presentAutomatically { w.controller.browseRecoveredFolder(w.context.folder, rootID: root) }
        try await issue1222Wait("the folder's grid") { w.gridShows(w.context.folder) }
        try await w.releaseD()
        try await w.expectShowsD("automatic entry, then the open")
    }

    /// F2. The same automatic entry, and d.png's probe ends while the folder is still being read: d.png shows and the
    /// abandoned read leaves no grid.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2OpenDuringAutomaticFolderEntry() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        let root = try await w.root
        try await w.holdD()
        w.controller.session.presentAutomatically { w.controller.browseRecoveredFolder(w.context.folder, rootID: root) }
        try await w.releaseD()
        try await w.expectShowsD("open during the automatic entry")
    }

    /// F2. The automatic entry fails before its scan begins. Its task's failure handling (`handleFolderOpenFailure`,
    /// pre-scan) restores what was shown as Cancel Reading does, after `presentAutomatically` returned: d.png still
    /// opens over the restored a.png. The folder's access is still offered.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2AutomaticPreScanFailureKeepsProbe() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        var prompts: [URL] = []
        w.controller.folderGrantPromptOverride = { folder, _ in prompts.append(folder) }
        let root = try await w.root
        try await w.holdD()
        w.controller.session.presentAutomatically { w.controller.browseRecoveredFolder(w.context.folder, rootID: root) }
        w.controller.handleFolderOpenFailure(CocoaError(.fileReadUnknown), folder: w.context.folder, scanStarted: false)
        #expect(prompts == [w.context.folder], "the folder's access is offered as before")
        try await w.releaseD()
        try await w.expectShowsD("automatic pre-scan failure")
    }

    /// F3. The shown image's load ends as cancelled without the user (the window's imageLoadFailed): d.png still opens.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2CancelledLoadKeepsProbe() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        try await w.holdD()
        w.controller.imageLoadFailed(ImageLoadError(.cancelled))
        #expect(w.controller.session.imageLoader.fileURL == nil && w.controller.window?.attachedSheet == nil,
                "the cancelled load is cleaned up, no failure shown")
        try await w.releaseD()
        try await w.expectShowsD("cancelled load")
    }

    /// F3. The user's Cancel of the opening (the state view's Cancel) still retires d.png's probe.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix2UserCancelRetiresProbe() async throws {
        let w = try await Issue1239Fix2Window()
        defer { w.close() }
        try await w.holdD()
        w.controller.session.cancelImageOpening()
        try await w.releaseD()
        #expect(w.controller.session.imageLoader.fileURL == nil, "nothing opens after the user's Cancel")
        w.expectRetired("user cancel")
    }
}
