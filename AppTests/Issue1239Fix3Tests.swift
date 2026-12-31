import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1239 fix3 (OPEN-05; delegator, left over from fix2 F2): a folder scan starting is never the user's choice. The user
// enters the folder through the real `openFolder` (a direct entry outside `presentAutomatically`, or Return to Folder),
// and the entry's task is held just before its scan begins. The user then opens d.png on its own; once d.png's probe
// is out, the scan begins. Before the scan began, the folder's own complete snapshot already completed the entry and
// cleared its restore point, so the scan start records the point again. That must not retire d.png's open: d.png
// lands, with no grid, reading state or notice over it. The entry already retired older work when it was chosen
// (fix1's FolderChoiceDuringProbe and ReturnToFolderDuringProbe). The window is Issue690Context's, as in fix1 and
// fix2: a granted folder Trip with a.png, b.png and d.png, a.png shown; d.png's probe is held at its root check.

/// Holds a folder entry's task just before its scan begins (`folderScanBeginHold`).
@MainActor private final class Issue1239Fix3ScanGate {
    private(set) var reached = false
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func pass() async {
        guard !released else { return }
        reached = true
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        released = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@MainActor @Suite(.serialized) struct Issue1239Fix3Tests {

    private func scanStartKeepsOpen(_ enter: (CanvasWindowController, Issue690Context, AccessRootID) -> Void,
                                    _ note: String) async throws {
        let context = try await Issue690Context(existing: ["d.png"])
        defer { context.close() }
        let controller = try await context.open()
        let probe = Issue1222ProbeGate("d.png"), scan = Issue1239Fix3ScanGate()
        defer { probe.release(); scan.release() }
        var finished: [[URL]] = []
        var events: [FolderOpenLifecycleEvent.Kind] = []
        controller.inputProbeHold = { url in await probe.pass(url) }
        controller.inputOpenFinished = { urls in finished.append(urls) }
        controller.folderScanBeginHold = { await scan.pass() }
        controller.folderOpenLifecycleObserver = { events.append($0.kind) }
        defer { controller.folderOpenLifecycleObserver = nil; controller.folderScanBeginHold = nil }
        let d = context.file("d.png")
        let root = try #require(await context.services.files.rootCovering(context.first), "Trip's root")

        enter(controller, context, root)
        try await issue1222Wait("\(note): the entry is about to read") { scan.reached }
        controller.openInput([d])
        try await issue1222Wait("\(note): d.png's probe is out") { probe.reached }
        #expect(!events.contains(.scanBegan), "\(note): the scan has not begun yet: \(events)")
        scan.release()
        try await issue1222Wait("\(note): the entry's scan began and its task ended") {
            events.contains(.scanBegan) && events.contains { [.completed, .rejected, .threw].contains($0) }
        }
        probe.release()
        try await issue1222Wait("\(note): d.png's open ended") { finished.contains([d]) }

        let shown = controller.session.imageLoader.fileURL?.resolvingSymlinksInPath().lastPathComponent
        guard shown == "d.png" else {
            Issue.record("\(note): the user's open did not land after the scan began; the loader is on \(shown ?? "nothing")")
            return
        }
        try await issue1222Wait("\(note): d.png shown") {
            controller.session.mode == .viewing && controller.session.imageStatus == .showing
        }
        #expect(controller.session.mode != .browsing, "\(note): no grid over d.png")
        #expect(controller.session.folderScan?.isReadingFolder != true, "\(note): not reading a folder")
        #expect(controller.window?.representedURL?.lastPathComponent == "d.png", "\(note): the window's file")
        #expect(controller.window?.attachedSheet == nil, "\(note): no notice")
    }

    /// The user's direct folder entry through `openFolder` (as the sidebar or a folder input enters it).
    @Test(.timeLimit(.minutes(3))) func issue1239Fix3ScanStartKeepsOpenAfterUserEntry() async throws {
        try await scanStartKeepsOpen({ controller, context, root in
            controller.browseRecoveredFolder(context.folder, rootID: root)
        }, "user entry")
    }

    /// Return to Folder from the shown a.png, the user's entry of the image's own folder.
    @Test(.timeLimit(.minutes(3))) func issue1239Fix3ScanStartKeepsOpenAfterReturnToFolder() async throws {
        try await scanStartKeepsOpen({ controller, _, _ in controller.session.returnToSource() }, "return to folder")
    }
}
