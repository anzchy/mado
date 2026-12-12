import Foundation
import Testing
import MadoCore
import MadoApplication

private enum Issue1060EstimateFailure: Error { case failed }

private actor Issue1060EstimateGate {
    private struct Call {
        let options: ExportOptions
        let continuation: CheckedContinuation<Int, Error>
    }
    private var calls: [Call] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func estimate(_ options: ExportOptions) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            calls.append(Call(options: options, continuation: continuation))
            let ready = waiters.filter { calls.count >= $0.0 }
            waiters.removeAll { calls.count >= $0.0 }
            for (_, waiter) in ready { waiter.resume() }
        }
    }
    func waitForCalls(_ count: Int) async {
        if calls.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
    func count() -> Int { calls.count }
    func options(at index: Int) -> ExportOptions { calls[index].options }
    func succeed(_ index: Int, bytes: Int) { calls[index].continuation.resume(returning: bytes) }
    func fail(_ index: Int) { calls[index].continuation.resume(throwing: Issue1060EstimateFailure.failed) }
}

@MainActor private func issue1060OptionsModel(
    format: ExportFormat = .jpeg, dimensions: ExportDimensions = .init(width: 9, height: 7),
    source: String = "first.jpg", gate: Issue1060EstimateGate = .init()
) -> ExportOptionsModel {
    ExportOptionsModel(source: URL(fileURLWithPath: "/synthetic/\(source)"), recipe: .identity,
                       inspection: .init(defaultFormat: format, originalDimensions: dimensions),
                       estimator: { _, _, options in try await gate.estimate(options) })
}

