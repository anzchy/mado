import AppKit
import Testing

// Issue 841 (CAP-01): the Capture Bar's 打开 Mado opens Mado through Launch Services. For a running Mado that is a
// reopen request (the same one a Dock-icon click sends), answered by applicationShouldHandleReopen. With the viewer
// window closed it must show the viewer window again; with a window visible it only brings Mado forward.

private func issue841Fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestAssets/synthetic/\(name)")
}

/// Opens a fixture through the AppDelegate's Finder path, which builds the viewer, and returns its window.
@MainActor private func issue841OpenViewer(_ delegate: AppDelegate, in base: URL,
                                           existing: Set<Int>) async throws -> (CanvasWindowController, NSWindow) {
    let file = base.appendingPathComponent("landscape-3x2.png")
    try FileManager.default.copyItem(at: issue841Fixture("landscape-3x2.png"), to: file)
    delegate.application(NSApplication.shared, open: [file])
    var found: CanvasWindowController?
    try await waitUntil("viewer window") {
        found = NSApplication.shared.windows.lazy.filter { !existing.contains($0.windowNumber) }
            .compactMap { $0.windowController as? CanvasWindowController }.first
        return found?.window?.isVisible == true
    }
    let controller = try #require(found)
    try await waitUntil("fixture image presented") {
        controller.session.imageLoader.presented?.fileURL == file
    }
    return (controller, try #require(controller.window))
}

/// The reopen request AppKit forwards to the delegate; nil when the delegate does not answer it.
@MainActor private func issue841Reopen(_ delegate: AppDelegate, hasVisibleWindows: Bool) -> Bool? {
    (delegate as NSApplicationDelegate).applicationShouldHandleReopen?(NSApplication.shared,
                                                                         hasVisibleWindows: hasVisibleWindows)
}

@MainActor private func issue841ViewerWindows(excluding existing: Set<Int>) -> [NSWindow] {
    NSApplication.shared.windows.filter {
        !existing.contains($0.windowNumber) && $0.windowController is CanvasWindowController
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue841ReopenWithNoWindowShowsTheViewerWindow() async throws {
    _ = NSApplication.shared
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("issue841-\(UUID().uuidString)")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let delegate = AppDelegate()
    let existing = Set(NSApplication.shared.windows.map(\.windowNumber))
    let (controller, window) = try await issue841OpenViewer(delegate, in: base, existing: existing)
    defer { window.close() }

    window.close()
    #expect(!window.isVisible, "the last Mado window is closed; Mado keeps running")

    _ = issue841Reopen(delegate, hasVisibleWindows: false)

    #expect(window.isVisible, "a reopen request with no window shows the viewer window again")
    #expect(issue841ViewerWindows(excluding: existing).filter(\.isVisible).count == 1, "exactly one viewer window")
    #expect(controller.window === window, "the reopen reuses the viewer, as application(_:open:) does")
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue841ReopenWithAVisibleWindowOpensNoNewWindow() async throws {
    _ = NSApplication.shared
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("issue841-\(UUID().uuidString)")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let delegate = AppDelegate()
    let existing = Set(NSApplication.shared.windows.map(\.windowNumber))
    let (controller, window) = try await issue841OpenViewer(delegate, in: base, existing: existing)
    defer { window.close() }
    let presented = try #require(controller.session.imageLoader.presented?.fileURL)
    #expect(presented == base.appendingPathComponent("landscape-3x2.png"))

    let answer = issue841Reopen(delegate, hasVisibleWindows: true)

    #expect(answer == true, "with a window visible AppKit's own reopen handling (bring forward) still runs")
    #expect(window.isVisible)
    #expect(issue841ViewerWindows(excluding: existing).count == 1, "no second viewer window")
    #expect(controller.session.imageLoader.presented?.fileURL == presented, "the visible window keeps its image")
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue841ReopenMiniaturizedViewerRestoresWindow() async throws {
    _ = NSApplication.shared
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("issue841-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let delegate = AppDelegate()
    let existing = Set(NSApp.windows.map(\.windowNumber))
    let (_, window) = try await issue841OpenViewer(delegate, in: base, existing: existing)
    defer { window.close() }
    window.miniaturize(nil)
    try await waitUntil("viewer miniaturized") { window.isMiniaturized }

    _ = issue841Reopen(delegate, hasVisibleWindows: false)

    #expect(!window.isMiniaturized, "reopen restores the viewer from the Dock")
    #expect(window.isVisible)
    #expect(issue841ViewerWindows(excluding: existing).count == 1)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue841ReopenDeferredViewerWithSettingsVisibleStartsUpdatesOnce() {
    _ = NSApplication.shared
    let delegate = AppDelegate()
    let port = FakeUpdatePort()
    delegate.updates = port
    delegate.issue841PrepareDeferredViewerForTest()
    let existing = Set(NSApp.windows.map(\.windowNumber))
    let settings = delegate.makeSettingsWindow()
    settings.show()
    defer { NSApp.windows.filter { !existing.contains($0.windowNumber) }.forEach { $0.close() } }
    #expect(NSApp.windows.contains { !existing.contains($0.windowNumber) && $0.isVisible })
    #expect(issue841ViewerWindows(excluding: existing).isEmpty)

    _ = issue841Reopen(delegate, hasVisibleWindows: true)

    #expect(issue841ViewerWindows(excluding: existing).filter(\.isVisible).count == 1)
    #expect(port.startCount == 1)
    _ = issue841Reopen(delegate, hasVisibleWindows: true)
    #expect(port.startCount == 1)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue841ReopenInactiveAppActivatesIt() async throws {
    _ = NSApplication.shared
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("issue841-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let delegate = AppDelegate()
    let existing = Set(NSApp.windows.map(\.windowNumber))
    let (_, window) = try await issue841OpenViewer(delegate, in: base, existing: existing)
    defer { window.close() }
    window.close()
    NSApp.deactivate()
    #expect(!NSApp.isActive, "the App test host observed an inactive app before reopen")
    var activationRequests = 0
    delegate.issue841ActivationRequestForTest = { activationRequests += 1 }

    _ = issue841Reopen(delegate, hasVisibleWindows: false)

    #expect(window.isVisible)
    #expect(activationRequests == 1, "reopen requests activation for the previously inactive app")
}
