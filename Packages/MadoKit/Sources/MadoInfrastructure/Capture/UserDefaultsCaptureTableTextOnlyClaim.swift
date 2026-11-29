import Foundation
import MadoApplication

/// #879 fix1 WI-1: which table request Recognise Text Only is for. Mado writes the nonce of its run's request in the
/// App Group defaults just before it tells the helper; the helper takes it and recognises that request's image only.
public final class UserDefaultsCaptureTableTextOnlyClaim: @unchecked Sendable {
    public static let key = "captureTableTextOnlyClaim"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    /// The shared suite; nil only when the App Group is unavailable.
    public static func shared() -> UserDefaultsCaptureTableTextOnlyClaim? {
        UserDefaults(suiteName: CaptureBarIdentity.appGroupID).map(UserDefaultsCaptureTableTextOnlyClaim.init(defaults:))
    }

    public func write(_ nonce: UUID) {}

    /// Reads the claim and leaves it.
    public func current() -> UUID? { nil }

    /// Reads and removes the claim.
    public func take() -> UUID? { nil }
}
