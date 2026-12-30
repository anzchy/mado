import Foundation
import Testing
import MadoCore
@testable import MadoApplication
import MadoInfrastructure

// #1239 fix1 (OPEN-05; audit r1 F1, M1): the user's newest choice wins over a single-file probe that is still out.
// Opening a grid item (thumbnail / ↩) and Return to Folder/Grid retire it; automatic work (the folder scan's own reopen
// of a failed image, which is what changes the loader generation after a truncated PNG fails) does not.

/// Models the window: `open` is CanvasWindowController.open, where only an open that is not the folder scan's own
/// supersedes a pending probe; a grid item opens as the folder scan's (`presentGridItem`, fromFolderScan: true).
@MainActor private final class Fix1Host: ViewerSessionNavigationHost, ViewerSingleImageReturnHost, ViewerInputHost,
    ViewerImageHost {
    let session = ViewerSession()
    let access = InputLeases()
    let pipeline: any ImagePipeline
    let loaderIntent = AccessIntent()
    var items: [ItemID: URL] = [:]
    var opens: [URL] = []
    var notices: [ViewerInputNotice] = []
    var installed: [URL] = []
    var returnedToGrid = 0
    var returnedToFolder = 0
    var hasImage = false
    var canNavigate = true
    var canReturnToFolder = true
    var onFailure: (() -> Void)?

    init(pipeline: any ImagePipeline = InputPipeline()) {
        self.pipeline = pipeline
        session.host = self; session.imageLoader.host = self
    }
    func admission(gate: InputGate? = nil) -> ViewerInputAdmission {
        ViewerInputAdmission(access: access, pipeline: pipeline, maximumPixelSize: 64) { _ in
            await gate?.pause()
            return nil
        }
    }
    func open(_ url: URL, accessRequest: AccessRequest?, fromFolderScan: Bool) {
        if !fromFolderScan { session.supersedePendingInput() }
        opens.append(url)
        _ = loaderIntent.begin()
        let access = access, pipeline = pipeline
        session.openImage(url, maximumPixelSize: 64,
            opener: ViewerImageLoader.accessOpener(intent: loaderIntent) { operation in
                try await operation.wait {
                    try await AccessImageSource.open(accessRequest ?? .fileGrant(url), access: access, pipeline: pipeline)
                }
            })
    }
    func openInputImage(_ url: URL, accessRequest: AccessRequest?) { open(url, accessRequest: accessRequest, fromFolderScan: false) }
    func showInputNotice(_ notice: ViewerInputNotice) { notices.append(notice) }
    func promptForInputFolder(_ folder: URL) {}
    func beginImageOpening() { hasImage = false }
    func installImage(_ image: DecodedImage, fileURL: URL) { hasImage = true; installed.append(fileURL) }
    func imageLoadFailed(_ error: any Error) {
        hasImage = false
        let action = onFailure
        onFailure = nil
        action?()
    }
    func presentGridItem(_ id: ItemID) {
        guard let url = items[id] else { return }
        open(url, accessRequest: .fileGrant(url), fromFolderScan: true)
    }
    func returnToGrid() { returnedToGrid += 1; session.closeImage() }
    /// The window first looks up the file's Access Root (an await), then opens the folder.
    func returnSingleImageToFolder() { returnedToFolder += 1 }
    func navigate(_ direction: NavigationDirection) {}
    func performCanvas(_ command: CommandID, from entry: CommandEntry) {}
    func requestOpen() {}
    func applyFocus(_ focus: FocusContext) {}
    func showInspector(_ visible: Bool) {}

    /// A folder grid of `urls`, the first one current.
    func browse(_ urls: [URL]) -> [ItemID] {
        let ids = urls.map { _ in ItemID.ephemeral(UUID()) }
        for (id, url) in zip(ids, urls) { items[id] = url }
        session.beginBrowsing(items: ids, sourceVersion: .init(1), scrollAnchor: nil)
        session.select(ids[0])
        return ids
    }
    func settle() async {
        await session.imageLoader.loadTask?.value
    }
    func finish() async { session.closeImage(); await access.waitForDrain() }
}

private let fix1A = URL(fileURLWithPath: "/photos/a.png")
private let fix1B = URL(fileURLWithPath: "/photos/b.png")
private let fix1Pending = URL(fileURLWithPath: "/photos/pending.png")

