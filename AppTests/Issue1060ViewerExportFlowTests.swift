import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure

private actor Issue1060FlowLeases: AccessLeasing {
    private var acquired = 0
    private var released = 0
    func acquire(_ request: AccessRequest) async throws -> AccessLease {
        acquired += 1
        switch request {
        case .root(let id, let file): return AccessLease(url: file.deletingLastPathComponent(), rootID: id)
        case .fileGrant(let file): return AccessLease(url: file, rootID: nil, resolvedFileURL: file)
        }
    }
    func release(_ lease: AccessLease) async { released += 1 }
    func counts() -> (Int, Int) { (acquired, released) }
}

private struct Issue1060FlowFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issue1060-flow-\(UUID())")
    let source: URL
    let target: URL
    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = folder.appendingPathComponent("source.png")
        target = folder.appendingPathComponent("export.png")
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bytes = Data([255, 0, 0, 255, 0, 0, 255, 255])
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let image = try #require(CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: 8, space: space,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
    }
    func cleanup() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor private final class Issue1060FlowGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var entered = false
    func wait() async {
        entered = true
        // A latch: a release that came first lets a late operation through at once.
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

@MainActor private func issue1060FlowWindow() -> NSWindow {
    NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 680),
             styleMask: [.titled], backing: .buffered, defer: false)
}

/// One wait budget per test, shared by all of its waits, so every wait ends with its
/// named message well before the suite's two-minute limit, however the time is spread.
@MainActor private struct Issue1060FlowDeadline {
    let budget: Duration
    let end: ContinuousClock.Instant
    init(budget: Duration = .seconds(90)) {
        self.budget = budget
        end = ContinuousClock.now + budget
    }
    func wait(_ state: String, _ condition: () -> Bool) async throws {
        while !condition() && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "Timed out waiting for \(state): the test's \(budget) wait budget ran out")
    }
}

