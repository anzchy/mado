import AppKit
import MadoApplication

/// What an active app is to the capture host's give-back (#973 fix2).
enum FrontAppRole: Equatable {
    case mado
    /// The capture helper ("Mado Capture Bar"): a separate process that is briefly in front while a region is selected.
    case captureHelper
    case other

    static func of(bundleIdentifier: String?, isCurrent: Bool) -> FrontAppRole {
        .other  // stub #973 fix2
    }
}

/// Which app the capture host gives the front back to (#973 fix2).
@MainActor final class FrontAppNote<App: AnyObject> {
    let role: (App) -> FrontAppRole

    init(role: @escaping (App) -> FrontAppRole) {
        self.role = role
    }

    /// An app became active.
    func activated(_ app: App) {
        // stub #973 fix2
    }

    /// The app to give the front back to, noted as the capture host comes up; nil when the user was in Mado.
    func noteAtHostUp(frontmost: App?) -> App? {
        nil  // stub #973 fix2
    }

    /// Whether an app that became active while the host is up replaces the note.
    func replacesNote(_ app: App) -> Bool {
        false  // stub #973 fix2
    }
}

extension ViewerRecogniseTableAdapter {
    /// `rememberFrontmostApp` over a note (#973 fix2).
    static func remembering<App>(_ note: FrontAppNote<App>, frontmost: @escaping @MainActor () -> App?,
                                 give: @escaping @MainActor (App) -> @MainActor () -> Void)
        -> @MainActor () -> (@MainActor () -> Void)? {
        { nil }  // stub #973 fix2
    }

    /// `watchFrontmostApps` over a note (#973 fix2): `subscribe` reports every app that becomes active and returns
    /// how to stop.
    static func watching<App>(_ note: FrontAppNote<App>,
                              subscribe: @escaping @MainActor (@escaping @MainActor (App) -> Void)
                                  -> @MainActor () -> Void,
                              give: @escaping @MainActor (App) -> @MainActor () -> Void)
        -> @MainActor (@escaping @MainActor (@escaping @MainActor () -> Void) -> Void) -> @MainActor () -> Void {
        { _ in {} }  // stub #973 fix2
    }
}