/// Starts a single-file open of `pending.png` whose probe is held at its root check; returns once it is held.
@MainActor private func holdPendingOpen(_ host: Fix1Host, _ intent: AccessIntent, _ gate: InputGate) async -> Task<Void, Never> {
    let operation = intent.begin()
    let admission = host.admission(gate: gate)
    let task = Task { await host.session.openInput([fix1Pending], operation: operation, admission: admission, host: host) }
    await gate.waitForEntry()
    return task
}

/// The late probe opened nothing, showed no notice and holds no access.
@MainActor private func expectRetired(_ host: Fix1Host, opensBefore: [URL], _ note: String,
                                      sourceLocation: SourceLocation = #_sourceLocation) async {
    #expect(host.opens == opensBefore, "\(note): the late probe opens nothing", sourceLocation: sourceLocation)
    #expect(!host.installed.contains(fix1Pending), "\(note): pending.png never shows", sourceLocation: sourceLocation)
    #expect(host.notices.isEmpty, "\(note): no notice", sourceLocation: sourceLocation)
    #expect(host.session.imageLoader.fileURL != fix1Pending, "\(note): the loader is not on it", sourceLocation: sourceLocation)
    #expect(await host.access.active.allSatisfy { $0.url != fix1Pending }, "\(note): no access held for it",
            sourceLocation: sourceLocation)
}

/// Thumbnail or ↩ in the folder grid (the grid's ↩/Space and its menu all route `.enter`/`.preview` to the Session)
/// while the probe is out: the grid item shows; the late probe opens nothing.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix1GridItemChoiceRetiresPendingProbe() async {
    for command in [CommandID.enter, .preview] {
        let host = Fix1Host(), intent = AccessIntent(), gate = InputGate()
        let ids = host.browse([fix1A, fix1B])
        host.session.select(ids[1])
        let pending = await holdPendingOpen(host, intent, gate)
        #expect(CommandRouter().route(command, from: .key, to: host.session))
        await host.settle()
        #expect(host.session.imageLoader.presented?.fileURL == fix1B, "\(command): the chosen grid item shows")
        let opens = host.opens
        await gate.resume(); await pending.value; await host.settle()
        await expectRetired(host, opensBefore: opens, "\(command)")
        #expect(host.session.imageLoader.presented?.fileURL == fix1B, "\(command): the grid item stays")
        await host.finish()
    }
}

/// Return to Grid (from a grid preview) and Return to Folder (from an image opened on its own), by Esc and by the
/// 返回网格 tool, while the probe is out: the return stays; the late probe opens nothing.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix1ReturnToSourceRetiresPendingProbe() async {
    for route in ["grid-esc", "grid-tool", "folder-esc", "folder-tool"] {
        let host = Fix1Host(), intent = AccessIntent(), gate = InputGate()
        if route.hasPrefix("grid") {
            _ = host.browse([fix1A, fix1B])
            #expect(CommandRouter().route(.enter, from: .key, to: host.session))
        } else {
            host.openInputImage(fix1A, accessRequest: .fileGrant(fix1A))
        }
        await host.settle()
        #expect(host.session.imageLoader.presented?.fileURL == fix1A, "\(route): a.png shows first")
        let pending = await holdPendingOpen(host, intent, gate)
        if route.hasSuffix("esc") { #expect(CommandRouter().route(.escape, from: .key, to: host.session)) }
        else { host.session.perform(intent: .returnToGrid) }
        if route.hasPrefix("grid") {
            #expect(host.returnedToGrid == 1 && host.session.mode == .browsing, "\(route): back on the grid")
        } else {
            #expect(host.returnedToFolder == 1, "\(route): the return to the folder started")
        }
        let opens = host.opens
        await gate.resume(); await pending.value; await host.settle()
        await expectRetired(host, opensBefore: opens, route)
        if route.hasPrefix("grid") { #expect(host.session.mode == .browsing, "\(route): the grid stays") }
        await host.finish()
    }
}

/// Automatic work while the probe is out does not retire it: the folder scan's reopen of its current image (a
/// folder-scan open) and access recovery restoring its grid preview inside `presentAutomatically`. Esc with nothing to
/// return to is no choice either. After the automatic scope, a page retires a probe again.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix1AutomaticWorkKeepsPendingProbe() async {
    for work in ["folder-scan-open", "recovery-enter", "nested-recovery", "esc-nothing"] {
        let host = Fix1Host(), intent = AccessIntent(), gate = InputGate()
        let ids = host.browse([fix1A, fix1B])
        if work == "esc-nothing" { host.session.leaveBrowsing(); host.canReturnToFolder = false }
        let pending = await holdPendingOpen(host, intent, gate)
        switch work {
        case "folder-scan-open": host.open(fix1A, accessRequest: .fileGrant(fix1A), fromFolderScan: true)
        case "recovery-enter":
            host.session.select(ids[1])
            host.session.presentAutomatically { _ = CommandRouter().route(.enter, from: .key, to: host.session) }
        case "nested-recovery":
            host.session.presentAutomatically {
                host.session.presentAutomatically { host.session.supersedePendingInput() }
                host.session.supersedePendingInput()
            }
        default: host.session.perform(.escape, from: .key)
        }
        await host.settle()
        await gate.resume(); await pending.value; await host.settle()
        #expect(host.opens.last == fix1Pending, "\(work): the user's open still lands")
        #expect(host.session.imageLoader.presented?.fileURL == fix1Pending, "\(work): pending.png shows")
        #expect(host.notices.isEmpty, "\(work): no notice")
        await host.finish()
    }
    // The scope ends: a page made after it retires a pending probe again.
    let host = Fix1Host(), intent = AccessIntent(), gate = InputGate()
    host.session.presentAutomatically {}
    let pending = await holdPendingOpen(host, intent, gate)
    host.session.perform(.next, from: .key)
    await gate.resume(); await pending.value; await host.settle()
    #expect(host.opens.isEmpty, "a page after the automatic scope still retires the probe")
    await host.finish()
}

