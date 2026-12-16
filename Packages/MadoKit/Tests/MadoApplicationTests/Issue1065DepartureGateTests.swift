import Foundation
import Testing
import MadoCore
import MadoApplication

@MainActor private final class Issue1065GateHost: ViewerSessionHost {
    var hasImage = true
    var opened: [ItemID] = []
    var returned = 0
    func performCanvas(_ command: CommandID, from entry: CommandEntry) {}
    func requestOpen() {}
    func applyFocus(_ focus: FocusContext) {}
    func showInspector(_ visible: Bool) {}
    func presentGridItem(_ id: ItemID) { opened.append(id) }
    func returnToGrid() { returned += 1 }
}

/// #1065 (P5-07, EDIT-06): ←/→ and 返回网格 ask the departure gate first; a held command changes nothing, and the gate's
/// retry runs the same command once the edits were saved or discarded.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1065GateHoldsNextAndReturnThenRetries() {
    let a = ItemID.ephemeral(UUID()), b = ItemID.ephemeral(UUID()), c = ItemID.ephemeral(UUID())
    let host = Issue1065GateHost(), session = ViewerSession(host: host)
    let router = CommandRouter(implementedCommands: Set(CommandID.allCases))
    session.beginBrowsing(items: [a, b, c], sourceVersion: .init(1), scrollAnchor: a)
    session.select(b)
    #expect(router.route(.preview, from: .key, to: session))
    #expect(host.opened == [b])
    var allow = false
    var retries: [@MainActor () -> Void] = []
    session.departureGate = { retry in
        if !allow { retries.append(retry) }
        return allow
    }

    #expect(router.route(.next, from: .key, to: session))
    #expect(host.opened == [b], "held: no move")
    #expect(session.previewSet?.currentItemID == b)
    guard retries.count == 1 else { Issue.record("one held retry, got \(retries.count)"); return }
    allow = true
    retries.removeFirst()()
    #expect(host.opened == [b, c], "the retry runs the same →")

    allow = false
    session.returnToSource()
    #expect(host.returned == 0, "held: still viewing")
    guard retries.count == 1 else { Issue.record("one held retry, got \(retries.count)"); return }
    allow = true
    retries.removeFirst()()
    #expect(host.returned == 1, "the retry returns to the grid")
}
