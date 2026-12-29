import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #1273 fix1 F2: two cold requests overlap. A writes its mark and waits for its open, B writes its own and opens,
// then A's open fails: A clears only the mark it wrote, so B's launch is still marked. Text and table, in both
// orders, with B's open finishing before or after A fails. The mark is a real file in a temporary directory.

private actor Gate1273F2 {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }
}

private struct OpenFailed1273F2: Error {}

private enum Kind1273F2: CaseIterable { case text, table }

private let helper1273F2 = URL(fileURLWithPath: "/Applications/Mado.app/Contents/Library/LoginItems/MadoCaptureHelper.app")

private func launcher1273F2(_ mark: FileCaptureBackgroundLaunchMark,
                            open: @escaping @Sendable (URL) async throws -> Void) -> CaptureMadoLauncher {
    CaptureMadoLauncher(helperBundle: helper1273F2, openInBackground: open, openTextInBackground: open,
                        textLaunchMark: mark, isRunning: { _ in false }, log: { _ in })
}

private func deliver1273F2(_ launcher: CaptureMadoLauncher, _ kind: Kind1273F2) async throws {
    switch kind {
    case .text: try await launcher.deliverTextRequest()
    case .table: try await launcher.deliverTableRequest(.image)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1273Fix1AFailedOpenKeepsAnotherRequestsMark() async throws {
    for first in Kind1273F2.allCases {
        for second in Kind1273F2.allCases {
            for secondOpensFirst in [true, false] {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("capture-launch-1273-\(UUID())", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let mark = FileCaptureBackgroundLaunchMark(directory: directory)
                let aOpening = Gate1273F2(), aFails = Gate1273F2(), bOpening = Gate1273F2(), bOpens = Gate1273F2()
                let a = launcher1273F2(mark) { _ in
                    await aOpening.open()
                    await aFails.wait()
                    throw OpenFailed1273F2()
                }
                let b = launcher1273F2(mark) { _ in
                    await bOpening.open()
                    await bOpens.wait()
                }
                let taskA = Task { try await deliver1273F2(a, first) }
                await aOpening.wait()
                let taskB = Task { try await deliver1273F2(b, second) }
                await bOpening.wait()
                if secondOpensFirst {
                    await bOpens.open()
                    try await taskB.value
                }
                await aFails.open()
                await #expect(throws: OpenFailed1273F2.self) { try await taskA.value }
                if !secondOpensFirst {
                    await bOpens.open()
                    try await taskB.value
                }
                #expect(mark.take(now: Date()), "\(first) failed after \(second) wrote: \(second)'s mark stays")
                #expect(!mark.take(now: Date()), "and is taken once")
            }
        }
    }
}

@Test(.timeLimit(.minutes(2))) func issue1273Fix1AFailedOpenAloneClearsItsOwnMark() async throws {
    for kind in Kind1273F2.allCases {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-launch-1273-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mark = FileCaptureBackgroundLaunchMark(directory: directory)
        let launcher = launcher1273F2(mark) { _ in throw OpenFailed1273F2() }
        await #expect(throws: OpenFailed1273F2.self) { try await deliver1273F2(launcher, kind) }
        #expect(!mark.take(now: Date()), "\(kind): a failed launch leaves no mark for the next normal launch")
    }
}
