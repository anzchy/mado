import Foundation
import MadoApplication

/// The Cloud Recognition switch and consent answer in Mado's own defaults. The keys are never stored here.
public final class UserDefaultsCloudRecognitionPreferences: CloudRecognitionPreferencePort, @unchecked Sendable {
    static let enabledKey = "cloudRecognition.enabled.v1"
    static let consentGrantedKey = "cloudRecognition.consentGranted.v1"
    static let consentDateKey = "cloudRecognition.consentDate.v1"
    static let consentCapturesKey = "cloudRecognition.consentCaptures.v1"
    static let captureAnswerKey = "cloudRecognition.captureAnswer.v1"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func isEnabled() async -> Bool { defaults.bool(forKey: Self.enabledKey) }

    public func setEnabled(_ enabled: Bool) async { defaults.set(enabled, forKey: Self.enabledKey) }

    /// Both halves or nothing: a stray answer without its date reads as not asked.
    public func consentRecord() async -> CloudRecognitionConsentRecord? {
        guard let granted = defaults.object(forKey: Self.consentGrantedKey) as? Bool,
              let date = defaults.object(forKey: Self.consentDateKey) as? Date else { return nil }
        return CloudRecognitionConsentRecord(granted: granted, date: date,
                                             includesCaptures: defaults.object(forKey: Self.consentCapturesKey) as? Bool == true)
    }

    public func setConsentRecord(_ record: CloudRecognitionConsentRecord) async {
        defaults.set(record.granted, forKey: Self.consentGrantedKey)
        defaults.set(record.date, forKey: Self.consentDateKey)
        defaults.set(record.includesCaptures, forKey: Self.consentCapturesKey)
        if record.granted && record.includesCaptures {
            defaults.set(CaptureConsentAnswer.included.rawValue, forKey: Self.captureAnswerKey)
        }
    }

    public func captureConsentAnswer() async -> CaptureConsentAnswer {
        if let raw = defaults.object(forKey: Self.captureAnswerKey) as? String {
            return CaptureConsentAnswer(rawValue: raw) ?? .notAsked
        }
        // The v1 mark was set only by the full consent alert, after its copy named Captures.
        return defaults.object(forKey: Self.consentCapturesKey) as? Bool == true ? .included : .notAsked
    }

    public func setCaptureConsentAnswer(_ answer: CaptureConsentAnswer) async {
        defaults.set(answer.rawValue, forKey: Self.captureAnswerKey)
    }

    public func setCaptureConsentAnswer(_ answer: CaptureConsentAnswer, ownedBy owner: UUID) async {
        fatalError("Stub-For: i1253-FIX1-WI-3")
    }

    public func restoreCaptureConsentAnswer(ifOwnedBy owner: UUID) async -> Bool {
        fatalError("Stub-For: i1253-FIX1-WI-3")
    }
}
