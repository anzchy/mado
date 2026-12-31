import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1297 (VIEW-10's label; found in the #1239 device smoke): the file name between the arrows at the bottom follows the
// loader's file when an open begins, an image shows and an open fails, without the window handling another event.
// Before the fix only `windowDidUpdate` refreshed it after an open, so it stayed one file behind until a mouse move.
// Every open orders the window front, so the test host's own run loop may send it updates. To keep them out, the
// controller is taken off the window's update notification (AppKit's route to the delegate's `windowDidUpdate`) once
// the window is set up; the tests never call `window.update()` or the overlay's refresh. The updates that did arrive
// are counted and named in the failure message.

@MainActor private final class Issue1297Window {
    let context: Issue690Context
    let controller: CanvasWindowController
    private(set) var updates = 0
    private var observer: NSObjectProtocol?

    init(grant: Bool, existing: [String] = [], prepare: (Issue690Context) throws -> Void = { _ in },
         scanner: (any FolderScanning)? = nil) async throws {
        context = try await Issue690Context(existing: existing, grant: grant)
        try prepare(context)
        if let scanner {
            // The scanner must be in place before the first scan, so this window starts on the Home with nothing open.
            controller = try await Self.open(context, scanner: scanner)
        } else {
            controller = try await context.open()
        }
        let window = try #require(controller.window)
        NotificationCenter.default.removeObserver(controller, name: NSWindow.didUpdateNotification, object: window)
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window,
                                                          queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.updates += 1 }
        }
    }
    private static func open(_ context: Issue690Context, scanner: any FolderScanning) async throws -> CanvasWindowController {
        let controller = CanvasWindowController(pipeline: ImageIOPipeline(), preferencesStore: InMemoryDisplayPreferencesStore(),
            accessServices: Task { context.services }, motionPolicy: MotionPolicy(source: Issue349Motion()))
        context.controller = controller
        controller.folderScanningOverride = scanner
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.orderOut(nil)
        return controller
    }
    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        context.close()
    }
    var label: String? {
        let overlay = controller.window?.contentView?.subviews.compactMap { $0 as? ViewerChromeOverlay }.first
        return overlay?.groups.flatMap(\.subviews).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityIdentifier() == "chrome.filename" }?.stringValue
    }
    var accessibilityLabelValue: String? {
        let overlay = controller.window?.contentView?.subviews.compactMap { $0 as? ViewerChromeOverlay }.first
        return overlay?.groups.flatMap(\.subviews).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityIdentifier() == "chrome.filename" }?.accessibilityValue() as? String
    }
    var shown: String? { controller.session.imageLoader.fileURL?.lastPathComponent }
    /// Waits for the loader, never for the label: the label is read once the loader has reached `name` in `status`.
    func waitFor(_ name: String, _ note: String, failed: Bool = false) async throws {
        try await waitUntil(note) {
            guard self.shown == name else { return false }
            if case .failed = self.controller.session.imageStatus { return failed }
            return !failed && self.controller.session.imageStatus == .showing
        }
    }
    func expectLabel(_ expected: String, _ note: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(label == expected, "\(note): the label shows \(String(describing: label)) (\(updates) window updates, none to the controller)",
                sourceLocation: sourceLocation)
        #expect(accessibilityLabelValue == expected, "\(note): its accessibility value", sourceLocation: sourceLocation)
    }
}

/// Real enumeration that ends only once released, so the folder stays 「读取中…」 while the image shows.
private actor Issue1297HeldScanner: FolderScanning {
    private let browser = FolderBrowser()
    private var held: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var holding = false
    func release() {
        released = true
        held?.resume(); held = nil
    }
    func scan(in folder: URL, root: ItemIdentityRoot, options: FolderScanOptions,
              emit: @Sendable ([FolderEntry]) async throws -> Void) async throws {
        try await browser.scan(in: folder, root: root, options: options, emit: emit)
        if !released {
            holding = true
            await withCheckedContinuation { held = $0 }
            holding = false
        }
        try Task.checkCancellation()
    }
}

@MainActor @Suite(.serialized) struct Issue1297FileLabelTests {

    /// WI-1. A second image opened from outside (`openInput`, as Finder and `open -a` do) on a window that shows one:
    /// once it shows, the label is its name, with no event in between.
    @Test(.timeLimit(.minutes(3))) func issue1297SecondOpenRelabelsWithoutWindowUpdate() async throws {
        let w = try await Issue1297Window(grant: false)
        defer { w.close() }
        w.controller.openInput([w.context.second])
        try await w.waitFor("b.png", "b.png shown")
        w.expectLabel("b.png", "second open")
        w.controller.openInput([w.context.first])
        try await w.waitFor("a.png", "a.png shown again")
        w.expectLabel("a.png", "third open")
    }

    /// A failed open: the label names the file that failed, not the image shown before it.
    @Test(.timeLimit(.minutes(3))) func issue1297FailedOpenRelabelsWithoutWindowUpdate() async throws {
        let w = try await Issue1297Window(grant: false, prepare: { context in
            // A truncated PNG: admitted as an image, then its decode fails.
            let data = try Data(contentsOf: context.first)
            try data.prefix(data.count / 3).write(to: context.file("broken.png"))
        })
        defer { w.close() }
        w.controller.openInput([w.context.file("broken.png")])
        try await w.waitFor("broken.png", "broken.png failed", failed: true)
        w.expectLabel("broken.png", "failed open")
        w.controller.openInput([w.context.second])
        try await w.waitFor("b.png", "b.png shown after the failure")
        w.expectLabel("b.png", "open after a failure")
    }

    /// A page in a folder: the name and its position (n / m) follow, as before.
    @Test(.timeLimit(.minutes(3))) func issue1297PageInFolderKeepsPosition() async throws {
        let w = try await Issue1297Window(grant: true, existing: ["d.png"])
        defer { w.close() }
        try #require(w.controller.route(.next, from: .key))
        try await w.waitFor("b.png", "b.png paged to")
        w.expectLabel("b.png  2 / 3", "next page")
        try #require(w.controller.route(.previous, from: .key))
        try await w.waitFor("a.png", "a.png paged back to")
        w.expectLabel("a.png  1 / 3", "previous page")
    }

    /// 「读取中…」: an image opened in a folder still being read shows its name and the reading position, and the
    /// position once the read ends, as before.
    @Test(.timeLimit(.minutes(3))) func issue1297OpenWhileReadingShowsReading() async throws {
        let scanner = Issue1297HeldScanner()
        let w = try await Issue1297Window(grant: true, scanner: scanner)
        defer { w.close() }
        defer { Task { await scanner.release() } }
        w.controller.openInput([w.context.second])
        try await waitUntil("b.png shown while its folder is read") {
            let holding = await scanner.holding
            return holding && w.shown == "b.png" && w.controller.session.imageStatus == .showing
                && w.controller.session.folderScan?.isScanning == true
        }
        w.expectLabel("b.png · \(String(localized: "Reading…"))", "while reading")
        await scanner.release()
        try await waitUntil("the read ended") { w.controller.session.folderScan?.isScanning == false }
        w.expectLabel("b.png  2 / 2", "after the read")
    }
}