/// The test host says what the window does: its folder-scan open does not retire a pending probe; its own input open
/// (and Retry) does.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix1InputFileSetHostMatchesWindowOpens() async {
    for fromFolderScan in [true, false] {
        let host = InputFileSetHost(), intent = AccessIntent(), gate = InputGate()
        let admission = ViewerInputAdmission(access: host.leases, pipeline: host.pipeline, maximumPixelSize: 64) { _ in
            await gate.pause()
            return nil
        }
        let operation = intent.begin()
        let pending = Task { await host.session.openInput([fix1Pending], operation: operation, admission: admission, host: host) }
        await gate.waitForEntry()
        host.open(fix1A, accessRequest: .fileGrant(fix1A), fromFolderScan: fromFolderScan)
        await host.session.imageLoader.loadTask?.value
        await gate.resume(); await pending.value
        await host.session.imageLoader.loadTask?.value
        #expect(host.opens.map(\.0) == (fromFolderScan ? [fix1A, fix1Pending] : [fix1A]), "fromFolderScan \(fromFolderScan)")
        await host.finish()
    }
}

/// M1: a real truncated PNG fails and the next image is opened at once. While its probe is out, the folder scan
/// reopens the failed current image (the window's `observeGridSnapshot` does so on its folder's refresh, a
/// folder-scan open): that, not a close, is what changes the loader generation in the App. The next image still shows.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix1RealTruncatedPNGFolderScanReopenKeepsNextOpen() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let broken = root.appendingPathComponent("TestAssets/synthetic/truncated.png")
    let valid = root.appendingPathComponent("TestAssets/synthetic/portrait-2x3.png")
    let host = Fix1Host(pipeline: ImageIOPipeline()), intent = AccessIntent(), gate = InputGate()
    var secondTask: Task<Void, Never>?
    host.onFailure = {
        let operation = intent.begin()
        let admission = host.admission(gate: gate)
        secondTask = Task { await host.session.openInput([valid], operation: operation, admission: admission, host: host) }
    }
    await host.session.openInput([broken], operation: intent.begin(), admission: host.admission(), host: host)
    await gate.waitForEntry()
    #expect(host.session.imageStatus == .failed(.corruptImage, "truncated.png"))
    let generation = host.session.imageLoader.generation
    host.open(broken, accessRequest: .fileGrant(broken), fromFolderScan: true)
    await host.settle()
    #expect(host.session.imageLoader.generation != generation, "the folder scan's reopen changed the loader generation")
    #expect(host.session.imageStatus == .failed(.corruptImage, "truncated.png"), "and the reopened image failed again")
    await gate.resume()
    await secondTask?.value
    await host.settle()
    #expect(host.opens == [broken, broken, valid])
    #expect(host.session.imageStatus == .showing)
    #expect(host.installed.allSatisfy { $0 == valid })
    #expect(host.notices.isEmpty)
    await host.finish()
}
