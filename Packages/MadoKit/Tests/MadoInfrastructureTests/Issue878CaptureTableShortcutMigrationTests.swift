import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #878 WI-2: a shortcut set stored before #878 (defaults version 2, #717) has no 截图并识别表格 entry, and a cleared
// row is stored as a missing entry too. The first read after #878 gives the table action its ⌃⌥5 default once (when
// ⌃⌥5 is free) and writes the set back as version 3; a table row cleared after that stays cleared.

private func suite() throws -> (UserDefaults, String) {
    let name = "issue878-\(UUID().uuidString)"
    return (try #require(UserDefaults(suiteName: name)), name)
}

private func store(_ bindings: CaptureShortcutBindings, version: Int?, in defaults: UserDefaults) {
    var plist: [String: [String: Any]] = [:]
    for action in CaptureShortcutAction.allCases {
        guard let combo = bindings[action] else { continue }
        plist[action.rawValue] = ["keyCode": Int(combo.keyCode), "key": combo.key, "modifiers": combo.modifiers.rawValue]
    }
    defaults.set(plist, forKey: UserDefaultsCaptureShortcutPreferences.bindingsKey)
    if let version { defaults.set(version, forKey: UserDefaultsCaptureShortcutPreferences.defaultsVersionKey) }
}

private let table = CaptureKeyCombo(keyCode: 23, key: "5", modifiers: [.control, .option])
private let f = CaptureKeyCombo(keyCode: 3, key: "F", modifiers: [.control, .option, .command])

/// What #717 stored: its five actions, the user's region on ⌃⌥⌘F, no table entry.
private func stored717() throws -> CaptureShortcutBindings {
    var bindings = CaptureShortcutBindings.defaults
    bindings.clear(.recognizeTable)
    try bindings.bind(f, to: .region)
    return bindings
}

@Test(.timeLimit(.minutes(2))) func issue878VersionTwoSetGainsTheTableDefaultOnceAndIsWrittenBack() async throws {
    let (defaults, name) = try suite()
    defer { defaults.removePersistentDomain(forName: name) }
    let old = try stored717()
    store(old, version: 2, in: defaults)
    let read = await UserDefaultsCaptureShortcutPreferences(defaults: defaults).bindings()
    #expect(read[.recognizeTable] == table)
    #expect(read[.region] == f, "the user's own binding stays")
    #expect(read[.window] == CaptureShortcutBindings.defaults[.window])
    #expect(defaults.integer(forKey: UserDefaultsCaptureShortcutPreferences.defaultsVersionKey) == 3)
    let other = UserDefaultsCaptureShortcutPreferences(defaults: try #require(UserDefaults(suiteName: name)))
    #expect(await other.bindings() == read, "the helper and Settings read the same set")
}

@Test(.timeLimit(.minutes(2))) func issue878TableRowClearedAfterTheUpgradeStaysCleared() async throws {
    let (defaults, name) = try suite()
    defer { defaults.removePersistentDomain(forName: name) }
    store(try stored717(), version: 2, in: defaults)
    let preferences = UserDefaultsCaptureShortcutPreferences(defaults: defaults)
    var bindings = await preferences.bindings()
    bindings.clear(.recognizeTable)
    await preferences.setBindings(bindings)
    let again = UserDefaultsCaptureShortcutPreferences(defaults: try #require(UserDefaults(suiteName: name)))
    #expect(await again.bindings()[.recognizeTable] == nil)
    #expect(await again.bindings()[.region] == f, "the user's other rows stay")
    #expect(defaults.integer(forKey: UserDefaultsCaptureShortcutPreferences.defaultsVersionKey) == 3)
}

@Test(.timeLimit(.minutes(2))) func issue878VersionTwoSetWithControlOptionFiveTakenKeepsTheTableUnset() async throws {
    let (defaults, name) = try suite()
    defer { defaults.removePersistentDomain(forName: name) }
    var old = try stored717()
    try old.bind(table, to: .window)
    store(old, version: 2, in: defaults)
    let read = await UserDefaultsCaptureShortcutPreferences(defaults: defaults).bindings()
    #expect(read[.recognizeTable] == nil)
    #expect(read[.window] == table)
    #expect(read == old)
    #expect(defaults.integer(forKey: UserDefaultsCaptureShortcutPreferences.defaultsVersionKey) == 3)
}

@Test(.timeLimit(.minutes(2))) func issue878LegacySetMovesAndGainsTheTableDefault() async throws {
    let (defaults, name) = try suite()
    defer { defaults.removePersistentDomain(forName: name) }
    store(.legacyDefaults, version: nil, in: defaults)
    let read = await UserDefaultsCaptureShortcutPreferences(defaults: defaults).bindings()
    #expect(read == .defaults)
    #expect(read[.recognizeTable] == table)
    #expect(defaults.integer(forKey: UserDefaultsCaptureShortcutPreferences.defaultsVersionKey) == 3)
}
