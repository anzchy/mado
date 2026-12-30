import Foundation
import Testing
import MadoCore
@testable import MadoApplication
import MadoInfrastructure

@MainActor private final class Issue1239Host: ViewerInputHost, ViewerImageHost {
    let session = ViewerSession()
    let access = InputLeases()
    let pipeline = InputPipeline()
    let loaderIntent = AccessIntent()
    var onFailure: (() -> Void)?
    var opens: [URL] = []
    var notices: [ViewerInputNotice] = []
    var installed: [URL] = []

    init() { session.imageLoader.host = self }
    func admission(gate: InputGate? = nil) -> ViewerInputAdmission {
        ViewerInputAdmission(access: access, pipeline: pipeline, maximumPixelSize: 64) { _ in
            await gate?.pause()
            return nil
        }
    }
    func openInputImage(_ url: URL, accessRequest: AccessRequest?) {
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
    func showInputNotice(_ notice: ViewerInputNotice) { notices.append(notice) }
    func promptForInputFolder(_ folder: URL) {}
    func beginImageOpening() {}
    func installImage(_ image: DecodedImage, fileURL: URL) { installed.append(fileURL) }
    func imageLoadFailed(_ error: any Error) {
        let action = onFailure
        onFailure = nil
        action?()
    }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239FailedOpenCleanupCannotDropNextOpen() async throws {
    for secondBroken in [false, true] {
        let host = Issue1239Host(), intent = AccessIntent(), gate = InputGate()
        let broken = URL(fileURLWithPath: "/photos/truncated.png")
        let second = URL(fileURLWithPath: "/photos/second.png")
        // A truncated PNG is admitted by the header probe, then fails during the image load.
        await host.pipeline.fail(broken, ImageLoadError(.corruptImage))
        if secondBroken { await host.pipeline.fail(second, ImageLoadError(.corruptImage)) }
        var secondTask: Task<Void, Never>?
        host.onFailure = {
            let operation = intent.begin()
            secondTask = Task {
                await host.session.openInput([second], operation: operation, admission: host.admission(gate: gate), host: host)
            }
        }
        await host.session.openInput([broken], operation: intent.begin(), admission: host.admission(), host: host)
        await gate.waitForEntry()
        #expect(host.session.imageStatus == .failed(.corruptImage, "truncated.png"))
        // The first failure's late cleanup changes the loader generation while the new probe is suspended.
        host.session.closeImage()
        await gate.resume()
        await secondTask?.value
        await host.session.imageLoader.loadTask?.value
        #expect(host.opens == [broken, second])
        #expect(host.notices.isEmpty)
        #expect(host.session.imageStatus == (secondBroken ? .failed(.corruptImage, "second.png") : .showing))
        #expect(host.installed.allSatisfy { $0 == second }, "neither decode tier may flash the earlier image")
        host.installed = Array(host.installed.prefix(1)) // Preview and full-detail callbacks may both install this image.
        #expect(host.installed == (secondBroken ? [] : [second]))
        host.session.closeImage()
        await host.access.waitForDrain()
    }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239ThreeOpensOnlyLastMayPresent() async {
    let host = Issue1239Host(), intent = AccessIntent(), firstGate = InputGate(), secondGate = InputGate()
    let first = URL(fileURLWithPath: "/photos/first.png")
    let second = URL(fileURLWithPath: "/photos/second.png")
    let last = URL(fileURLWithPath: "/photos/last.png")
    let firstOperation = intent.begin()
    let one = Task { await host.session.openInput([first], operation: firstOperation, admission: host.admission(gate: firstGate), host: host) }
    await firstGate.waitForEntry()
    let secondOperation = intent.begin()
    let two = Task { await host.session.openInput([second], operation: secondOperation, admission: host.admission(gate: secondGate), host: host) }
    await secondGate.waitForEntry()
    await host.session.openInput([last], operation: intent.begin(), admission: host.admission(), host: host)
    await secondGate.resume(); await firstGate.resume()
    await one.value; await two.value
    await host.session.imageLoader.loadTask?.value
    #expect(host.opens == [last])
    #expect(host.installed.allSatisfy { $0 == last }, "no earlier image may flash")
    host.installed = Array(host.installed.prefix(1))
    #expect(host.installed == [last])
    host.session.closeImage()
    await host.access.waitForDrain()
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239PagingAndClosingStillDropPendingOpen() async {
    for departure in ["page", "close"] {
        let host = Issue1239Host(), intent = AccessIntent(), gate = InputGate()
        let pendingURL = URL(fileURLWithPath: "/photos/pending.png")
        let operation = intent.begin()
        let pending = Task { await host.session.openInput([pendingURL], operation: operation, admission: host.admission(gate: gate), host: host) }
        await gate.waitForEntry()
        if departure == "page" { host.session.perform(.next, from: .key) }
        else { intent.invalidate(); host.session.closeImage() }
        await gate.resume(); await pending.value
        #expect(host.opens.isEmpty)
        #expect(host.installed.isEmpty)
        #expect(host.notices.isEmpty)
        host.session.closeImage()
        await host.access.waitForDrain()
    }
}

@MainActor private final class Issue1239RealHost: ViewerInputHost, ViewerImageHost {
    let session = ViewerSession()
    let access = InputLeases()
    let pipeline = ImageIOPipeline()
    let loaderIntent = AccessIntent()
    var onFailure: (() -> Void)?
    var opens: [URL] = []
    var installed: [URL] = []
    var notices: [ViewerInputNotice] = []

    init() { session.imageLoader.host = self }
    func admission(gate: InputGate? = nil) -> ViewerInputAdmission {
        ViewerInputAdmission(access: access, pipeline: pipeline, maximumPixelSize: 64) { _ in
            await gate?.pause()
            return nil
        }
    }
    func openInputImage(_ url: URL, accessRequest: AccessRequest?) {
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
    func showInputNotice(_ notice: ViewerInputNotice) { notices.append(notice) }
    func promptForInputFolder(_ folder: URL) {}
    func beginImageOpening() {}
    func installImage(_ image: DecodedImage, fileURL: URL) { installed.append(fileURL) }
    func imageLoadFailed(_ error: any Error) {
        let action = onFailure
        onFailure = nil
        action?()
    }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239RealTruncatedPNGThenImmediateValidOpen() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let broken = root.appendingPathComponent("TestAssets/synthetic/truncated.png")
    let valid = root.appendingPathComponent("TestAssets/synthetic/portrait-2x3.png")
    let host = Issue1239RealHost(), intent = AccessIntent(), gate = InputGate()
    var secondTask: Task<Void, Never>?
    host.onFailure = {
        let operation = intent.begin()
        secondTask = Task {
            await host.session.openInput([valid], operation: operation, admission: host.admission(gate: gate), host: host)
        }
    }
    await host.session.openInput([broken], operation: intent.begin(), admission: host.admission(), host: host)
    await gate.waitForEntry()
    #expect(host.session.imageStatus == .failed(.corruptImage, "truncated.png"))
    host.session.closeImage()
    await gate.resume()
    await secondTask?.value
    await host.session.imageLoader.loadTask?.value
    #expect(host.opens == [broken, valid])
    #expect(host.installed.last == valid)
    #expect(host.installed.allSatisfy { $0 == valid })
    #expect(host.session.imageStatus == .showing)
    #expect(host.notices.isEmpty)
    host.session.closeImage()
    await host.access.waitForDrain()
}