@MainActor private func issue1060WaitUntil(_ predicate: () -> Bool) async {
    while !predicate() { await Task.yield() }
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct Issue1060ExportOptionsModelTests {

@Test @MainActor func issue1060OptionsDefaultsFollowEachInspection() throws {
    for format in [ExportFormat.jpeg, .png, .png] { // opaque JPEG, opaque PNG, transparent PNG inspections
        let model = issue1060OptionsModel(format: format)
        #expect(model.format == format)
        #expect(model.size == .original)
        #expect(model.jpegQuality == 85)
        #expect(model.metadata == .removeGPS)
        #expect(model.selectedDimensions == ExportDimensions(width: 9, height: 7))
        let options = try model.selectedOptions()
        #expect(options.format == format)
        #expect(options.size == .original)
        #expect(options.jpegQuality == 85)
        #expect(options.metadata == .removeGPS)
        model.close()
    }
}

@Test @MainActor func issue1060OptionsSizesUseEngineRoundingAndMinimumOnePixel() throws {
    let model = issue1060OptionsModel(dimensions: .init(width: 9, height: 1))
    #expect(model.dimensions(for: .original) == .init(width: 9, height: 1))
    #expect(model.dimensions(for: .percent75) == .init(width: 7, height: 1))
    #expect(model.dimensions(for: .percent50) == .init(width: 5, height: 1))
    #expect(model.dimensions(for: .percent25) == .init(width: 2, height: 1))
    model.chooseSize(.percent75)
    #expect(model.selectedDimensions == .init(width: 7, height: 1))
    #expect(try model.selectedOptions().size == .percent75)
    model.close()
}

@Test @MainActor func issue1060OptionsReopeningStartsFreshAndSubmissionIsImmutable() throws {
    let first = issue1060OptionsModel()
    first.chooseFormat(.png)
    first.chooseSize(.percent25)
    first.chooseJPEGQuality(12)
    first.chooseMetadata(.keepAll)
    let submitted = try first.submit()
    #expect(submitted.source.lastPathComponent == "first.jpg")
    #expect(submitted.recipe == .identity)
    #expect(submitted.options.format == .png)
    #expect(submitted.options.size == .percent25)
    #expect(submitted.options.jpegQuality == 12)
    #expect(submitted.options.metadata == .keepAll)
    let second = issue1060OptionsModel(format: .jpeg, source: "other.heic")
    #expect(second.source.lastPathComponent == "other.heic")
    #expect(second.format == .jpeg)
    #expect(second.size == .original)
    #expect(second.jpegQuality == 85)
    #expect(second.metadata == .removeGPS)
    second.chooseMetadata(.removeAll)
    #expect(submitted.options.metadata == .keepAll)
    second.close()
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060JPEGEstimateShowsActualBytesAndUnavailableError() async throws {
    let gate = Issue1060EstimateGate()
    let model = issue1060OptionsModel(gate: gate)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(1)
    #expect(await gate.options(at: 0).jpegQuality == 85)
    await gate.succeed(0, bytes: 2134)
    await issue1060WaitUntil { model.estimate == .bytes(2134) }
    model.chooseJPEGQuality(40)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(2)
    #expect(await gate.options(at: 1).jpegQuality == 40)
    await gate.fail(1)
    await issue1060WaitUntil { model.estimate == .unavailable }
    model.close()
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OldEstimateCannotReplaceNewerEvenWhenCancellationIgnored() async throws {
    let gate = Issue1060EstimateGate()
    let model = issue1060OptionsModel(gate: gate)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(1)
    model.chooseJPEGQuality(40)
    await gate.waitForCalls(2)
    await gate.succeed(1, bytes: 400)
    await issue1060WaitUntil { model.estimate == .bytes(400) }
    await gate.succeed(0, bytes: 850)
    await issue1060WaitUntil { model.estimate == .bytes(400) && model.activeEstimateCount == 0 }
    #expect(model.estimate == .bytes(400))
    model.close()
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060RapidEditsKeepOnlyNewestQueuedFullEncode() async throws {
    let gate = Issue1060EstimateGate()
    let model = issue1060OptionsModel(gate: gate)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(1)
    model.chooseJPEGQuality(70)
    await gate.waitForCalls(2)
    model.chooseJPEGQuality(60)
    model.chooseSize(.percent50)
    model.chooseMetadata(.removeAll)
    #expect(model.activeEstimateCount == 2)
    #expect(await gate.count() == 2)
    await gate.succeed(1, bytes: 700)
    await gate.waitForCalls(3)
    let newest = await gate.options(at: 2)
    #expect(newest.jpegQuality == 60)
    #expect(newest.size == .percent50)
    #expect(newest.metadata == .removeAll)
    await gate.succeed(2, bytes: 260)
    await issue1060WaitUntil { model.estimate == .bytes(260) }
    await gate.succeed(0, bytes: 850)
    await issue1060WaitUntil { model.activeEstimateCount == 0 }
    #expect(model.estimate == .bytes(260))
    model.close()
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060PNGAndCloseHideEstimatesAndSubmissionStaysFixed() async throws {
    let gate = Issue1060EstimateGate()
    let model = issue1060OptionsModel(gate: gate)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(1)
    model.chooseFormat(.png)
    #expect(model.estimate == .hidden)
    #expect(await gate.count() == 1)
    await gate.succeed(0, bytes: 999)
    await issue1060WaitUntil { model.activeEstimateCount == 0 }
    #expect(model.estimate == .hidden)
    model.chooseFormat(.jpeg)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(2)
    let submitted = try model.submit()
    #expect(submitted.options.format == .jpeg)
    #expect(model.estimate == .hidden)
    await gate.succeed(1, bytes: 123)
    await issue1060WaitUntil { model.activeEstimateCount == 0 }
    #expect(model.estimate == .hidden)
    #expect(submitted.options.format == .jpeg)
    model.chooseJPEGQuality(5)
    #expect(await gate.count() == 2)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060WrongOwnershipMutantCannotPublishOlderBytes() async throws {
    let gate = Issue1060EstimateGate()
    let model = issue1060OptionsModel(gate: gate)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(1)
    model.chooseJPEGQuality(25)
    await gate.waitForCalls(2)
    await gate.succeed(1, bytes: 25)
    await issue1060WaitUntil { model.estimate == .bytes(25) }
    await gate.succeed(0, bytes: 85)
    await issue1060WaitUntil { model.activeEstimateCount == 0 }
    #expect(model.estimate == .bytes(25))
    model.close()
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060TwoWindowsKeepEstimatesSeparate() async throws {
    let firstGate = Issue1060EstimateGate(), secondGate = Issue1060EstimateGate()
    let first = issue1060OptionsModel(source: "first.jpg", gate: firstGate)
    let second = issue1060OptionsModel(source: "second.jpg", gate: secondGate)
    try #require(first.estimate == .pending && second.estimate == .pending)
    await firstGate.waitForCalls(1)
    await secondGate.waitForCalls(1)
    first.chooseJPEGQuality(30)
    await firstGate.waitForCalls(2)
    await firstGate.succeed(1, bytes: 30)
    await issue1060WaitUntil { first.estimate == .bytes(30) }
    #expect(second.estimate == .pending)
    #expect(second.jpegQuality == 85)
    await secondGate.succeed(0, bytes: 85)
    await issue1060WaitUntil { second.estimate == .bytes(85) }
    await firstGate.succeed(0, bytes: 900)
    await issue1060WaitUntil { first.activeEstimateCount == 0 }
    #expect(first.estimate == .bytes(30))
    #expect(second.estimate == .bytes(85))
    #expect(first.source.lastPathComponent == "first.jpg")
    #expect(second.source.lastPathComponent == "second.jpg")
    first.close()
    second.close()
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060PNGSessionDoesNotStartEstimateWork() async throws {
    let gate = Issue1060EstimateGate()
    let model = issue1060OptionsModel(format: .png, gate: gate)
    #expect(model.estimate == .hidden)
    model.chooseSize(.percent75)
    model.chooseMetadata(.removeAll)
    #expect(await gate.count() == 0)
    model.chooseFormat(.jpeg)
    try #require(model.estimate == .pending)
    await gate.waitForCalls(1)
    await gate.succeed(0, bytes: 123)
    await issue1060WaitUntil { model.estimate == .bytes(123) }
    model.close()
    model.chooseFormat(.png)
    #expect(await gate.count() == 1)
}
}
