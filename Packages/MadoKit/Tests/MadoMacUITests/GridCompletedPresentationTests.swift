import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

/// App seam: grid-light.html and GRID-02 pending Current Item and Cancel Reading restore.
@Test(.timeLimit(.minutes(2))) @MainActor func completedGridPresentationRestoresPendingCurrentAndCancelOffsetSynchronously() {
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath: "/tmp/mado-grid-complete-presentation")
    let root = ItemIdentityRoot(id: AccessRootID(rawValue: UUID()), url: folder)
    let entries = (0..<80).map { FolderEntry(url: folder.appendingPathComponent("\($0).jpg"), root: root) }
    let snapshot = FolderSnapshot(version: .init(rootID: root.id, folder: folder, generation: 1),
        entries: entries, isComplete: true)
    let grid = GridBrowserView(frame: NSRect(x: 0, y: 0, width: 500, height: 240))
    let window = NSWindow(contentRect: grid.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = grid
    grid.layoutSubtreeIfNeeded()
    let presentation = GridViewerPresentation(canvas: NSView(), chrome: NSView(), state: NSView(),
        grid: grid, inspector: NSView())
    let current = entries[40].itemID
    presentation.showCompletedGrid(snapshot, selection: BrowserSelection(),
        currentItemID: current, offset: nil)
    #expect(grid.currentItemID == current) // single-image Esc after folder scan
    grid.display(FolderSnapshot(version: .init(rootID: root.id, folder: folder, generation: 2),
        entries: [], isComplete: false), selectedItemID: nil)
    let offset = NSPoint(x: 0, y: 137)
    presentation.showCompletedGrid(snapshot, selection: BrowserSelection(),
        currentItemID: current, offset: offset)
    #expect(grid.currentItemID == current) // Cancel Reading
    #expect(grid.contentOffset == offset)
}

@MainActor private final class Issue1312CompletionScene {
    let window: NSWindow
    let shell: GridShellView
    let state = NSView()
    let grid: GridBrowserView
    let presentation: GridViewerPresentation
    let snapshot: FolderSnapshot

    init() {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let content = NSView(frame: frame)
        window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        shell = GridShellView(frame: frame, preferencesStore: InMemoryDisplayPreferencesStore())
        grid = GridBrowserView(frame: frame)
        content.addSubview(shell)
        content.addSubview(state)
        shell.mainContent.addSubview(grid)
        let folder = URL(fileURLWithPath: "/tmp/issue1312-completed-focus")
        let root = ItemIdentityRoot(id: AccessRootID(), url: folder)
        let entry = FolderEntry(url: folder.appendingPathComponent("image.jpg"), root: root)
        snapshot = FolderSnapshot(version: .init(rootID: root.id, folder: folder, generation: 1),
            entries: [entry], isComplete: true)
        presentation = GridViewerPresentation(canvas: NSView(), chrome: NSView(), state: state,
            grid: grid, inspector: NSView(), shell: shell)
        presentation.showGrid(reading: true)
    }

    func complete() {
        presentation.showCompletedGrid(snapshot, selection: BrowserSelection(),
            currentItemID: snapshot.entries[0].itemID, offset: nil)
    }

    func close() { grid.stopThumbnails(); window.close() }
}

@MainActor private final class Issue1312FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1312CompletedGridTakesFocusFromReadingPageOrInvalidResponder() throws {
    _ = NSApplication.shared
    for source in ["reading", "window", "hidden", "disabled", "removed"] {
        let scene = Issue1312CompletionScene()
        defer { scene.close() }
        let view: NSView = source == "reading" ? Issue1312FocusableView() : scene.shell.toggleButton
        if source == "reading" { scene.state.addSubview(view) }
        if source != "window" { try #require(scene.window.makeFirstResponder(view)) }
        if source == "window" { _ = scene.window.makeFirstResponder(scene.window) }
        if ["hidden", "disabled", "removed"].contains(source) {
            scene.shell.onMainContentLayout = {
                if source == "hidden" { view.isHidden = true }
                if source == "disabled" { (view as? NSControl)?.isEnabled = false }
                if source == "removed" { view.removeFromSuperview() }
            }
            scene.shell.needsLayout = true
        }
        scene.complete()
        #expect(scene.window.firstResponder === scene.grid.collectionView, "\(source)")
        #expect(scene.grid.currentItemID == scene.snapshot.entries[0].itemID)
    }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1312CompletedGridKeepsVisibleButtonAndTextEditor() throws {
    _ = NSApplication.shared
    let scene = Issue1312CompletionScene()
    defer { scene.close() }
    let button = scene.shell.toggleButton
    try #require(scene.window.makeFirstResponder(button))
    scene.complete()
    #expect(scene.window.firstResponder === button)
    #expect(scene.grid.currentItemID == scene.snapshot.entries[0].itemID)

    let field = NSTextField(frame: NSRect(x: 20, y: 30, width: 200, height: 25))
    scene.shell.addSubview(field)
    try #require(scene.window.makeFirstResponder(field))
    let editor = try #require(scene.window.firstResponder as? NSTextView)
    try #require(editor.isFieldEditor && editor.delegate === field)
    scene.complete()
    #expect(scene.window.firstResponder === editor)
}
