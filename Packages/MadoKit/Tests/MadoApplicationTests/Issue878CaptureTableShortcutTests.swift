import Testing
import MadoApplication

// #878 WI-2 (EXT-06 T9, CAP-01): 截图并识别表格 is a capture shortcut like the others. Its default is ⌃⌥5 (owner
// 2026-11-24 on #878; the states draw the placeholder ⌃⇧⌘5). The existing conflict, rebind and clear rules apply.
// Virtual key codes: 4 = 21, 5 = 23, T = 17.

private let ctrlOpt: CaptureKeyModifiers = [.control, .option]
private let table = CaptureKeyCombo(keyCode: 23, key: "5", modifiers: ctrlOpt)

@Test(.timeLimit(.minutes(2))) func issue878RecogniseTableDefaultsToControlOptionFive() {
    #expect(CaptureShortcutBindings.defaults[.recognizeTable] == table)
    #expect(CaptureShortcutBindings.defaults[.recognizeTable]?.display == "⌃⌥5")
    // Settings lists the rows in this order (state 35: 截图并识别表格 between 截图并识别文字 and 显示 / 收起工具条).
    #expect(CaptureShortcutAction.allCases == [.region, .window, .fullScreen, .recognizeText, .recognizeTable, .toggleBar])
    // The default does not clash with another default.
    let defaults = CaptureShortcutBindings.defaults
    for action in CaptureShortcutAction.allCases {
        let combo = defaults[action]
        #expect(combo != nil, "\(action) has a default")
        if let combo { #expect(defaults.validate(combo, for: action) == nil, "\(action)") }
    }
    // #685's ⌃⇧⌘ series never had a table shortcut: ⌃⇧⌘5 is a macOS screenshot variant.
    #expect(CaptureShortcutBindings.legacyDefaults[.recognizeTable] == nil)
}

@Test(.timeLimit(.minutes(2))) func issue878RecogniseTableFollowsTheConflictRebindAndClearRules() throws {
    var bindings = CaptureShortcutBindings.defaults
    let four = CaptureKeyCombo(keyCode: 21, key: "4", modifiers: ctrlOpt)
    #expect(bindings.validate(four, for: .recognizeTable) == .usedBy(.recognizeText))
    #expect(bindings.validate(table, for: .region) == .usedBy(.recognizeTable))
    let system = CaptureKeyCombo(keyCode: 23, key: "5", modifiers: [.control, .shift, .command])
    #expect(bindings.validate(system, for: .recognizeTable) == .systemShortcut(system))
    #expect(bindings.validate(CaptureKeyCombo(keyCode: 23, key: "5", modifiers: [.option]), for: .recognizeTable)
            == .optionOnly)
    let t = CaptureKeyCombo(keyCode: 17, key: "T", modifiers: ctrlOpt)
    try bindings.bind(t, to: .recognizeTable)
    #expect(bindings[.recognizeTable] == t)
    #expect(bindings.validate(table, for: .region) == nil, "⌃⌥5 is free again after the rebind")
    bindings.clear(.recognizeTable)
    #expect(bindings[.recognizeTable] == nil)
    #expect(bindings[.recognizeText] == four, "clearing one row leaves the others")
}

@Test(.timeLimit(.minutes(2))) func issue878StoredSetsWithoutTheTableActionGetItsDefaultOnlyWhenFree() throws {
    // A set stored before #878 cannot hold the table action: it gets ⌃⌥5 once, unless ⌃⌥5 is bound elsewhere.
    var stored = CaptureShortcutBindings.defaults
    stored.clear(.recognizeTable)
    stored.clear(.toggleBar)
    let added = stored.addingNewActionDefaults()
    #expect(added[.recognizeTable] == table)
    #expect(added[.toggleBar] == nil, "a cleared older action stays cleared")
    var taken = stored
    try taken.bind(table, to: .region)
    #expect(taken.addingNewActionDefaults() == taken, "⌃⌥5 already on 区域截图: the table row stays unset")
    var rebound = CaptureShortcutBindings.defaults
    let t = CaptureKeyCombo(keyCode: 17, key: "T", modifiers: ctrlOpt)
    try rebound.bind(t, to: .recognizeTable)
    #expect(rebound.addingNewActionDefaults() == rebound)
    // #685's stored set moves to the #717 defaults and gains the table default in the same step.
    #expect(CaptureShortcutBindings.legacyDefaults.replacingLegacyDefaults() == .defaults)
}
