import Foundation

/// #878: 截图并识别表格 from the Capture Bar. The capture helper has no network and cannot read Mado's keychain
/// (ADR-0022), so Mado runs Recognise Table: the helper leaves one request in the App Group and tells Mado. A `setup`
/// request asks Mado to check setup before the region selection (T8); an `image` request carries the captured region.
public struct CaptureTableRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case setup, image }
    public let kind: Kind
    public let createdAt: Date
    /// This request's identity (#878 fix1): the helper discards its own request, never a newer one.
    public let nonce: UUID
    /// The app the user was in when the capture started (#973 fix2 r1), noted by the helper before it takes the
    /// front for the selection; nil when the helper knew none, or for a request from an earlier helper.
    public let frontApp: FrontApp?

    /// An app by its identity: the bundle ID, and the process ID that tells one running copy from another.
    public struct FrontApp: Codable, Equatable, Sendable {
        public let bundleID: String
        public let processID: Int32

        public init(bundleID: String, processID: Int32) {
            self.bundleID = bundleID
            self.processID = processID
        }
    }

    public init(kind: Kind, createdAt: Date, nonce: UUID = UUID(), frontApp: FrontApp? = nil) {
        self.kind = kind
        self.createdAt = createdAt
        self.nonce = nonce
        self.frontApp = frontApp
    }
}

/// The App Group store of the request and its image. `take` reads and empties both, so one request serves one run.
public protocol CaptureTableHandoffPort: Sendable {
    /// Replaces any earlier request; a `setup` request leaves no image behind. False when nothing was written.
    @discardableResult func write(_ request: CaptureTableRequest, image: Data?) -> Bool
    func take() -> (request: CaptureTableRequest, image: Data?)?
    /// Empties the stored request if it is still this one (#878 fix1 WI-2), never a newer one.
    func discard(nonce: UUID)
    /// Empties a stored request that is stale, from the future or unreadable (#878 fix1 WI-2).
    func sweep(now: Date)
}

public enum CaptureTableHandoff {
    /// What Mado does with a request it took.
    public enum Received: Equatable, Sendable {
        /// Check setup; ready → tell the helper to start the region selection, otherwise show the setup dialog.
        case checkSetup
        /// Recognise this PNG through the T5 flow; `nonce` is its request's (#879 fix1 WI-1).
        case recognise(Data, nonce: UUID)
    }

    /// As the Annotate hand-off: a minute covers a cold launch of Mado and keeps a request that was never taken
    /// (Mado killed first) from starting a run much later.
    public static let freshness: TimeInterval = CaptureAnnotateHandoff.freshness

    /// The argument the helper launches Mado with for a hand-off (#878 fix1 WI-3).
    public static let launchArgument = "--mado-capture-table"

    /// Mado was launched for a hand-off: it shows no viewer and does not activate until it has a sheet to show or
    /// the user opens it.
    public static func isHandoffLaunch(_ arguments: [String]) -> Bool { arguments.dropFirst().contains(launchArgument) }

    /// Why Mado dropped a request it took (#878 fix1 WI-5); logged by kind only.
    public enum Drop: String, Sendable { case stale, future, missingImage }

    /// What Mado does with a request it took, and the app the user was in when its capture started (#973 fix2 r1).
    public struct Taken: Equatable, Sendable {
        public let received: Received
        public let frontApp: CaptureTableRequest.FrontApp?
    }

    /// Mado's side, with the app the request names (#973 fix2 r1); dropped as `receive` drops.
    public static func take(_ store: any CaptureTableHandoffPort, now: Date,
                            dropped: (Drop) -> Void = { _ in }) -> Taken? {
        guard let (request, image) = store.take() else { return nil }
        let age = now.timeIntervalSince(request.createdAt)
        guard age >= 0 else { dropped(.future); return nil }
        guard age <= freshness else { dropped(.stale); return nil }
        switch request.kind {
        case .setup: return Taken(received: .checkSetup, frontApp: request.frontApp)
        case .image:
            guard let image, !image.isEmpty else { dropped(.missingImage); return nil }
            return Taken(received: .recognise(image, nonce: request.nonce), frontApp: request.frontApp)
        }
    }

    /// Mado's side: the request, used up. A stale one, one from the future, and an image request without its image
    /// are dropped, and `dropped` says why.
    public static func receive(_ store: any CaptureTableHandoffPort, now: Date,
                               dropped: (Drop) -> Void = { _ in }) -> Received? {
        take(store, now: now, dropped: dropped)?.received
    }
}
