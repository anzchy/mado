import AppKit
import os
import MadoApplication

/// What an active app is to the capture host's give-back (#973 fix2).
enum FrontAppRole: Equatable {
    case mado
    /// The capture helper ("Mado Capture Bar"): a separate process that is briefly in front while a region is selected.
    case captureHelper
    /// An app that is not a regular app (a menu-bar agent, Spotlight, a system prompt): never the noted app
    /// (#973 fix2 r1).
    case background
    case other

    /// The role as the capture log names it (#973 fix2 r1).
    var logName: String {
        switch self {
        case .mado: "mado"
        case .captureHelper: "helper"
        case .background: "background"
        case .other: "other"
        }
    }

    static func of(bundleIdentifier: String?, isCurrent: Bool, isRegular: Bool = true) -> FrontAppRole {
        if isCurrent { return .mado }
        if bundleIdentifier == CaptureBarIdentity.bundleID { return .captureHelper }
        return isRegular ? .other : .background
    }
}

/// Which app the capture host gives the front back to (#973 fix2). The capture helper is in front while a region is
/// selected, and a table request can reach Mado before the helper gives the front up; the helper must then not be
/// the noted app (b7: the give-back went to the helper and the previous app never came back). The note follows every
/// activation from Mado's launch on, so the app the user left for the helper is known when the host comes up; the
/// table request also names the app the capture started over, which a Mado launched by the hand-off has never seen
/// (fix2 r1). Apps that are not regular apps (the helper, system prompts, menu-bar agents) are never noted.
@MainActor final class FrontAppNote<App: AnyObject> {
    let role: @MainActor (App) -> FrontAppRole
    /// The last app that became active other than the helper; nil when that was Mado or none was seen.
    private var beforeHelper: App?

    init(role: @escaping @MainActor (App) -> FrontAppRole) {
        self.role = role
    }

    /// An app became active.
    func activated(_ app: App) {
        switch role(app) {
        case .captureHelper, .background: break
        case .mado: beforeHelper = nil
        case .other: beforeHelper = app
        }
    }

    /// The app to give the front back to, noted as the capture host comes up; nil when the user was in Mado.
    /// `handedOff` is the app the table request names (#973 fix2 r1).
    func noteAtHostUp(frontmost: App?, handedOff: App? = nil) -> App? {
        switch frontmost.map(role) {
        case .mado: return nil
        case .other: return frontmost
        case .captureHelper, .background, nil: break
        }
        // The helper (or nothing, or a prompt) is in front: the app the user was in when the capture started.
        switch handedOff.map(role) {
        case .other: return handedOff
        case .mado: return nil
        case .captureHelper, .background, nil: return beforeHelper
        }
    }

    /// Whether an app that became active while the host is up replaces the note.
    func replacesNote(_ app: App) -> Bool {
        role(app) == .other
    }
}

/// Mado's own front-app note, following NSWorkspace from launch (#973 fix2).
@MainActor enum FrontApps {
    /// What an app is to the note; tests replace it (#973 fix2 r1).
    static var role: @MainActor (NSRunningApplication) -> FrontAppRole = systemRole
    /// The app in front now; tests replace it (#973 fix2 r1).
    static var frontmost: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    /// How to give the front back to an app; tests replace it (#973 fix2 r1).
    static var give: @MainActor (NSRunningApplication) -> @MainActor () -> Void = ViewerRecogniseTableAdapter.giveFront
    static let note = FrontAppNote<NSRunningApplication> { FrontApps.role($0) }
    /// Only the most recently ended capture dialog may reclaim a late Mado activation.
    private static var pendingGiveBack: (id: UUID, cancel: @MainActor () -> Void)?

    static func replacePendingGiveBack(id: UUID, cancel: @escaping @MainActor () -> Void) {
        cancelPendingGiveBack()
        pendingGiveBack = (id, cancel)
    }

    static func cancelPendingGiveBack() {
        let old = pendingGiveBack
        pendingGiveBack = nil
        old?.cancel()
    }

