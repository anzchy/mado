import Foundation
import Testing
import MadoCore
@testable import MadoApplication

// #1239 fix2 (OPEN-05; audit r2 F2, delegator F3): automatic work keeps a single-file probe the user started.
// F2: a folder entry made inside `presentAutomatically` (access recovery's readable-root fallback) records its restore
// point without retiring the probe; the user's own folder entry still retires it.
// F3: a load that ends as cancelled without the user (the loader's cancelled-failure callback) cleans up without
// retiring the probe; only the user's Cancel (`cancelImageOpening`) retires it.
// The host is InputFileSetHost: its imageLoadFailed is the window's, `dismissCancelledImageFailure`.

private let fix2A = URL(fileURLWithPath: "/photos/fix2-a.png")
private let fix2B = URL(fileURLWithPath: "/photos/fix2-b.png")
private let fix2Pending = URL(fileURLWithPath: "/photos/fix2-pending.png")

/// Starts a single-file open of fix2-pending.png whose probe is held at its root check; returns once it is held.
@MainActor private func holdFix2Pending(_ host: InputFileSetHost, _ intent: AccessIntent,
                                        _ gate: InputGate) async -> Task<Void, Never> {
    let operation = intent.begin()
    let admission = ViewerInputAdmission(access: host.leases, pipeline: host.pipeline, maximumPixelSize: 64) { _ in
        await gate.pause()
        return nil
    }
    let task = Task { await host.session.openInput([fix2Pending], operation: operation, admission: admission, host: host) }
    await gate.waitForEntry()
    return task
}

/// Lets the probe go on and waits for whatever it opened to settle.
@MainActor private func releaseFix2Pending(_ host: InputFileSetHost, _ gate: InputGate, _ task: Task<Void, Never>) async {
    await gate.resume(); await task.value
    await host.session.imageLoader.loadTask?.value
}

/// F2: an automatic folder entry (inside `presentAutomatically`, as access recovery's readable-root fallback opens its
/// folder) ends the File Preview Set as before but keeps the user's pending open; outside the scope it retires it.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix2AutomaticFolderEntryKeepsPendingProbe() async {
    for automatic in [true, false] {
        let host = InputFileSetHost(), intent = AccessIntent(), gate = InputGate()
        await host.input([fix2A, fix2B], intent: intent)
        #expect(host.session.filePreviewSet?.members == [fix2A, fix2B], "automatic \(automatic): a set is open")
        let pending = await holdFix2Pending(host, intent, gate)
        if automatic {
            host.session.presentAutomatically { host.session.beginFolderEntry(shownImage: fix2A, hasCompleteGrid: false) }
        } else {
            host.session.beginFolderEntry(shownImage: fix2A, hasCompleteGrid: false)
        }
        #expect(host.session.filePreviewSet == nil, "automatic \(automatic): the folder entry owns navigation")
        let opens = host.opens.map(\.0)
        await releaseFix2Pending(host, gate, pending)
        if automatic {
            #expect(host.opens.map(\.0) == opens + [fix2Pending], "the user's open lands after the automatic entry")
            #expect(host.session.imageLoader.presented?.fileURL == fix2Pending, "pending.png shows")
        } else {
            #expect(host.opens.map(\.0) == opens, "the user's own folder entry retires the late probe")
            #expect(host.session.imageLoader.presented?.fileURL == fix2A, "a.png stays")
        }
        #expect(host.notices.isEmpty, "automatic \(automatic): no notice")
        await host.finish()
    }
}

/// F3: a load that ends as cancelled without the user. The loader reports the cancellation through the host's
/// imageLoadFailed, which dismisses it (`dismissCancelledImageFailure`: the image is closed, no failure shown); the
/// user's pending open still lands. The user's Cancel of the same opening retires it.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix2CancelledLoadKeepsPendingProbe() async {
    for userCancel in [false, true] {
        let host = InputFileSetHost(), intent = AccessIntent(), gate = InputGate()
        let pending = await holdFix2Pending(host, intent, gate)
        if userCancel {
            host.open(fix2A, accessRequest: .fileGrant(fix2A), fromFolderScan: true)
            host.session.cancelImageOpening()
        } else {
            host.session.openImage(fix2A, maximumPixelSize: 64) { throw CancellationError() }
        }
        await host.session.imageLoader.loadTask?.value
        #expect(host.session.imageStatus == .empty, "userCancel \(userCancel): the cancelled opening is cleaned up")
        #expect(host.session.imageLoader.fileURL == nil, "userCancel \(userCancel): no image is left")
        let opens = host.opens.map(\.0)
        await releaseFix2Pending(host, gate, pending)
        if userCancel {
            #expect(host.opens.map(\.0) == opens, "the user's Cancel retires the late probe")
            #expect(host.session.imageLoader.fileURL == nil, "nothing opens after the user's Cancel")
        } else {
            #expect(host.opens.map(\.0) == opens + [fix2Pending], "the user's open lands after the cancelled load")
            #expect(host.session.imageLoader.presented?.fileURL == fix2Pending, "pending.png shows")
        }
        #expect(host.notices.isEmpty, "userCancel \(userCancel): no notice")
        await host.finish()
    }
}

/// F1's fence returns the choice's token, which a menu Quick Look checks when it resumes: a newer user choice makes it
/// stale; automatic work does not.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1239Fix2ChoiceTokenFollowsNewestChoice() {
    let session = ViewerSession()
    #expect(!session.isPresentingAutomatically)
    session.presentAutomatically { #expect(session.isPresentingAutomatically, "inside the scope") }
    #expect(!session.isPresentingAutomatically, "after the scope")
    let choice = session.supersedePendingInput()
    #expect(choice.isCurrent, "a choice is current until a newer one")
    session.presentAutomatically { session.supersedePendingInput() }
    #expect(choice.isCurrent, "automatic work does not make it stale")
    session.supersedePendingInput()
    #expect(!choice.isCurrent, "a newer choice makes it stale")
}
