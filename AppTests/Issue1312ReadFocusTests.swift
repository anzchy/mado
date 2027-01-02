import AppKit
import MadoApplication
import MadoCore
import MadoInfrastructure
import MadoMacUI
import Testing

@MainActor private final class Issue1312ScanGate {
    var enabled = false
    private(set) var reached = false
    private var continuation: CheckedContinuation<Void, Never>?

    func hold() async {
        guard enabled else { return }
        reached = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        enabled = false
        continuation?.resume()
        continuation = nil
    }
}

private struct Issue1312GatedScanner: FolderScanning {
    let gate: Issue1312ScanGate

    func scan(in folder: URL, root: ItemIdentityRoot, options: FolderScanOptions,
              emit: @Sendable ([FolderEntry]) async throws -> Void) async throws {
        await gate.hold()
        try await FolderBrowser().scan(in: folder, root: root, options: options, emit: emit)
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1312FinishedReadKeepsDisplaySliderFocus() async throws {
    let context = try await Issue690Context()
    defer { context.close() }
    let gate = Issue1312ScanGate()
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: Task { context.services },
        motionPolicy: MotionPolicy(source: Issue349Motion()))
    context.controller = controller
    controller.annotateUI = context.ui
    controller.annotatePasteboard = context.pasteboard
    controller.folderScanningOverride = Issue1312GatedScanner(gate: gate)
    context.menu = CommandMenu(preferencesStore: InMemoryDisplayPreferencesStore(), openWithoutWindow: {},
        openSettings: {}, openDiagnostics: {}, windowController: { controller })
    let window = try #require(controller.window)
    issue690UnconstrainFrame(window)
    window.setContentSize(NSSize(width: 1280, height: 800))
    window.orderOut(nil)
    controller.openInput([context.first])
    try await waitUntil("initial image and folder scan completed") {
        controller.session.imageStatus == .showing && controller.session.imageLoader.fileURL == context.first
            && controller.session.folderScan?.sourceSnapshot?.isComplete == true
    }
    gate.enabled = true
    defer { gate.release(); controller.folderScanningOverride = nil }
    controller.openGrantedFolder(context.folder)
    try await waitUntil("scanner held during folder read") { gate.reached }
    let cancel = try #require(window.firstResponder as? NSButton)
    #expect(cancel.identifier?.rawValue == "state.cancel-folder")
    let shell = try #require(issue1221Views(GridShellView.self, in: window.contentView).first)
    let display = shell.displayButton
    let point = display.convert(NSPoint(x: display.bounds.midX, y: display.bounds.midY), to: nil)
    try #require(window.contentView?.hitTest(point) === display)
    for (number, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: number + 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        window.sendEvent(event)
    }
    let slider = shell.displayPanel.sizeSlider
    try #require(shell.isDisplayPanelOpen && window.firstResponder === slider,
        "clicking Display opens its panel and focuses its visible slider")
    try #require(!slider.isHiddenOrHasHiddenAncestor && slider.isEnabled)
    gate.release()
    try await waitUntil("completed grid") { controller.gridSearchAvailable }
    #expect(window.firstResponder === slider, "completion keeps the focused Display slider")
    let grid = try #require(issue1221Views(GridBrowserView.self, in: window.contentView).first)
    #expect(grid.currentItemID != nil)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1312HiddenCanvasAfterTabYieldsToCompletedGrid() async throws {
    let context = try await Issue690Context()
    defer { context.close() }
    let gate = Issue1312ScanGate()
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: Task { context.services },
        motionPolicy: MotionPolicy(source: Issue349Motion()))
    context.controller = controller
    controller.annotateUI = context.ui
    controller.annotatePasteboard = context.pasteboard
    controller.folderScanningOverride = Issue1312GatedScanner(gate: gate)
    context.menu = CommandMenu(preferencesStore: InMemoryDisplayPreferencesStore(), openWithoutWindow: {},
        openSettings: {}, openDiagnostics: {}, windowController: { controller })
    let window = try #require(controller.window)
    issue690UnconstrainFrame(window)
    window.setContentSize(NSSize(width: 1280, height: 800))
    window.orderOut(nil)
    controller.openInput([context.first])
    try await waitUntil("initial image and folder scan completed") {
        controller.session.imageStatus == .showing && controller.session.imageLoader.fileURL == context.first
            && controller.session.folderScan?.sourceSnapshot?.isComplete == true
    }
    gate.enabled = true
    defer { gate.release(); controller.folderScanningOverride = nil }
    controller.openGrantedFolder(context.folder)
    try await waitUntil("scanner held during folder read") { gate.reached }
    let cancel = try #require(window.firstResponder as? NSButton)
    try #require(cancel.identifier?.rawValue == "state.cancel-folder")
    let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    window.sendEvent(tab)
    let canvas = try #require(issue1221Views(CanvasView.self, in: window.contentView).first)
    try #require(window.firstResponder === canvas && canvas.isHiddenOrHasHiddenAncestor,
        "Tab from reading Cancel leaves focus on the hidden canvas")
    gate.release()
    try await waitUntil("completed grid") { controller.gridSearchAvailable }
    let grid = try #require(issue1221Views(GridBrowserView.self, in: window.contentView).first)
    #expect(window.firstResponder === grid.collectionView)
}
