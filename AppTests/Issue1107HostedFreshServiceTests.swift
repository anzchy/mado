import AppKit
import Testing
import MadoApplication
import MadoInfrastructure

// #1107 (ADR-0024): runs inside the built Mado.app, against the text recognition service it embeds. launchd starts the
// service at most once every 10 seconds, so a request right after another can wait that long.

private func textImage(_ text: String) throws -> Data {
    let width = 420, height = 72
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    (text as NSString).draw(at: NSPoint(x: 14, y: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 30),
                                                                      .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    return try #require(rep.representation(using: .png, properties: [:]))
}

private func same(_ a: [TextRecognitionLine], _ b: [TextRecognitionLine]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { $0.text == $1.text && $0.box == $1.box && $0.characterBoxes == $1.characterBoxes }
}

private struct FailingInProcess: OnDeviceTextRecognitionProviding {
    func recognise(_ image: Data) async throws(TextRecognitionError) -> String {
        throw .recognitionFailed(domain: "com.apple.TextRecognition", code: 13)
    }
    func recogniseLines(_ image: Data) async throws(TextRecognitionError) -> [TextRecognitionLine] {
        throw .recognitionFailed(domain: "com.apple.TextRecognition", code: 13)
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
}

@Test func issue1107HostedServiceIsEmbeddedInTheAppAndTheHelper() throws {
    #expect(Bundle.main.bundleIdentifier == "io.github.anzchy.mado")
    let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
    for copy in ["XPCServices/MadoTextRecognitionService.xpc",
                 "Library/LoginItems/MadoCaptureHelper.app/Contents/XPCServices/MadoTextRecognitionService.xpc"] {
        let service = try #require(Bundle(url: contents.appendingPathComponent(copy)), "\(copy) is embedded")
        #expect(service.bundleIdentifier == TextRecognitionServiceName.bundled, "\(copy)")
        #expect(service.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "XPC!", "\(copy)")
        #expect(service.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                == Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, "\(copy)")
        #expect(service.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, "\(copy)")
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1107HostedEveryRequestGetsAProcessThatNeverRecognisedBefore() async throws {
    let image = try textImage("Mado fresh 1107")
    let expected = try await OnDeviceTextRecognitionProvider().recogniseLines(image)
    #expect(!expected.isEmpty, "the image has text")
    let client = XPCFreshProcessTextRecognition()

    let first = try await client.request(image)
    let second = try await client.request(image)
    #expect(first.processID != getpid() && second.processID != getpid(), "the service is not the App")
    #expect(first.processID > 0 && second.processID > 0)
    #expect(first.processID != second.processID, "two requests in a row reach two processes")
    #expect(same(first.lines, expected), "the service gives the in-process text, order and boxes")
    #expect(same(second.lines, expected))

    // Two at once (viewer explicit + select-on-image): each its own process, neither killed by the other.
    async let a = client.request(image)
    async let b = client.request(image)
    let (third, fourth) = try await (a, b)
    let ids = Set([first.processID, second.processID, third.processID, fourth.processID])
    #expect(ids.count == 4, "four requests, four processes: \(ids)")
    #expect(same(third.lines, expected) && same(fourth.lines, expected))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1107HostedInProcessFailureRecoversThroughTheBuiltService() async throws {
    let image = try textImage("Recover 1107")
    let expected = try await OnDeviceTextRecognitionProvider().recognise(image)
    let log = Lines()
    let provider = FreshProcessRetryingTextRecognition(inProcess: FailingInProcess(),
                                                       freshProcess: XPCFreshProcessTextRecognition(),
                                                       log: { log.add($0) })
    let result = try await TextRecognitionService(onDevice: provider).recognise(image, intent: .explicit)
    #expect(result.engine == .onDevice)
    #expect(result.text == expected)
    #expect(!result.text.isEmpty)
    #expect(log.all == ["onDevice inProcess=failed domain=com.apple.TextRecognition code=13", "onDevice retry=ok"])
}