@MainActor private func issue1060FlowSelection(source: URL, target: URL) throws -> ExportSaveSelection {
    let binding = ExportSavePanelBinding(source: source)
    binding.filename(target.lastPathComponent, confirmed: true, displayedURL: target)
    try binding.validate(target)
    return try #require(try binding.complete(response: .OK, selectedURL: target))
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct Issue1060ViewerExportFlowTests {
    @Test func issue1060FlowClosesOptionsBeforeDestinationAndWritesCapturedOutput() async throws {
        let deadline = Issue1060FlowDeadline()
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let sourceBytes = try Data(contentsOf: fixture.source)
        let window = issue1060FlowWindow()
        let leases = Issue1060FlowLeases()
        var destinationSawClosedOptions = false
        var result: ViewerExportFlow.Result?
        let flow = ViewerExportFlow(window: window, leases: leases,
            destination: { source, format, presentingWindow in
                destinationSawClosedOptions = presentingWindow.attachedSheet == nil
                #expect(format == .png)
                #expect(source == fixture.source)
                return try issue1060FlowSelection(source: source, target: fixture.target)
            })
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { true }, completion: { result = $0 }) else {
            Issue.record("valid Viewer export was not admitted")
            return
        }
        let duplicateAdmitted = flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                                           isCurrent: { true }, completion: { _ in Issue.record("duplicate callback") })
        #expect(!duplicateAdmitted)
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        let sheet = try #require(flow.activeSheet)
        #expect(window.attachedSheet != nil)
        #expect(sheet.formatPopup.indexOfSelectedItem == 1)
        sheet.submit()
        try await deadline.wait("the export completion") { result != nil }
        #expect(destinationSawClosedOptions)
        #expect(!flow.isBusy && flow.activeSheet == nil)
        if case .saved(let url) = result { #expect(url == fixture.target) }
        else { Issue.record("expected saved result") }
        let output = try #require(CGImageSourceCreateWithURL(fixture.target as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
        #expect(image.width == 2 && image.height == 1)
        #expect(try Data(contentsOf: fixture.source) == sourceBytes)
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }

    @Test func issue1060FlowRejectsStalePreparationBeforeShowingSheet() async throws {
        let deadline = Issue1060FlowDeadline()
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let window = issue1060FlowWindow()
        let leases = Issue1060FlowLeases()
        let gate = Issue1060FlowGate()
        defer { gate.release() }
        var current = true
        var result: ViewerExportFlow.Result?
        let flow = ViewerExportFlow(window: window, leases: leases,
            prepare: { operation, source, recipe, access in
                let model = try await operation.prepare(source: source, recipe: recipe, access: access)
                await gate.wait()
                return model
            })
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { current }, completion: { result = $0 }) else {
            Issue.record("prepare was not admitted")
            return
        }
        try await deadline.wait("the injected operation gate") { gate.entered }
        #expect(flow.isBusy && flow.activeSheet == nil)
        current = false
        gate.release()
        try await deadline.wait("the export completion") { result != nil }
        if case .noLongerCurrent = result {} else { Issue.record("stale prepare must not present") }
        #expect(window.attachedSheet == nil)
        #expect(!flow.isBusy && flow.activeSheet == nil)
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }

    @Test func issue1060FlowOptionsAndDestinationCancellationReleaseAdmission() async throws {
        let deadline = Issue1060FlowDeadline()
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let window = issue1060FlowWindow()
        let leases = Issue1060FlowLeases()
        var result: ViewerExportFlow.Result?
        var destinationCount = 0
        let flow = ViewerExportFlow(window: window, leases: leases,
            destination: { _, _, _ in destinationCount += 1; return nil })
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { true }, completion: { result = $0 }) else {
            Issue.record("first invocation was not admitted")
            return
        }
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        flow.activeSheet?.cancel()
        if case .cancelled = result {} else { Issue.record("options cancel did not complete") }
        #expect(destinationCount == 0 && !flow.isBusy)
        result = nil
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { true }, completion: { result = $0 }) else {
            Issue.record("retry after options cancel was not admitted")
            return
        }
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        flow.activeSheet?.submit()
        try await deadline.wait("the export completion") { result != nil }
        if case .cancelled = result {} else { Issue.record("destination cancel did not complete") }
        #expect(destinationCount == 1 && !flow.isBusy)
        #expect(!FileManager.default.fileExists(atPath: fixture.target.path))
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }

    @Test func issue1060FlowPostSubmitContextChangeWritesButSuppressesFeedback() async throws {
        let deadline = Issue1060FlowDeadline()
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let window = issue1060FlowWindow()
        let gate = Issue1060FlowGate()
        defer { gate.release() }
        let leases = Issue1060FlowLeases()
        var current = true
        var result: ViewerExportFlow.Result?
        let flow = ViewerExportFlow(window: window, leases: leases,
            destination: { source, _, _ in
                await gate.wait()
                return try issue1060FlowSelection(source: source, target: fixture.target)
            })
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { current }, completion: { result = $0 }) else {
            Issue.record("invocation was not admitted")
            return
        }
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        flow.activeSheet?.submit()
        try await deadline.wait("the injected operation gate") { gate.entered }
        #expect(flow.isBusy)
        let duplicateAdmitted = flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                                           isCurrent: { true }, completion: { _ in Issue.record("duplicate callback") })
        #expect(!duplicateAdmitted)
        current = false
        gate.release()
        try await deadline.wait("the export completion") { result != nil }
        if case .noLongerCurrent = result {} else { Issue.record("stale feedback was not suppressed") }
        #expect(!flow.isBusy)
        let output = try #require(CGImageSourceCreateWithURL(fixture.target as CFURL, nil))
        #expect(CGImageSourceGetCount(output) == 1)
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }

    @Test func issue1060FlowContextChangeWhileOptionsVisibleRetiresWithoutDestination() async throws {
        let deadline = Issue1060FlowDeadline()
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let window = issue1060FlowWindow()
        let leases = Issue1060FlowLeases()
        var current = true
        var destinationCount = 0
        var result: ViewerExportFlow.Result?
        let flow = ViewerExportFlow(window: window, leases: leases,
            destination: { source, _, _ in
                destinationCount += 1
                return try issue1060FlowSelection(source: source, target: fixture.target)
            })
        let admitted = flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                                  isCurrent: { current }, completion: { result = $0 })
        #expect(admitted)
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        let sheet = try #require(flow.activeSheet)
        #expect(window.attachedSheet != nil)
        current = false
        sheet.submit()
        try await deadline.wait("the export completion") { result != nil }
        if case .noLongerCurrent = result {} else { Issue.record("stale options submission was not retired") }
        #expect(destinationCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.target.path))
        #expect(!flow.isBusy && flow.activeSheet == nil && window.attachedSheet == nil)
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }

    @Test func issue1060FlowRejectsOccupiedModalSlotAndInvalidContext() {
        let window = issue1060FlowWindow()
        let flow = ViewerExportFlow(window: window, leases: Issue1060FlowLeases())
        let source = URL(fileURLWithPath: "/synthetic/source.png")
        let invalidAdmitted = flow.start(source: source, recipe: .identity, access: .fileGrant(source),
                                         isCurrent: { false }, completion: { _ in Issue.record("invalid context callback") })
        #expect(!invalidAdmitted)
        let foreign = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(foreign)
        let occupiedAdmitted = flow.start(source: source, recipe: .identity, access: .fileGrant(source),
                                          isCurrent: { true }, completion: { _ in Issue.record("occupied modal callback") })
        #expect(!occupiedAdmitted)
        #expect(!flow.isBusy)
        window.endSheet(foreign)
    }

    @Test func issue1060FlowDestinationFailureAndLateOldSheetCannotRetireRetry() async throws {
        let deadline = Issue1060FlowDeadline()
        enum ChoiceFailure: Error { case failed }
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let window = issue1060FlowWindow()
        let leases = Issue1060FlowLeases()
        var choiceCount = 0
        var results: [ViewerExportFlow.Result] = []
        let flow = ViewerExportFlow(window: window, leases: leases,
            destination: { _, _, _ in
                choiceCount += 1
                if choiceCount == 1 { throw ChoiceFailure.failed }
                return nil
            })
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { true }, completion: { results.append($0) }) else {
            Issue.record("first invocation was not admitted")
            return
        }
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        let oldSheet = try #require(flow.activeSheet)
        oldSheet.submit()
        try await deadline.wait("the first export completion") { results.count == 1 }
        if case .failed(.destinationFailed) = results.first {} else { Issue.record("destination failure was not typed") }
        #expect(!flow.isBusy && window.attachedSheet == nil)
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { true }, completion: { results.append($0) }) else {
            Issue.record("retry after destination failure was not admitted")
            return
        }
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        let retrySheet = try #require(flow.activeSheet)
        oldSheet.cancel()
        oldSheet.submit()
        #expect(flow.isBusy && flow.activeSheet === retrySheet)
        retrySheet.submit()
        try await deadline.wait("the retry export completion") { results.count == 2 }
        if case .cancelled = results.last {} else { Issue.record("retry result changed by old sheet") }
        #expect(choiceCount == 2 && !flow.isBusy)
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }

    @Test func issue1060FlowInspectionFailureRetiresAdmissionWithoutSheet() async throws {
        let deadline = Issue1060FlowDeadline()
        let window = issue1060FlowWindow()
        let leases = Issue1060FlowLeases()
        let missing = URL(fileURLWithPath: "/synthetic/issue1060-missing.png")
        var result: ViewerExportFlow.Result?
        let flow = ViewerExportFlow(window: window, leases: leases)
        guard flow.start(source: missing, recipe: .identity, access: .fileGrant(missing),
                         isCurrent: { true }, completion: { result = $0 }) else {
            Issue.record("inspection invocation was not admitted")
            return
        }
        try await deadline.wait("the export completion") { result != nil }
        if case .failed(.inspectFailed) = result {} else { Issue.record("inspection failure was not typed") }
        #expect(!flow.isBusy && flow.activeSheet == nil && window.attachedSheet == nil)
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }

    @Test func issue1060FlowSubmittedWriteFinishesAfterHostCloses() async throws {
        let deadline = Issue1060FlowDeadline()
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let window = issue1060FlowWindow()
        var result: ViewerExportFlow.Result?
        var flow: ViewerExportFlow? = ViewerExportFlow(window: window, leases: Issue1060FlowLeases(),
            destination: { source, _, _ in
                try issue1060FlowSelection(source: source, target: fixture.target)
            })
        #expect(flow?.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                            isCurrent: { true }, completion: { result = $0 }) == true)
        try await deadline.wait("the export options sheet") { flow?.activeSheet != nil }
        flow?.activeSheet?.submit()
        flow = nil
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try await deadline.wait("the export completion") { result != nil }
        if case .noLongerCurrent = result {} else { Issue.record("closed host received feedback") }
        #expect(FileManager.default.fileExists(atPath: fixture.target.path))
    }

    @Test func issue1060FlowWindowCloseDismissesChoicesAndRetiresAdmission() async throws {
        let deadline = Issue1060FlowDeadline()
        let fixture = try Issue1060FlowFixture()
        defer { fixture.cleanup() }
        let window = issue1060FlowWindow()
        let leases = Issue1060FlowLeases()
        var current = true
        var result: ViewerExportFlow.Result?
        let flow = ViewerExportFlow(window: window, leases: leases)
        guard flow.start(source: fixture.source, recipe: .identity, access: .fileGrant(fixture.source),
                         isCurrent: { current }, completion: { result = $0 }) else {
            Issue.record("invocation was not admitted")
            return
        }
        try await deadline.wait("the export options sheet") { flow.activeSheet != nil }
        #expect(window.attachedSheet != nil)
        current = false
        window.close()
        try await deadline.wait("the export flow to retire") { !flow.isBusy }
        #expect(!flow.isBusy && flow.activeSheet == nil)
        if case .noLongerCurrent = result {} else { Issue.record("closed window still owns export feedback") }
        let counts = await leases.counts()
        #expect(counts.0 == counts.1)
    }


}
