import Foundation
import MadoApplication

/// Advisory bit in the App Group suite. The helper never reads credentials or consent records.
public struct UserDefaultsCaptureCloudAvailability: Sendable {
    public static let key = "captureText.mayUseCloud.v1"
    public init(defaults: UserDefaults) {}
    public static func shared() -> UserDefaultsCaptureCloudAvailability? { nil }
    public func mayUseCloud() -> Bool { false }
    public func setMayUseCloud(_ allowed: Bool) {}
}
