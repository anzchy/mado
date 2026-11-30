import AppKit
import Foundation
import Testing
import MadoApplication

// #973 fix2 r1 (opus H1). Device a1-w-warp-space (cloud off, so no region selection and the helper never in front):
// the cloud-off dialog was up with Warp active (the host's cooperative NSApp.activate() declined), Space chose
// Cancel, the give-back to Warp was a no-op (Warp was in front), and Mado became frontmost at about the keypress
// and stayed. Something activated Mado after the give-back: most likely the host's deferred activation request, or
// AppKit making the viewer key after the host went. The host now asks for Mado's activation only when no other app
// is in front (its non-activating key panel takes Space and Esc without it, as the dialog shot shows), and if Mado
// still becomes active within a short window after a give-back, the front is given back once more.

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1MadoActivatedJustAfterTheGiveBackGivesTheFrontBackAgain() async throws {
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    // The host's activation request is honoured late: after the dialog is answered.
    var lateActivation: (@MainActor () -> Void)?
    rig.adapter.showHost = { [unowned rig] _ in
        rig.hostEvents.append("show")
        lateActivation = { [unowned rig] in rig.madoActivated?() }
    }
    try await rig.send(.setup)
    rig.answerGuide?(false) // Space on Cancel
    try await rig.settle()
    #expect(rig.hostEvents == ["remember", "show", "return"])
    let watched = rig.madoActivated != nil
    #expect(watched, "Mado's own activation is watched after a give-back")
    let activateLate = try #require(lateActivation)
    activateLate()
    #expect(rig.hostEvents == ["remember", "show", "return", "return"], "the front goes back again")
    #expect(rig.isWatchingMado == false, "once")
    #expect(rig.frontLog.contains("capture host down path=noResult noted=true"))
    #expect(rig.frontLog.contains("capture host give-back again reason=madoActivated"))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1MadoActivatedAfterTheWindowIsTheUsersOwn() async throws {
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    try await rig.send(.setup)
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(ViewerRecogniseTableAdapter.giveBackAgainWindow > 0 && ViewerRecogniseTableAdapter.giveBackAgainWindow <= 1)
    #expect(rig.timers.map(\.delay) == [ViewerRecogniseTableAdapter.giveBackAgainWindow])
    rig.timers.forEach { $0.body() }
    #expect(rig.isWatchingMado == false, "after the window, a click into Mado stays in Mado")
    #expect(rig.hostEvents == ["remember", "show", "return"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1NothingIsWatchedWhenNothingIsGivenBack() async throws {
    // A result keeps Mado in front.
    let result = Rig878Run()
    defer { result.close() }
    try await result.send(.image, image: try png878())
    var shown = false
    if case .result = result.adapter.flow?.state { shown = true }
    #expect(shown, "a result")
    #expect(result.isWatchingMado == false)
    #expect(result.frontLog.contains("capture host down path=result noted=true"))

    // Open Settings keeps Mado in front.
    let settings = Rig878Run(enabled: false)
    defer { settings.close() }
    try await settings.send(.setup)
    settings.answerGuide?(true)
    #expect(settings.isWatchingMado == false)
    #expect(settings.frontLog.contains("capture host keep path=settings"))

    // The user was in Mado: nothing was noted.
    let fromMado = Rig878Run(enabled: false)
    defer { fromMado.close() }
    fromMado.adapter.rememberFrontmostApp = { _ in nil }
    try await fromMado.send(.setup)
    fromMado.answerGuide?(false)
    try await fromMado.settle()
    #expect(fromMado.isWatchingMado == false)
    #expect(fromMado.frontLog.contains("capture host down path=noResult noted=false"))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1ANewHostEndsTheEarlierWatch() async throws {
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    try await rig.send(.setup)
    rig.answerGuide?(false)
    try await rig.settle()
    let earlier = try #require(rig.madoActivated)
    try await rig.send(.setup) // ⌃⌥5 again at once: the host comes up again
    #expect(rig.isWatchingMado == false, "the new host's note is its own")
    earlier()
    #expect(rig.hostEvents == ["remember", "show", "return", "remember", "show"])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973R1TheHostAsksForMadosActivationOnlyWithNoOtherAppInFront() {
    #expect(!ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: FrontAppRole.other))
    #expect(!ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: FrontAppRole.captureHelper))
    #expect(!ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: FrontAppRole.background))
    #expect(ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: FrontAppRole.mado))
    #expect(ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: nil))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973R1HostUpIsLoggedByRoleOnly() {
    // opus L2: the next device run reads the noted role from the log, not from a 20 ms poller.
    let note = FrontAppNote<App973> { app in
        switch app.name {
        case "Mado": .mado
        case "Mado Capture Bar": .captureHelper
        default: .other
        }
    }
    let (warp, helper) = (App973("Warp"), App973("Mado Capture Bar"))
    var lines: [String] = []
    var frontmost: App973? = helper
    let remember = ViewerRecogniseTableAdapter.remembering(note, frontmost: { frontmost },
        resolve: { $0.bundleID == "dev.warp.Warp-Stable" ? warp : nil }, give: { _ in {} },
        log: { lines.append($0) })
    _ = remember(CaptureTableRequest.FrontApp(bundleID: "dev.warp.Warp-Stable", processID: 4242))
    _ = remember(nil)
    frontmost = nil
    _ = remember(nil)
    #expect(lines == ["capture host up front=helper handOff=true noted=true",
                      "capture host up front=helper handOff=false noted=false",
                      "capture host up front=none handOff=false noted=false"])
    #expect(!lines.joined().contains("Warp") && !lines.joined().contains("4242"), "no app names or IDs")
    #expect([FrontAppRole.mado, .captureHelper, .background, .other].map(\.logName)
            == ["mado", "helper", "background", "other"])
}
