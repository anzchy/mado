import AppKit
import MadoApplication
import MadoMacUI
import Testing

@MainActor private final class Issue1310ScanGate {
    private(set) var reached = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func hold() async {
        guard !released else { return }
        reached = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor @Suite(.serialized) struct Issue1310FolderFocusTests {
    @Test(.timeLimit(.minutes(3))) func issue1310HeldReadFocusMeasurements() async throws {
        for draft in [false, true] {
            let context = try await Issue690Context()
            defer { context.close() }
            let controller = try await context.open()
            let window = try #require(controller.window)
            let newFolder = context.folder.appendingPathComponent("another-folder", isDirectory: true)
            try FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: context.first, to: newFolder.appendingPathComponent("a.png"))
            let gate = Issue1310ScanGate()
            var scanCompleted = false
            defer { gate.release(); controller.folderScanBeginHold = nil; controller.folderOpenLifecycleObserver = nil }
            controller.folderScanBeginHold = { await gate.hold() }
            controller.folderOpenLifecycleObserver = { event in
                if event.task == "scan", event.kind == .completed { scanCompleted = true }
            }
            if draft { try context.perform("viewer.crop.menu") }

            func sample(_ stage: String) {
                let responder = window.firstResponder
                let name = responder.map { String(describing: type(of: $0)) } ?? "nil"
                print("issue1310 focus draft=\(draft) stage=\(stage) responder=\(name) session=\(controller.session.inspectorFocus.focus) grid=\(controller.gridShellVisible) search=\(controller.gridSearchAvailable)")
            }

            controller.openGrantedFolder(newFolder)
            try await waitUntil("held folder read") { gate.reached }
            sample("reading")
            #expect(String(describing: type(of: try #require(window.firstResponder))) == "ViewerStateButton")
            #expect(controller.session.inspectorFocus.focus == .tools)
            gate.release()
            try await waitUntil("folder scan completed") { scanCompleted }
            try await waitUntil("completed grid") { controller.gridSearchAvailable }
            sample("grid-visible")
            #expect(String(describing: type(of: try #require(window.firstResponder))) == "GridCollectionView")
            #expect(controller.session.inspectorFocus.focus == .canvas)
            try await waitUntil("scan settled") { controller.session.folderScan?.isReadingFolder != true }
            sample("settled")
            #expect(String(describing: type(of: try #require(window.firstResponder))) == "GridCollectionView")
            #expect(controller.session.inspectorFocus.focus == .canvas)
        }
    }
}
