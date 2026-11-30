import AppKit
import MadoApplication

/// What an active app is to the capture host's give-back (#973 fix2).
enum FrontAppRole: Equatable {
    case mado
    /// The capture helper ("Mado Capture Bar"): a separate process that is briefly in front while a region is selected.
    case captureHelper
    case other

    static func of(bundleIdentifier: String?, isCurrent: Bool) -> FrontAppRole {
        if isCurrent { return .mado }
        return bundleIdentifier == CaptureBarIdentity.bundleID ? .captureHelper : .other
    }
}

/// Which app the capture host gives the front back to (#973 fix2). The capture helper is in front while a region is
/// selected, and a table request can reach Mado before the helper gives the front up; the helper must then not be
/// the noted app (a windowless agent app does not take the front, so Mado stayed in front). The note follows every
/// activation from Mado's launch on, so the app the user left for the helper is known when the host comes up.
@MainActor final class FrontAppNote<App: AnyObject> {
    let role: (App) -> FrontAppRole
    /// The last app that became active other than the helper; nil when that was Mado or none was seen.
    private var beforeHelper: App?

    init(role: @escaping (App) -> FrontAppRole) {
        self.role = role
    }

    /// An app became active.
    func activated(_ app: App) {
        switch role(app) {
        case .captureHelper: break
        case .mado: beforeHelper = nil
        case .other: beforeHelper = app
        }
    }

    /// The app to give the front back to, noted as the capture host comes up; nil when the user was in Mado.
    func noteAtHostUp(frontmost: App?) -> App? {
        guard let frontmost else { return nil }
        switch role(frontmost) {
        case .mado: return nil
        case .captureHelper: return beforeHelper
        case .other: return frontmost
        }
    }

    /// Whether an app that became active while the host is up replaces the note.
    func replacesNote(_ app: App) -> Bool {
        role(app) == .other
    }
}

/// Mado's own front-app note, following NSWorkspace from launch (#973 fix2).
@MainActor enum FrontApps {
    static let note = FrontAppNote<NSRunningApplication> { app in
        FrontAppRole.of(bundleIdentifier: app.bundleIdentifier, isCurrent: app == NSRunningApplication.current)
    }
    private static var started = false

    /// Starts following activations; called at launch. The app in front then is the first one noted. A Mado
    /// launched by a table hand-off starts with the helper in front, so it knows no app before it.
    static func start() {
        guard !started else { return }
        started = true
        if let front = NSWorkspace.shared.frontmostApplication { note.activated(front) }
        _ = workspaceActivations { note.activated($0) }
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
    /// `rememberFrontmostApp` over a note (#973 fix2).
    static func remembering<App>(_ note: FrontAppNote<App>, frontmost: @escaping @MainActor () -> App?,
                                 give: @escaping @MainActor (App) -> @MainActor () -> Void)
        -> @MainActor () -> (@MainActor () -> Void)? {
        { note.noteAtHostUp(frontmost: frontmost()).map(give) }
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
