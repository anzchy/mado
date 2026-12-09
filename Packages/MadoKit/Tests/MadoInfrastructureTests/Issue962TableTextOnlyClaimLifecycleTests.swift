import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

@Test func issue962ClaimRequiresOwnerAndOneTimeAction() throws {
    let suite = "mado.issue962.action.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let firstMado = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let secondMado = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let helper = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let first = UUID(), second = UUID()
    firstMado.write(first)
    secondMado.write(second)
    #expect(helper.hasClaim(first))
    #expect(helper.hasClaim(second))
    #expect(!helper.takeRequested(first), "an accepted request is not a Text Only action")
    #expect(!secondMado.requestTextOnly(first), "the wrong owner cannot act on the first result")
    #expect(!firstMado.requestTextOnly(second))
    #expect(firstMado.requestTextOnly(first))
    #expect(secondMado.requestTextOnly(second))
    #expect(!firstMado.requestTextOnly(first), "a repeated click cannot enqueue twice")
    #expect(helper.takeRequested(second))
    #expect(helper.takeRequested(first))
    #expect(!helper.takeRequested(first))
    #expect(!helper.takeRequested(second))
    #expect(!helper.hasClaim(first))
    #expect(!helper.hasClaim(second))
}

@Test func issue962StaleOwnerAndRelaunchDoNotConsume() throws {
    let suite = "mado.issue962.relaunch.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let oldMado = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults, ownerID: UUID())
    let newMado = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults, ownerID: UUID())
    let helper = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let nonce = UUID()
    oldMado.write(nonce)
    #expect(!newMado.requestTextOnly(nonce), "a fresh lifetime cannot use the old owner's accepted record")
    #expect(!helper.takeRequested(nonce))
    // Force a reused request nonce to make the old process's callback compete with the new owner's record.
    newMado.write(nonce)
    #expect(!oldMado.requestTextOnly(nonce))
    #expect(newMado.current() == nonce)
    #expect(newMado.requestTextOnly(nonce))
    #expect(helper.takeRequested(nonce))
    #expect(!oldMado.requestTextOnly(nonce))
}

@Test func issue962LegacyMissingAndMalformedClaimNeverAuthorizeOCR() throws {
    let suite = "mado.issue962.invalid.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let helper = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let nonce = UUID()
    #expect(!helper.hasClaim(nonce))
    #expect(!helper.takeRequested(nonce))
    defaults.set(nonce.uuidString, forKey: UserDefaultsCaptureTableTextOnlyClaim.key)
    #expect(!helper.hasClaim(nonce), "the old unowned shared key cannot authorize a new result")
    defaults.set("not-an-owner|requested", forKey: UserDefaultsCaptureTableTextOnlyClaim.key(for: nonce))
    #expect(!helper.takeRequested(nonce))
    defaults.set("\(UUID().uuidString)|unknown", forKey: UserDefaultsCaptureTableTextOnlyClaim.key(for: nonce))
    #expect(!helper.takeRequested(nonce))
    let name = UserDefaultsCaptureTableTextOnlyClaim.notification(for: nonce)
    #expect(UserDefaultsCaptureTableTextOnlyClaim.nonce(from: name) == nonce)
    #expect(UserDefaultsCaptureTableTextOnlyClaim.nonce(from: CaptureBarIdentity.tableTextOnlyNotification) == nil)
    #expect(UserDefaultsCaptureTableTextOnlyClaim.nonce(from: name + ".extra") == nil)
}

@Test func issue962OnlyOwnerClearsAnUnrequestedClaim() throws {
    let suite = "mado.issue962.close.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let owner = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let other = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let helper = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let closed = UUID(), requested = UUID()
    owner.write(closed)
    other.clearAccepted(closed)
    #expect(helper.hasClaim(closed), "a different Mado cannot clear the run")
    owner.clearAccepted(closed)
    #expect(!helper.hasClaim(closed))
    owner.write(requested)
    #expect(owner.requestTextOnly(requested))
    owner.clearAccepted(requested)
    #expect(helper.takeRequested(requested), "closing after the action cannot erase the pending one-time request")
}

@Test func issue962HelperDiscardClearsOnlyTheReleasedImageClaim() throws {
    let suite = "mado.issue962.discard.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let firstOwner = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let secondOwner = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let helper = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let first = UUID(), second = UUID()
    firstOwner.write(first)
    secondOwner.write(second)
    #expect(firstOwner.requestTextOnly(first))
    helper.discardHeld(first)
    #expect(!helper.hasClaim(first))
    #expect(!helper.takeRequested(first), "an expired signal cannot consume a different image")
    #expect(helper.hasClaim(second))
    #expect(secondOwner.current() == second)
    secondOwner.discardHeld(second)
    #expect(secondOwner.current() == nil)
}
