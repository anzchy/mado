import AppKit
import Foundation
import os
import MadoApplication
import MadoInfrastructure

/// The app a table request names, on the helper's side (#977 fix1). It follows every activation, as Mado's own note
/// does (#973 fix2): a click on the bar's or the thumbnail's non-activating panel can bring the helper to the front
/// (a3-thumb-warp-click-2.fw.log), so the app in front when a Capture starts is not always the app the user was in.
/// With the helper, a non-regular app or no app in front, a Capture names the last regular app that became active,
/// never what an earlier Capture noted.
@MainActor final class CaptureFrontAppNote {
    /// An app in front, as the note reads it.
    struct Front: Equatable {
        let bundleID: String?
        let processID: Int32
        let isHelper: Bool
        let isRegular: Bool
    }

    /// The last regular app other than the helper that became active (or was in front at a Capture's start).
    private var userApp: CaptureTableRequest.FrontApp?
    /// The app the current Capture's table request names.
    private(set) var atCapture: CaptureTableRequest.FrontApp?

    private static func noting(_ front: Front?, previous: CaptureTableRequest.FrontApp?)
        -> CaptureTableRequest.FrontApp? {
        guard let front else { return previous }
        return CaptureTableSender.noting(bundleID: front.bundleID, processID: front.processID,
                                         isHelper: front.isHelper, isRegular: front.isRegular, previous: previous)
    }

    /// An app became active.
    func activated(_ front: Front?) {
        userApp = Self.noting(front, previous: userApp)
    }

    /// A Capture, selection or table request starts with `front` in front.
    func captureStarted(front: Front?) {
        userApp = Self.noting(front, previous: userApp)
        atCapture = userApp
    }

    /// An image goes to Mado with `front` in front; `capturedFrom` is the app a thumbnail's Capture started in. A
    /// regular app other than the helper in front at the click wins; otherwise the Capture's app, then the current
    /// Capture's note.
    func tableSent(front: Front?, capturedFrom: CaptureTableRequest.FrontApp?) {
        atCapture = Self.noting(front, previous: capturedFrom ?? atCapture)
    }
}

/// Freeze the clipboard at the user action, before a selected region's asynchronous read or table handoff.
@MainActor struct CaptureTableEntry {
    let clipboardCount: Int
    init(changeCount: () -> Int) { clipboardCount = changeCount() }
    func send(_ png: Data, visibleFrame: NSRect, via sender: CaptureTableSender) async -> CaptureTableSender.Failure? {
        await sender.sendImage(png, visibleFrame: visibleFrame, clipboardCount: clipboardCount)
    }
}

/// The helper's side of 截图并识别表格's hand-off (#878 fix1 WI-2). The request goes into the App Group, a running
/// Mado is told, and Mado is woken (launched when it is not running). A captured region never stays behind: a request
/// that could not be written tells nobody, one Mado cannot be reached for is discarded at once, and one Mado never
/// takes is discarded when its minute is up. The store's file work runs off the main actor.
@MainActor final class CaptureTableSender {
    /// Why a request did not reach Mado; the status line says so.
    enum Failure: Equatable { case noContainer, notWritten, madoUnreachable }

