import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

@Test func issue962TwoMadoClaimHandlesDoNotReplaceEachOther() throws {
    let suite = "mado.issue962.collision.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let firstMado = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let secondMado = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let first = UUID(), second = UUID()
    firstMado.write(first)
    secondMado.write(second)
    #expect(firstMado.current() == first, "first Mado must retain its own accepted request")
    #expect(secondMado.current() == second)
}
