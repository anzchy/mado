import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

@Test func issue1253HelperAvailabilityKeepsOldBooleanFalseForAsk() throws {
    let suite = "capture-availability-1253-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let storage = UserDefaultsCaptureCloudAvailability(defaults: defaults)
    #expect(storage.state() == .off)
    defaults.set(true, forKey: UserDefaultsCaptureCloudAvailability.key)
    #expect(storage.state() == .allowed)
    storage.setState(.ask)
    #expect(storage.state() == .ask)
    #expect(storage.mayUseCloud() == false)
    storage.setState(.allowed)
    #expect(storage.state() == .allowed)
    #expect(storage.mayUseCloud() == true)
    storage.setState(.off)
    #expect(storage.state() == .off)
    #expect(storage.mayUseCloud() == false)
    defaults.set("unknown", forKey: "captureText.availability.v2")
    #expect(storage.state() == .off)
}
