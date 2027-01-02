import AppKit
import MadoApplication
import MadoCore
import MadoInfrastructure
import MadoMacUI
import Testing

@MainActor private final class Issue1310ScanGate {
    private(set) var reached = false
    var enabled = true
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func hold() async {
        guard enabled, !released else { return }
        reached = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private struct Issue1310GatedScanner: FolderScanning {
    let gate: Issue1310ScanGate
    func scan(in folder: URL, root: ItemIdentityRoot, options: FolderScanOptions,
              emit: @Sendable ([FolderEntry]) async throws -> Void) async throws {
        await gate.hold()
        try await FolderBrowser().scan(in: folder, root: root, options: options, emit: emit)
    }
}

@MainActor private func issue1310Open(_ context: Issue690Context, scannerGate: Issue1310ScanGate) async throws
    -> CanvasWindowController {
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: Task { context.services },
        motionPolicy: MotionPolicy(source: Issue349Motion()))
    context.controller = controller
    controller.annotateUI = context.ui
    controller.annotatePasteboard = context.pasteboard
    controller.folderScanningOverride = Issue1310GatedScanner(gate: scannerGate)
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
    return controller
}

private struct Issue1310FocusPoint: CustomStringConvertible {
    let stage: String
    let gridVisible: Bool
    let searchAvailable: Bool
    let gridFocused: Bool
    let cancelFocused: Bool
    let focus: FocusContext
    var description: String {
        "\(stage): grid=\(gridVisible) search=\(searchAvailable) gridFocus=\(gridFocused) "
            + "cancelFocus=\(cancelFocused) session=\(focus)"
    }
}

@MainActor @Suite(.serialized) struct Issue1310FolderFocusTests {
    @Test(.timeLimit(.minutes(3))) func issue1310HeldReadFocusMeasurements() async throws {
        for (sameFolder, draft) in [(true, false), (true, true), (false, false), (false, true)] {
            let context = try await Issue690Context()
            defer { context.close() }
            let scannerGate = Issue1310ScanGate()
            scannerGate.enabled = false
            let controller = try await issue1310Open(context, scannerGate: scannerGate)
            scannerGate.enabled = true
            let window = try #require(controller.window)
            let native = try #require(window as? CommandWindow)
            let grid = try #require(issue1221Views(GridBrowserView.self, in: window.contentView).first)
            let newFolder = context.folder.appendingPathComponent("another-folder", isDirectory: true)
            if !sameFolder {
                try FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: context.first, to: newFolder.appendingPathComponent("a.png"))
            }
            let target = sameFolder ? context.folder : newFolder
            let gate = Issue1310ScanGate()
            var scanCompleted = false
            var scanNumber: Int?
            var trace: [Issue1310FocusPoint] = []
            func record(_ stage: String) {
                trace.append(Issue1310FocusPoint(stage: stage, gridVisible: controller.gridShellVisible,
                    searchAvailable: controller.gridSearchAvailable,
                    gridFocused: window.firstResponder === grid.collectionView,
                    cancelFocused: (window.firstResponder as? NSButton)?.identifier?.rawValue == "state.cancel-folder",
                    focus: controller.session.inspectorFocus.focus))
            }
            let originalResponderCallback = native.didChangeResponder
            native.didChangeResponder = { originalResponderCallback?(); record("responder") }
            defer {
                gate.release(); scannerGate.release(); controller.folderScanBeginHold = nil
                controller.folderScanningOverride = nil; controller.folderOpenLifecycleObserver = nil
                native.didChangeResponder = originalResponderCallback
            }
            controller.folderScanBeginHold = { await gate.hold() }
            controller.folderOpenLifecycleObserver = { event in
                if event.task == "scan" {
                    if event.kind == .entered, scanNumber == nil { scanNumber = event.number }
                    if event.kind == .completed, event.number == scanNumber { scanCompleted = true }
                }
                record("\(event)")
            }
            if draft { try context.perform("viewer.crop.menu") }
            record("before open")
            controller.openGrantedFolder(target)
            record("open returned")
            try await waitUntil("held folder read") { gate.reached }
            record("before scan")
            gate.release()
            try await waitUntil("scanner held") { scannerGate.reached }
            record("scanner held")
            let reading = try #require(trace.last)
            #expect(reading.gridVisible && !reading.searchAvailable && reading.cancelFocused && reading.focus == .tools,
                    "\(sameFolder ? "same" : "new") folder, draft=\(draft): \(trace)")
            scannerGate.release()
            try await waitUntil("folder scan completed") { scanCompleted }
            try await waitUntil("completed grid") { controller.gridSearchAvailable }
            record("grid visible")
            try await waitUntil("scan settled") { controller.session.folderScan?.isReadingFolder != true }
            record("settled")
            if sameFolder, let oldGrid = trace.firstIndex(where: { $0.searchAvailable && $0.gridFocused }),
               let readingIndex = trace.firstIndex(where: { $0.stage == "scanner held" }) {
                #expect(oldGrid < readingIndex, "the prior grid can become ready before the new scan: \(trace)")
            }
            #expect(window.firstResponder === grid.collectionView)
            #expect(controller.session.inspectorFocus.focus == .canvas)
            #expect(!controller.session.hasCropDraft && controller.cropBar.isHidden)
        }
    }
}
