import Foundation
import Testing
import MadoCore
import MadoApplication

@MainActor private final class Issue1065Fix1GateHost: ViewerSessionHost {
    var hasImage = true
    var opened: [ItemID] = []
    var focused: [FocusContext] = []
    var returned = 0
    func performCanvas(_ command: CommandID, from entry: CommandEntry) {}
    func requestOpen() {}
    func applyFocus(_ focus: FocusContext) { focused.append(focus) }
    func showInspector(_ visible: Bool) {}
    func presentGridItem(_ id: ItemID) { opened.append(id) }
    func returnToGrid() { returned += 1 }
}

/// A grid preview of `count` items showing item `start`, with a gate that counts its questions and holds.
@MainActor private func issue1065Preview(_ count: Int, at start: Int, loop: Bool = false)
    -> (ViewerSession, Issue1065Fix1GateHost, [ItemID], () -> Int) {
    let items = (0..<count).map { _ in ItemID.ephemeral(UUID()) }
    let store = InMemoryDisplayPreferencesStore()
    var preferences = store.value
    preferences.loopThroughImages = loop
    store.value = preferences
    let host = Issue1065Fix1GateHost(), session = ViewerSession(preferencesStore: store, host: host)
    session.beginBrowsing(items: items, sourceVersion: .init(1), scrollAnchor: items[0])
    session.select(items[start])
    _ = CommandRouter(implementedCommands: Set(CommandID.allCases)).route(.preview, from: .key, to: session)
    var asked = 0
    // The session holds its host weakly; the gate keeps this one alive for the session's lifetime.
    session.departureGate = { [host] _ in
        _ = host
        asked += 1
        return false
    }
    return (session, host, items, { asked })
}

/// #1065 fix round 1, finding 4 (P5-07, EDIT-06): ←/→ in a grid preview asks only when the move would show another
/// image; at the first or last item without looping (or in a one-image folder) nothing is asked and nothing is lost.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1065FixPreviewEdgesNeverAsk() {
    let router = CommandRouter(implementedCommands: Set(CommandID.allCases))
    let (last, _, _, askedAtLast) = issue1065Preview(3, at: 2)
    #expect(!last.isEnabled(.next))
    _ = router.route(.next, from: .key, to: last)
    #expect(askedAtLast() == 0, "→ at the last item")
    let (first, _, _, askedAtFirst) = issue1065Preview(3, at: 0)
    #expect(!first.isEnabled(.previous))
    _ = router.route(.previous, from: .key, to: first)
    #expect(askedAtFirst() == 0, "← at the first item")
    let (single, _, _, askedSingle) = issue1065Preview(1, at: 0, loop: true)
    #expect(!single.isEnabled(.next) && !single.isEnabled(.previous))
    _ = router.route(.next, from: .button, to: single)
    _ = router.route(.previous, from: .key, to: single)
    #expect(askedSingle() == 0, "a one-image folder, even with looping")
}

/// A real move still asks, including the wrap at the end when looping is on.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1065FixPreviewRealMovesAsk() {
    let router = CommandRouter(implementedCommands: Set(CommandID.allCases))
    let (middle, middleHost, items, askedMiddle) = issue1065Preview(3, at: 1)
    #expect(middle.isEnabled(.next))
    #expect(router.route(.next, from: .key, to: middle))
    #expect(askedMiddle() == 1 && middleHost.opened == [items[1]], "held, not moved")
    let (wrap, _, _, askedWrap) = issue1065Preview(3, at: 2, loop: true)
    #expect(wrap.isEnabled(.next))
    #expect(router.route(.next, from: .key, to: wrap))
    #expect(askedWrap() == 1)
}

/// #1065 fix round 1, finding 8: 返回网格 asks before it moves focus, so 取消 leaves focus where it was.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1065FixReturnToGridAsksBeforeFocusMoves() throws {
    let (session, host, _, asked) = issue1065Preview(3, at: 1)
    session.setInspectorVisible(true)
    session.updateFocus(.textInput)
    host.focused = []
    session.perform(intent: .returnToGrid)
    #expect(asked() == 1)
    #expect(session.inspectorFocus.focus == .textInput, "held: focus stays in the Inspector")
    #expect(host.focused.isEmpty)
    #expect(host.returned == 0)
    // The answer arrives later: the retry the gate was handed now returns, moving focus to the canvas first.
    var retry: (@MainActor () -> Void)?
    var allow = false
    session.departureGate = { [host] again in
        _ = host
        if allow { return true }
        retry = again
        return false
    }
    session.perform(intent: .returnToGrid)
    allow = true
    let answered = try #require(retry)
    answered()
    #expect(host.returned == 1)
    #expect(host.focused == [.canvas])
}