    let store: (any CaptureTableHandoffPort)?
    var now: () -> Date = Date.init
    /// Tells a running Mado (the Darwin notification).
    var post: () -> Void = {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(CaptureBarIdentity.tableRequestNotification as CFString), nil, nil, true)
    }
    /// Gets Mado to take the request: launched when it is not running.
    var wake: (CaptureTableRequest.Kind) async throws -> Void
    /// One public line per failed request (#878 fix1 WI-5): kind and reason only.
    var log: (String) -> Void = { CaptureTableSender.logger.notice("\($0, privacy: .public)") }
    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")
    /// The app the user was in when the capture started (#973 fix2 r1); each request names it.
    var frontApp: @MainActor () -> CaptureTableRequest.FrontApp? = { nil }

    /// The app to name, given the app in front now (#973 fix2 r1): the helper itself (in front for the selection)
    /// and an app that is not a regular app keep the one noted before; nil in front keeps it too.
    static func noting(bundleID: String?, processID: Int32, isHelper: Bool, isRegular: Bool,
                       previous: CaptureTableRequest.FrontApp?) -> CaptureTableRequest.FrontApp? {
        guard !isHelper, isRegular, let bundleID else { return previous }
        return CaptureTableRequest.FrontApp(bundleID: bundleID, processID: processID)
    }

    /// Runs `body` on the main actor after `delay` seconds.
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, body in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { body() } }
    }

    init(store: (any CaptureTableHandoffPort)?, wake: @escaping (CaptureTableRequest.Kind) async throws -> Void) {
        self.store = store
        self.wake = wake
    }

    typealias HeldImage = (nonce: UUID, png: Data, visibleFrame: NSRect, clipboardCount: Int)
    /// The image last sent for a table, with its request's nonce, for Recognise Text Only (#879 fix1 WI-1).
    var heldImage: HeldImage? { held.last }
    /// Every accepted Mado run's image plus the newest sent image, each tied to its request nonce (#962).
    private var held: [HeldImage] = []
    /// A stuck Darwin delivery cannot make helper memory grow without limit. The oldest image expires when a
    /// seventeenth image is held; didRelease also removes its claim and exact notification observer.
    static let maximumHeldImages = 16
    /// The request Mado's capture run is on (legacy test seam); nil when there is none.
    var currentRun: () -> UUID? = { nil }
    /// All accepted Mado runs may coexist when two copies share this helper (#962).
    var isCurrentRun: ((UUID) -> Bool)?
    /// Register the nonce-specific Darwin signal before writing the request; unregister when its image leaves.
    var didHold: (UUID) -> Void = { _ in }
    var didRelease: (UUID) -> Void = { _ in }

    /// Sends an image request and holds the image, tied to that request, for Recognise Text Only on its result. The
    /// images of accepted Mado runs stay when a later one is sent (a busy Mado can drop the later one); any other
    /// earlier image goes. An image whose send fails goes at once (#879 fix1 WI-3, #962).
    func sendImage(_ png: Data, visibleFrame: NSRect, clipboardCount: Int) async -> Failure? {
        let nonce = UUID()
        let run = currentRun()
        let retained = held.filter { isCurrentRun?($0.nonce) ?? ($0.nonce == run) }
        let retainedNonces = Set(retained.map { $0.nonce })
        for image in held {
            guard !retainedNonces.contains(image.nonce) else { continue }
            didRelease(image.nonce)
        }
        held = retained + [(nonce, png, visibleFrame, clipboardCount)]
        didHold(nonce)
        while held.count > Self.maximumHeldImages {
            let expired = held.removeFirst()
            didRelease(expired.nonce)
        }
        let failure = await send(.image, image: png, nonce: nonce)
        if failure != nil {
            held.removeAll { $0.nonce == nonce }
            didRelease(nonce)
        }
        return failure
    }

    /// The held image of the request `claim` names, released: the text panel keeps its own copy from here (#879
    /// fix1 WI-3). Nil, never another request's image, for any other claim.
    func takeForTextOnly(claim: UUID?) -> (png: Data, visibleFrame: NSRect, clipboardCount: Int)? {
        guard let claim, let index = held.firstIndex(where: { $0.nonce == claim }) else { return nil }
        let image = held.remove(at: index)
        didRelease(image.nonce)
        return (image.png, image.visibleFrame, image.clipboardCount)
    }

    /// Darwin's notification name identifies one held request; its defaults record must also show that the owning
    /// Mado explicitly chose Text Only. A global, missing or stale claim cannot select the newest held image.
    func takeForTextOnly(notification: String, claims: UserDefaultsCaptureTableTextOnlyClaim?)
        -> (png: Data, visibleFrame: NSRect, clipboardCount: Int)? {
        guard let nonce = UserDefaultsCaptureTableTextOnlyClaim.nonce(from: notification),
              held.contains(where: { $0.nonce == nonce }), claims?.takeRequested(nonce) == true else { return nil }
        return takeForTextOnly(claim: nonce)
    }

    /// The helper's OCR invocation boundary. Wrong, missing and duplicate notifications never invoke `recognise`.
    func performTextOnly(notification: String, claims: UserDefaultsCaptureTableTextOnlyClaim?,
                         recognise: ((png: Data, visibleFrame: NSRect, clipboardCount: Int)) -> Void) {
        guard let region = takeForTextOnly(notification: notification, claims: claims) else { return }
        recognise(region)
    }

    /// Sends one request; nil when Mado was told and woken.
    func send(_ kind: CaptureTableRequest.Kind, image: Data?, nonce: UUID = UUID()) async -> Failure? {
        let failure = await deliver(kind, image: image, nonce: nonce)
        if let failure { log("capture table send outcome=failed kind=\(kind.rawValue) reason=\(failure)") }
        return failure
    }

    private func deliver(_ kind: CaptureTableRequest.Kind, image: Data?, nonce: UUID) async -> Failure? {
        guard let store else { return .noContainer }
        let request = CaptureTableRequest(kind: kind, createdAt: now(), nonce: nonce, frontApp: frontApp())
        let written = await Task.detached { store.write(request, image: image) }.value
        guard written else { return .notWritten }
        post()
        after(CaptureTableHandoff.freshness) { Task.detached { store.discard(nonce: request.nonce) } }
        do {
            try await wake(kind)
        } catch {
            await Task.detached { store.discard(nonce: request.nonce) }.value
            return .madoUnreachable
        }
        return nil
    }

    /// Empties a request left stale (Mado gone before it took it), at the helper's launch.
    func sweepStale() async {
        guard let store else { return }
        let now = now()
        await Task.detached { store.sweep(now: now) }.value
    }
}
