import Foundation
import MadoApplication

/// #879 fix1 WI-1: the request Mado's capture run is on. Mado writes its nonce in the App Group defaults when the
/// run starts on a request's image; the helper reads it to keep that image for the run's Recognise Text Only, and
/// recognises only that request's image. A request the busy run drops never becomes the claim.
public final class UserDefaultsCaptureTableTextOnlyClaim: @unchecked Sendable {
    public static let key = "captureTableTextOnlyClaim"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    /// The shared suite; nil only when the App Group is unavailable.
    public static func shared() -> UserDefaultsCaptureTableTextOnlyClaim? {
        UserDefaults(suiteName: CaptureBarIdentity.appGroupID).map(UserDefaultsCaptureTableTextOnlyClaim.init(defaults:))
    }

    public func write(_ nonce: UUID) {
        defaults.set(nonce.uuidString, forKey: Self.key)
        defaults.synchronize()
    }

    /// Reads the claim and leaves it.
    public func current() -> UUID? {
        defaults.synchronize()
        return defaults.string(forKey: Self.key).flatMap(UUID.init(uuidString:))
    }

    /// Reads and removes the claim; anything that is not a nonce is removed and ignored.
    public func take() -> UUID? {
        let nonce = current()
        defaults.removeObject(forKey: Self.key)
        defaults.synchronize()
        return nonce
    }
}
