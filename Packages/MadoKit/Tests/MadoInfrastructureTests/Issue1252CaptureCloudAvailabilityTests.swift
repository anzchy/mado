import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

@Test(.timeLimit(.minutes(2))) func issue1252CaptureAvailabilityMissingIsFalseAndStoresOneBoolean() async throws {
    let suite = "capture-cloud-test-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let availability = UserDefaultsCaptureCloudAvailability(defaults: defaults)
    #expect(UserDefaultsCaptureCloudAvailability.shared(defaults: defaults)?.mayUseCloud() == false)
    #expect(UserDefaultsCaptureCloudAvailability.shared(defaults: nil) == nil)
    #expect(!availability.mayUseCloud())
    availability.setMayUseCloud(true)
    #expect(availability.mayUseCloud())
    #expect(defaults.dictionaryRepresentation()[UserDefaultsCaptureCloudAvailability.key] as? Bool == true)
    availability.setMayUseCloud(false)
    #expect(!availability.mayUseCloud())
}

@Test(.timeLimit(.minutes(2))) func issue1252OldConsentRecordNeverIncludesCaptures() async throws {
    let suite = "capture-consent-test-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    defaults.set(true, forKey: "cloudRecognition.consentGranted.v1")
    defaults.set(date, forKey: "cloudRecognition.consentDate.v1")
    let preferences = UserDefaultsCloudRecognitionPreferences(defaults: defaults)
    #expect(await preferences.consentRecord()?.includesCaptures == false)
    await preferences.setConsentRecord(CloudRecognitionConsentRecord(granted: true, date: date, includesCaptures: true))
    #expect(await preferences.consentRecord()?.includesCaptures == true)
}