    static func clearPendingGiveBack(id: UUID) {
        if pendingGiveBack?.id == id { pendingGiveBack = nil }
    }
    /// Whether launch started the note (#973 fix2 r1).
    private(set) static var started = false

    static func systemRole(_ app: NSRunningApplication) -> FrontAppRole {
        FrontAppRole.of(bundleIdentifier: app.bundleIdentifier, isCurrent: app == NSRunningApplication.current,
                        isRegular: app.activationPolicy == .regular)
    }

    /// The running app a table request names (#973 fix2 r1): its process, if that is still the same app; nil when
    /// it quit. Whether it is hidden or quit by the time of the give-back is judged then (`giveFront`).
    static func resolve(_ front: CaptureTableRequest.FrontApp) -> NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: front.processID),
              app.bundleIdentifier == front.bundleID, !app.isTerminated else { return nil }
        return app
    }

    /// Starts following activations; called at launch. The app in front then is the first one noted. A Mado
    /// launched by a table hand-off starts with the helper in front; the request names the app before it.
    static func start() {
        guard !started else { return }
        started = true
        if let front = NSWorkspace.shared.frontmostApplication { note.activated(front) }
        _ = workspaceActivations { note.activated($0) }
    }

    /// Reports each time Mado itself becomes active; returns how to stop (#973 fix2 r1).
    static func madoActivations(_ report: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let center = NotificationCenter.default
        let token = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                       queue: .main) { _ in
            MainActor.assumeIsolated { report() }
        }
        return { center.removeObserver(token) }
    }

    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")

    /// Writes one public line for the capture host (#973 fix2 r1): roles, paths and Booleans, never an app's name.
    static func logLine(_ line: String) {
        logger.notice("\(line, privacy: .public)")
    }

    /// Reports each app NSWorkspace activates; returns how to stop.
    static func workspaceActivations(_ report: @escaping @MainActor (NSRunningApplication) -> Void)
        -> @MainActor () -> Void {
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                       queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app { report(app) } }
        }
        return { center.removeObserver(token) }
    }
}

extension ViewerRecogniseTableAdapter {
    /// `rememberFrontmostApp` over a note (#973 fix2); `resolve` finds the app a table request names (fix2 r1).
    static func remembering<App>(_ note: FrontAppNote<App>, frontmost: @escaping @MainActor () -> App?,
                                 resolve: @escaping @MainActor (CaptureTableRequest.FrontApp) -> App?,
                                 give: @escaping @MainActor (App) -> @MainActor () -> Void,
                                 log: @escaping @MainActor (String) -> Void = FrontApps.logLine)
        -> @MainActor (CaptureTableRequest.FrontApp?) -> (@MainActor () -> Void)? {
        { front in
            let now = frontmost()
            let noted = note.noteAtHostUp(frontmost: now, handedOff: front.flatMap(resolve))
            log("capture host up front=\(now.map(note.role)?.logName ?? "none") handOff=\(front != nil) "
                + "noted=\(noted != nil)")
            return noted.map(give)
        }
    }

    /// `remembering` for a request that names no app.
    static func remembering<App>(_ note: FrontAppNote<App>, frontmost: @escaping @MainActor () -> App?,
                                 give: @escaping @MainActor (App) -> @MainActor () -> Void)
        -> @MainActor (CaptureTableRequest.FrontApp?) -> (@MainActor () -> Void)? {
        remembering(note, frontmost: frontmost, resolve: { _ in nil }, give: give)
    }

    /// `watchFrontmostApps` over a note (#973 fix2): `subscribe` reports every app that becomes active and returns
    /// how to stop.
    static func watching<App>(_ note: FrontAppNote<App>,
                              subscribe: @escaping @MainActor (@escaping @MainActor (App) -> Void)
                                  -> @MainActor () -> Void,
                              give: @escaping @MainActor (App) -> @MainActor () -> Void)
        -> @MainActor (@escaping @MainActor (@escaping @MainActor () -> Void) -> Void) -> @MainActor () -> Void {
        { report in
            subscribe { app in
                guard note.replacesNote(app) else { return }
                report(give(app))
            }
        }
    }
}
