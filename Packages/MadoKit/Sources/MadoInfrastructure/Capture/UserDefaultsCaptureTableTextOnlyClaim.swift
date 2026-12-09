import Foundation
import MadoApplication

/// A table result's optional on-device Text Only action. Each accepted request has its own record, owned by a
/// random token created for one Mado receiver lifetime. The helper reads by request nonce; a Mado can request the
/// action only for a record it owns. The old single shared key is deliberately never read (#962).
public final class UserDefaultsCaptureTableTextOnlyClaim: @unchecked Sendable {
    /// Legacy #879 key, retained only so old records are explicitly ignored.
    public static let key = "captureTableTextOnlyClaim"
    private static let prefix = "captureTableTextOnlyClaim.v2."
    private let defaults: UserDefaults
    public let ownerID: UUID
    private var latestNonce: UUID?

    public init(defaults: UserDefaults, ownerID: UUID = UUID()) {
        self.defaults = defaults
        self.ownerID = ownerID
    }

    /// A receiver holds this object for its lifetime. A helper may use another instance to read any request.
    public static func shared() -> UserDefaultsCaptureTableTextOnlyClaim? {
        UserDefaults(suiteName: CaptureBarIdentity.appGroupID).map { UserDefaultsCaptureTableTextOnlyClaim(defaults: $0) }
    }

    public static func key(for nonce: UUID) -> String { prefix + nonce.uuidString }

    /// Darwin notifications carry no userInfo. The helper subscribes to this exact name before sending the
    /// request, and the per-request defaults record supplies the owner and one-time action state.
    public static func notification(for nonce: UUID) -> String {
        CaptureBarIdentity.tableTextOnlyNotification + "." + nonce.uuidString
    }

    public static func nonce(from notification: String) -> UUID? {
        let prefix = CaptureBarIdentity.tableTextOnlyNotification + "."
        guard notification.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(notification.dropFirst(prefix.count)))
    }

    private enum State: String { case accepted, requested }

    private func record(for nonce: UUID) -> (owner: UUID, state: State)? {
        defaults.synchronize()
        guard let raw = defaults.string(forKey: Self.key(for: nonce)) else { return nil }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, let owner = UUID(uuidString: String(parts[0])),
              let state = State(rawValue: String(parts[1])) else { return nil }
        return (owner, state)
    }

    /// Accept one request for this receiver. An unrequested earlier run is superseded, but an action already
    /// requested by its owner remains available for the helper's exact-nonce delivery.
    public func write(_ nonce: UUID) {
        if let previous = latestNonce { clearAccepted(previous) }
        latestNonce = nonce
        defaults.set("\(ownerID.uuidString)|\(State.accepted.rawValue)", forKey: Self.key(for: nonce))
        defaults.synchronize()
    }

    /// The request this receiver still owns; reading it leaves the claim in place.
    public func current() -> UUID? {
        guard let latestNonce, record(for: latestNonce)?.owner == ownerID else { return nil }
        return latestNonce
    }

    /// The helper uses this when deciding which previously sent images need to remain held. Invalid and legacy
    /// records are never an accepted run.
    public func hasClaim(_ nonce: UUID) -> Bool { record(for: nonce) != nil }

    /// The helper calls this only when it releases the matching held image without OCR (send failure, replacement,
    /// or bounded retention expiry). No other image can subsequently be consumed under this nonce.
    public func discardHeld(_ nonce: UUID) {
        defaults.removeObject(forKey: Self.key(for: nonce))
        defaults.synchronize()
        if latestNonce == nonce { latestNonce = nil }
    }

    /// A result closed or failed without choosing Text Only. Only its owner may remove an accepted record; an
    /// already requested action remains available to the helper even if the panel closes immediately afterward.
    public func clearAccepted(_ nonce: UUID) {
        guard let existing = record(for: nonce), existing.owner == ownerID,
              existing.state == .accepted else { return }
        defaults.removeObject(forKey: Self.key(for: nonce))
        defaults.synchronize()
        if latestNonce == nonce { latestNonce = nil }
    }

    /// Result/failure action, called only by the Mado that accepted the nonce. A second action cannot post again.
    @discardableResult public func requestTextOnly(_ nonce: UUID) -> Bool {
        guard let existing = record(for: nonce), existing.owner == ownerID,
              existing.state == .accepted else { return false }
        defaults.set("\(ownerID.uuidString)|\(State.requested.rawValue)", forKey: Self.key(for: nonce))
        defaults.synchronize()
        guard let updated = record(for: nonce) else { return false }
        return updated.owner == ownerID && updated.state == .requested
    }

    /// The single helper consumes a posted action once. A mere accepted claim, missing owner or malformed state
    /// cannot select a held image.
    @discardableResult public func takeRequested(_ nonce: UUID) -> Bool {
        guard record(for: nonce)?.state == .requested else { return false }
        defaults.removeObject(forKey: Self.key(for: nonce))
        defaults.synchronize()
        return true
    }

    /// Compatibility for the old same-handle tests; production uses `takeRequested` for a Text Only action.
    public func take() -> UUID? {
        guard let nonce = current() else { return nil }
        defaults.removeObject(forKey: Self.key(for: nonce))
        defaults.synchronize()
        latestNonce = nil
        return nonce
    }
}
