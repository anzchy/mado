import Foundation
import Testing
@testable import MadoApplication

private struct I1251Local: OnDeviceTextRecognitionProviding {
    func recognise(_ image: Data) async throws(TextRecognitionError) -> String { "local text" }
}
private struct I1251Cloud: CloudTextRecognitionProviding {
    let error: TextRecognitionError
    func recognise(_ image: Data, credentials: CloudCredentials) async throws(TextRecognitionError) -> String {
        throw error
    }
}
private struct I1251Settings: CloudRecognitionSettings {
    let optionsValue: CloudRecognitionOptions
    func options() async -> CloudRecognitionOptions { optionsValue }
}
private struct I1251Keys: CloudCredentialStore {
    let value: CloudCredentials?
    func credentials() async -> CloudCredentials? { value }
}

private let i1251Keys = CloudCredentials(apiKey: "fake", secretKey: "fake")

@Test(.timeLimit(.minutes(2)))
func issue1251EveryCloudErrorHasFallbackClass() async throws {
    let errors: [TextRecognitionError] = [
        .invalidImage, .cancelled, .recognitionFailed(domain: "fake", code: 1), .cloudAuth,
        .cloudQuota, .cloudOffline, .cloudTimeout, .cloudFailure, .cloudImageTooLarge
    ]
    for error in errors {
        let expected: CloudFallbackReason? = switch error {
        case .cloudAuth: .auth
        case .cloudQuota: .quota
        case .cloudOffline: .offline
        case .cloudTimeout: .timeout
        case .cancelled: nil
        case .invalidImage, .recognitionFailed, .cloudFailure, .cloudImageTooLarge: .failure
        }
        let service = TextRecognitionService(onDevice: I1251Local(),
            settings: I1251Settings(optionsValue: .init(enabled: true, consent: .granted, online: true)),
            credentialStore: I1251Keys(value: i1251Keys), cloud: I1251Cloud(error: error))
        if error == .cancelled {
            await #expect(throws: TextRecognitionError.cancelled) {
                try await service.recognise(Data([1]), intent: .explicit)
            }
        } else {
            let result = try await service.recognise(Data([1]), intent: .explicit)
            #expect(result.engine == .onDevice)
            #expect(result.fallbackReason == expected, "\(error)")
        }
    }
}

@Test(.timeLimit(.minutes(2)))
func issue1251EveryCloudSkipHasExpectedReason() async throws {
    let skips: [CloudSkipReason] = [.disabled, .consentNotGiven, .offline, .noKeys]
    for skip in skips {
        let expected: CloudFallbackReason? = switch skip {
        case .offline: .offline
        case .disabled, .consentNotGiven, .noKeys: nil
        }
        let service = TextRecognitionService(onDevice: I1251Local(),
            settings: I1251Settings(optionsValue: .init(enabled: skip != .disabled,
                consent: skip == .consentNotGiven ? .declined : .granted, online: skip != .offline)),
            credentialStore: I1251Keys(value: skip == .noKeys ? nil : i1251Keys),
            cloud: I1251Cloud(error: .cloudFailure))
        let result = try await service.recognise(Data([1]), intent: .explicit)
        #expect(result.engine == .onDevice)
        #expect(result.fallbackReason == expected, "\(skip)")
    }
}

@Test(.timeLimit(.minutes(2)))
func issue1251TimeoutLogUsesSameSafeShape() {
    #expect(CloudRecognitionOutcome.fallback(.timeout, .cloudTimeout).logMessage ==
            "engine=onDevice fallback=timeout error=cloudTimeout")
}
