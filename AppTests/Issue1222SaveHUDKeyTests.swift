import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1222 (P7-11, EDIT-08): the coverage audit's App gaps (coverage-20261225-i1222.md): the menu's Esc with the save HUD's
// button focused, a panel that opens after the spinner already shows, keypad Enter and the keys that must not reach the
// button. Helpers from Issue1222SaveHUDTests.swift.

@MainActor @Suite(.serialized) struct Issue1222SaveHUDKeyTests {

    /// The menu's Esc (`routeAnnotateEscape`) on the focused button: the canvas gets the focus and the Esc drops the
    /// pending crop, as without the HUD.
    @Test(.timeLimit(.minutes(3))) func issue1222MenuEscOnTheButton() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let hud = try await w.saveNow()
        try w.context.key("c", code: 8)
        try w.context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        try #require(w.context.pendingCrop() != nil)
        try w.tab()
        try #require(w.window.firstResponder === hud.finderButton)
        #expect(w.controller.routeAnnotateEscape())
        w.expectCanvasFocus("the menu's Esc from the button")
        #expect(w.context.pendingCrop() == nil && w.annotating && w.savedHUD === hud)
    }

    /// OQ-1: a panel that opens after the spinner shows hides it while it waits; the 0.3 s count again from its answer.
    @Test(.timeLimit(.minutes(3))) func issue1222PanelAfterTheSpinnerHidesIt() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        w.ui.holdPanel = true
        var spinnerBeforePanel = false
        w.saves.inside = { [w] in
            w.clock.advance(0.31)
            spinnerBeforePanel = (try? w.spinner) == true
            _ = await w.controller.annotateAwaitingPanel {
                await w.ui.chooseSaveLocation(folder: w.context.folder, name: "a-annotated.png", type: .png, window: nil)
            }
        }
        w.context.mark()
        try w.clickSave()
        try await issue1221Bounded("panel open") { w.ui.panelOpen }
        #expect(spinnerBeforePanel, "the spinner showed before the panel")
        #expect(try !w.spinner && w.busy, "hidden while the panel waits")
        w.ui.releasePanel(w.context.file("a-annotated.png"))
        try await w.waitForSave()
        w.clock.advance(0.29)
        #expect(try !w.spinner)
        w.clock.advance(0.02)
        #expect(try w.spinner)
        try await w.finish(.saved(try w.written("a-annotated.png")))
        #expect(try !w.spinner && !w.busy)
    }

    /// Keypad Enter presses the focused button; Shift-Tab and ⌥/⌘-Tab from the canvas never reach it.
    @Test(.timeLimit(.minutes(3))) func issue1222KeypadEnterAndKeysThatDoNotReachTheButton() async throws {
        let w = try await Issue1222Window()
        defer { w.close() }
        let hud = try await w.saveNow()
        let button = try #require(hud.finderButton)
        try w.tab()
        try #require(w.window.firstResponder === button)
        try w.context.key("\u{3}", code: 76)
        #expect(w.revealed.count == 1, "keypad Enter reveals the file")
        try w.tab()
        w.expectCanvasFocus("back on the canvas")
        try w.tab(shift: true)
        #expect(w.window.firstResponder !== button, "Shift-Tab from the canvas")
        w.window.makeFirstResponder(w.controller.canvas)
        for modifier in [NSEvent.ModifierFlags.option, .command] {
            try w.context.key("\t", code: 48, modifiers: modifier)
            #expect(w.window.firstResponder !== button, "\(modifier.rawValue)-Tab")
            w.window.makeFirstResponder(w.controller.canvas)
        }
        #expect(w.savedHUD === hud && w.revealed.count == 1)
    }
}
