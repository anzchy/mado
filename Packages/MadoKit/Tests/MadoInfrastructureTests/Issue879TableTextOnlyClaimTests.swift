import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

// #879 fix1 WI-1: the claim naming the request Mado's capture run started on. A peek leaves it, a take empties it,
// and anything that is not a nonce reads as none.

@Test func issue879ClaimPeeksTakesAndIgnoresAValueThatIsNotANonce() throws {
    let suite = "mado.issue879.pkgclaim.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    #expect(claim.current() == nil)
    let first = UUID(), second = UUID()
    claim.write(first)
    #expect(defaults.string(forKey: UserDefaultsCaptureTableTextOnlyClaim.key) == nil,
            "the old unowned key is never written")
    #expect(claim.hasClaim(first))
    #expect(claim.current() == first)
    claim.write(second)
    #expect(claim.current() == second, "the next run's request replaces it")
    #expect(!claim.hasClaim(first))
    #expect(claim.take() == second)
    #expect(claim.current() == nil)
    #expect(claim.take() == nil)
    defaults.set("not-a-nonce", forKey: UserDefaultsCaptureTableTextOnlyClaim.key)
    #expect(claim.take() == nil)
    #expect(defaults.string(forKey: UserDefaultsCaptureTableTextOnlyClaim.key) == "not-a-nonce",
            "the legacy record is ignored, not consumed")
    #expect(UserDefaultsCaptureTableTextOnlyClaim.shared() != nil)
}
