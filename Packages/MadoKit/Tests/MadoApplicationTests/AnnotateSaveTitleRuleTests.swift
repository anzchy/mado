import CoreGraphics
import Foundation
import Testing
import MadoCore
@testable import MadoApplication

// #1223 (P7-11, EDIT-08; spec #1218) WI-1: 存储's title asks the save's own rule whether a save started now opens the
// save panel. Matrix .claude/tdd-guardian/tests-20261225-i1223.md, cases R1–R3. Real Session, real AnnotatedCopyPlan.

@MainActor private final class TitleRuleHost: AnnotateSaveHost {
    var hasImage = true
    var saves: [AnnotateSaveRequest] = []
    func performCanvas(_ command: CommandID, from entry: CommandEntry) {}
    func performCanvasZoom(_ command: CommandID, from entry: CommandEntry) -> Double? { nil }
    func requestOpen() {}
    func applyFocus(_ focus: FocusContext) {}
    func showInspector(_ visible: Bool) {}
    func presentGridItem(_ id: ItemID) {}
    func returnToGrid() {}
    func performAnnotatedCopySave(_ request: AnnotateSaveRequest) { saves.append(request) }
}

@MainActor private struct TitleRuleSession {
    let session: ViewerSession
    let host: TitleRuleHost
    let loadHost: LoadHost
    static let url = URL(fileURLWithPath: "/photos/Trip/a.png")

    /// A folder Preview Set showing one image, in Annotate Mode.
    static func annotating() async -> TitleRuleSession {
        let host = TitleRuleHost(), loadHost = LoadHost()
        let session = ViewerSession(host: host)
        session.imageLoader.host = loadHost
        let ids = sessionItems()
        session.beginBrowsing(items: ids, sourceVersion: .init(1), scrollAnchor: nil)
        session.select(ids[1])
        CommandRouter(implementedCommands: Set(CommandID.allCases)).route(.preview, from: .key, to: session)
        session.openImage(url, maximumPixelSize: 512) {
            try await AccessImageSource.open(.fileGrant(url), access: LoadLeases(), pipeline: LoadPipeline())
        }
        await session.imageLoader.loadTask?.value
        session.enterAnnotateMode()
        return TitleRuleSession(session: session, host: host, loadHost: loadHost)
    }

    var state: AnnotateModeState { get throws { try #require(session.annotateMode) } }

    /// One ⌘S with a fresh mark, ended with `result` as the host reports it.
    func save(_ result: AnnotateSaveResult) {
        session.addAnnotationMark(AnnotationMark(rect: CGRect(x: 4, y: 4, width: 10, height: 10)))
        #expect(session.saveAnnotatedCopy())
        session.annotateSaveFinished(result)
    }

    /// Leaves (discarding) and enters again on the same image.
    func reenter() {
        if session.requestLeaveAnnotateMode(.escape) == .ask { session.resolveAnnotatePrompt(.discard) }
        session.enterAnnotateMode()
    }
}

private let errors: [AnnotatedCopyError] = [.permissionDenied, .diskFull, .folderMissing, .sourceMissing, .sourceIsTarget,
                                            .encodeFailed, .nameExhausted, .accessLost, .writeFailed]
private let results: [AnnotateSaveResult] = [.saved(URL(fileURLWithPath: "/photos/Trip/a-annotated.png")), .panelCancelled]
    + errors.map { .failed($0) }

private func isPanel(_ destination: AnnotatedCopyDestination) -> Bool {
    if case .savePanel = destination { return true }
    return false
}

@MainActor @Suite struct AnnotateSaveTitleRuleTests {
    /// R1: the truth table, with the file present and absent; the state is not changed by asking.
    @Test(.timeLimit(.minutes(2))) func annotateSaveTitleRuleTruthTable() async throws {
        let table: [(AnnotatedCopyAccess?, Bool, Bool)] = [(.accessRoot, false, false), (.accessRoot, true, true),
            (.fileGrant, false, true), (.fileGrant, true, true), (nil, false, false), (nil, true, false)]
        for (access, refused, expected) in table {
            let s = await TitleRuleSession.annotating()
            if refused { s.save(.failed(.permissionDenied)) }
            let state = try s.state
            #expect(state.directRefused == refused)
            #expect(state.saveOpensPanel(access: access) == expected, "\(String(describing: access)) refused=\(refused)")
            let unchanged = try s.state == state
            #expect(unchanged, "asking changes nothing")
            // The same answer without a file.
            var noFile = AnnotateModeState(itemID: nil, fileURL: nil)
            noFile.directRefused = refused
            #expect(noFile.saveOpensPanel(access: access) == expected, "no file: \(String(describing: access)) \(refused)")
        }
    }

    /// R2 (law a): over the whole finite domain the title's answer is the save's own destination being the panel.
    @Test(.timeLimit(.minutes(2))) func annotateSaveTitleRuleAgreesWithTheSaveDestination() {
        let files: [URL?] = [URL(fileURLWithPath: "/photos/Trip/a.png"), nil]
        let marks: [[AnnotationMark]] = [[], [AnnotationMark(rect: CGRect(x: 1, y: 1, width: 5, height: 5))]]
        let places: [(URL, String)] = [(URL(fileURLWithPath: "/tmp/x"), "a-annotated.png"), (URL(fileURLWithPath: "/"), "")]
        var points = 0
        for access in [AnnotatedCopyAccess.accessRoot, .fileGrant] {
            for refused in [false, true] {
                for file in files {
                    for mark in marks {
                        for (folder, name) in places {
                            var state = AnnotateModeState(itemID: nil, fileURL: file)
                            state.directRefused = refused
                            let request = AnnotateSaveRequest(fileURL: file, marks: mark, directRefused: refused)
                            let save = isPanel(request.destination(folder: folder, name: name, access: access))
                            #expect(state.saveOpensPanel(access: access) == save,
                                    "\(access) refused=\(refused) file=\(String(describing: file)) marks=\(mark.count)")
                            points += 1
                        }
                    }
                }
            }
        }
        #expect(points == 32)
    }

    /// R3 (law b): over every save-result sequence of length 1–3, only a permission refusal turns the panel answer on,
    /// and it stays on for the session; entering again starts clean.
    @Test(.timeLimit(.minutes(3))) func annotateSaveTitleRuleOnlyARefusalFlipsAndItSticks() async throws {
        var sequences: [[AnnotateSaveResult]] = results.map { [$0] }
        sequences += results.flatMap { a in results.map { [a, $0] } }
        sequences += results.flatMap { a in results.flatMap { b in results.map { [a, b, $0] } } }
        #expect(results.count == 11 && sequences.count == 11 + 121 + 1331)
        let s = await TitleRuleSession.annotating()
        for sequence in sequences {
            s.reenter()
            #expect(try s.state.saveOpensPanel(access: .accessRoot) == false, "a new session starts clean")
            var refusedSoFar = false
            for (step, result) in sequence.enumerated() {
                s.save(result)
                if result == .failed(.permissionDenied) { refusedSoFar = true }
                let state = try s.state
                #expect(state.saveOpensPanel(access: .accessRoot) == refusedSoFar, "\(sequence) step \(step)")
                #expect(state.directRefused == refusedSoFar, "\(sequence) step \(step)")
                let grantOpens = state.saveOpensPanel(access: .fileGrant)
                #expect(grantOpens, "\(sequence) step \(step): a file grant always opens the panel")
            }
        }
    }
}
