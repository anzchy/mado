import Foundation
import MadoApplication

/// Advisory bit in the App Group suite. The helper never reads credentials or consent records.
public struct UserDefaultsCaptureCloudAvailability: @unchecked Sendable {
    public static let key = "captureText.mayUseCloud.v1"
    public static let stateKey = "captureText.availability.v2"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }
    public static func shared(defaults: UserDefaults? = UserDefaults(suiteName: CaptureBarIdentity.appGroupID)) -> UserDefaultsCaptureCloudAvailability? {
        defaults.map(UserDefaultsCaptureCloudAvailability.init(defaults:))
    }
    public func mayUseCloud() -> Bool { defaults.object(forKey: Self.key) as? Bool == true }
    public func setMayUseCloud(_ allowed: Bool) { setState(allowed ? .allowed : .off) }
    public func state() -> CaptureCloudAvailability {
        if let value = defaults.object(forKey: Self.stateKey) as? String {
            return CaptureCloudAvailability(rawValue: value) ?? .off
        }
        return mayUseCloud() ? .allowed : .off
    }
    public func setState(_ state: CaptureCloudAvailability) {
        defaults.set(state.rawValue, forKey: Self.stateKey)
        defaults.set(state == .allowed, forKey: Self.key)
    }
}
