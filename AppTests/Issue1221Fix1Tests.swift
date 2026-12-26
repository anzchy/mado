import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1221 fix round 1 (P7-11, EDIT-07, EDIT-08; audit gpt-i1221-audit-r1 F1, M1, M2, M3). Same hand clock and held render
// as Issue1221CopyHUDTests; the image copy writes the context's own named pasteboard. Only the M3 suite touches
// `.general` (the text system writes there): it saves and restores its previous contents.

/// How a departure with unsaved marks starts.
private enum Issue1221Leave: CaseIterable { case close, changeImage }

@MainActor private extension Issue1221Window {
    /// Starts the departure; the prompt stays open (`ui.pending`).
    func startLeave(_ leave: Issue1221Leave) throws {
        ui.answer = nil
        ui.pending = nil
        switch leave {
        case .close:
            let window = try #require(controller.window)
            #expect(!controller.windowShouldClose(window), "the prompt holds the close")
        case .changeImage:
            #expect(!controller.annotateAllowsImageChange {}, "the prompt holds the image change")
        }
        #expect(ui.pending != nil, "the prompt is open")
    }
    func answer(_ choice: AnnotateLeaveChoice) throws {
        let reply = try #require(ui.pending)
        ui.pending = nil
        reply(choice)
    }
    /// A copy is running and has reached the held render.
    func startCopy(renders: Int = 1) async throws {
        try clickCopy()
        try await waitForRender(renders)
        clock.advance(0.5)
        #expect(try spinner, "the spinner shows")
    }
    /// A later copy starts, writes and shows ✓.
    func expectCopyWorksAgain(renders: Int, _ what: String) async throws {
        let writesBefore = writes
        try clickCopy()
        try await waitForRender(renders)
        try await succeed()
        #expect(writes == writesBefore + 1 && hud != nil && !busy, "\(what): a new copy works")
    }
}

@MainActor @Suite(.serialized) struct Issue1221Fix1Tests {
    /// F1 / M2, copy ends first: 存储 ends the copy at once (operation, spinner, render task); the result that comes while
    /// the save panel is open does nothing; the panel is cancelled, the window stays in Annotate at rest and a new copy
    /// works.
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1SaveEndsTheCopyBeforeTheSaveEnds() async throws {
        for leave in Issue1221Leave.allCases {
            for copyFails in [false, true] {
                let what = "\(leave) copy \(copyFails ? "fails" : "succeeds")"
                let w = try await Issue1221Window(grant: false)
                defer { w.close() }
                w.ui.holdPanel = true
                w.context.mark()
                try await w.startCopy()
                try w.startLeave(leave)
                try w.answer(.save)
                #expect(w.controller.annotateViews.busy?.action == .save, "\(what): 存储 ended the copy at once (#1222: the save is busy now)")
                #expect(try !w.spinner, "\(what): the button is at rest")
                try await issue1221Bounded("\(what): render cancelled") { w.render.cancelled == 1 }
                try await issue1221Bounded("\(what): save panel open") { w.ui.panelWaiting != nil }
                try await w.finish(copyFails ? .failure(.encodeFailed) : .success(try issue1221Image()))
                #expect(w.writes == 0 && w.clipboardMarker == "before", "\(what): the dropped copy wrote nothing")
                #expect(w.hud == nil && w.shownHUDs.isEmpty && w.announcements.isEmpty, "\(what): no ✓")
                #expect(w.ui.failures.isEmpty, "\(what): no alert")
                w.ui.releasePanel()
                try await issue1221Bounded("\(what): save ended") { w.controller.session.annotateMode?.isSaving == false }
                #expect(w.controller.session.isAnnotating, "\(what): the cancelled panel keeps Annotate")
                #expect(w.ui.failures.isEmpty && w.writes == 0, "\(what): the dropped copy is not resumed")
                try await w.expectCopyWorksAgain(renders: 2, what)
            }
        }
    }

    /// F1, copy ends last: the save writes and leaves first; the late result (success or failure) does nothing.
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1SaveEndsTheCopyAfterTheSaveEnds() async throws {
        for leave in Issue1221Leave.allCases {
            for copyFails in [false, true] {
                let what = "\(leave) copy \(copyFails ? "fails" : "succeeds")"
                let w = try await Issue1221Window()
                defer { w.close() }
                w.context.mark()
                try await w.startCopy()
                try w.startLeave(leave)
                try w.answer(.save)
                #expect(w.controller.annotateViews.busy?.action != .copy, "\(what): 存储 ended the copy at once (#1222: the save is busy now)")
                try await waitUntil("\(what): saved and left", timeout: .seconds(60)) { !w.controller.session.isAnnotating }
                #expect(w.ui.saved.count == 1)
                try await w.finish(copyFails ? .failure(.encodeFailed) : .success(try issue1221Image()))
                #expect(w.writes == 0 && w.clipboardMarker == "before", "\(what): nothing written")
                #expect(w.hud == nil && w.shownHUDs.isEmpty && w.ui.failures.isEmpty, "\(what): no ✓, no alert")
            }
        }
    }

    /// F1: the save that 存储 started fails: the window stays in Annotate with the button at rest; the dropped copy is not
    /// resumed and its late result does nothing; a new copy works.
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1FailedSaveLeavesCopyAvailable() async throws {
        for leave in Issue1221Leave.allCases {
            let w = try await Issue1221Window()
            defer { w.close() }
            w.context.mark()
            try await w.startCopy()
            let source = try #require(w.controller.session.annotateMode?.fileURL)
            try FileManager.default.removeItem(at: source)
            try w.startLeave(leave)
            try w.answer(.save)
            try await waitUntil("\(leave): save failed", timeout: .seconds(60)) { w.ui.failures.count == 1 }
            #expect(w.ui.failures == [.sourceMissing], "\(leave): only the save's own alert")
            #expect(w.controller.session.isAnnotating && !w.busy, "\(leave): still in Annotate, not busy")
            #expect(try !w.spinner, "\(leave): the button is at rest")
            try await w.succeed()
            #expect(w.writes == 0 && w.hud == nil && w.ui.failures.count == 1, "\(leave): the late copy did nothing")
            try await w.expectCopyWorksAgain(renders: 2, "\(leave)")
        }
    }

    /// F1: a copy that fails while the prompt is open holds its alert: 取消 shows it then; 不存储 and 存储 drop it.
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1FailureUnderAnOpenPromptWaitsForTheAnswer() async throws {
        for leave in Issue1221Leave.allCases {
            for choice in [AnnotateLeaveChoice.cancel, .discard, .save] {
                let what = "\(leave) → \(choice)"
                let w = try await Issue1221Window()
                defer { w.close() }
                w.context.mark()
                try await w.startCopy()
                try w.startLeave(leave)
                try await w.finish(.failure(.accessLost))
                #expect(w.ui.failures.isEmpty, "\(what): no alert over the open prompt")
                #expect(!w.busy && w.hud == nil, "\(what): the copy ended, never ✓")
                try w.answer(choice)
                if choice == .cancel {
                    #expect(w.ui.failures == [.accessLost], "\(what): the held alert shows after 取消")
                    #expect(w.ui.spinnerAtFailure.last == false && w.ui.hudAtFailure.last == false)
                    #expect(w.controller.session.isAnnotating)
                    try await w.expectCopyWorksAgain(renders: 2, what)
                } else {
                    try await waitUntil("\(what): left", timeout: .seconds(60)) { !w.controller.session.isAnnotating }
                    #expect(w.ui.failures.isEmpty, "\(what): the held alert is dropped when the answer leaves")
                    w.clock.advance(2)
                    #expect(w.ui.failures.isEmpty)
                }
            }
        }
    }

    /// F1: while the prompt is unanswered the copy goes on, and a success writes and shows ✓ after 取消.
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1UnansweredPromptLetsTheCopyGoOn() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.context.mark()
        try await w.startCopy()
        try w.startLeave(.close)
        #expect(w.busy && w.render.cancelled == 0, "the copy goes on while the prompt is open")
        try w.answer(.cancel)
        #expect(w.busy, "取消 lets it finish")
        try await w.succeed()
        #expect(w.writes == 1 && w.hud != nil && w.ui.failures.isEmpty)
    }

    /// M1: a copy that succeeds while the expired HUD is still fading removes it at once: exactly one HUD, with its full
    /// 1.2 s; the old fade's end cannot remove the new one. Leaving or a failure during a fade removes it too.
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1NewHUDRemovesAFadingOne() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        try await w.startCopy()
        try await w.succeed()
        let first = try #require(w.hud)
        w.clock.advance(1.2)
        #expect(w.hud == nil && first.superview != nil, "the first HUD is fading")
        try await w.startCopy(renders: 2)
        try await w.succeed()
        let second = try #require(w.hud)
        #expect(first.superview == nil, "the fading HUD went at once")
        #expect(w.shownHUDs.filter { $0.superview != nil }.map(ObjectIdentifier.init) == [ObjectIdentifier(second)],
                "exactly one HUD view")
        try await Task.sleep(for: .milliseconds(400)) // past the old fade's 0.15 s
        #expect(second.superview != nil && w.hud === second, "the old fade's end did not remove the new HUD")
        w.clock.advance(1.19)
        #expect(w.hud === second, "the new HUD keeps its full 1.2 s")
        w.clock.advance(0.02)
        #expect(w.hud == nil)
        // A failure during a fade removes it.
        try await w.startCopy(renders: 3)
        try await w.succeed()
        let third = try #require(w.hud)
        w.clock.advance(1.2)
        #expect(third.superview != nil, "fading")
        try await w.startCopy(renders: 4)
        try await w.finish(.failure(.encodeFailed))
        try await issue1221Bounded("failure alert") { w.ui.failures.count == 1 }
        #expect(w.ui.hudAtFailure.last == false && third.superview == nil, "a failure removes the fading HUD first")
        // Leaving during a fade removes it.
        try await w.startCopy(renders: 5)
        try await w.succeed()
        let fourth = try #require(w.hud)
        w.clock.advance(1.2)
        #expect(fourth.superview != nil, "fading")
        w.controller.leaveAnnotateMode(.escape, proceed: {})
        #expect(!w.controller.session.isAnnotating && fourth.superview == nil, "leaving removes the fading HUD")
    }

    /// M2: the render observes cancellation when the operation ends early (close, image change, leave, 存储); a finished
    /// copy is never cancelled.
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1EarlyEndCancelsTheRender() async throws {
        for end in ["close", "change image", "leave", "save"] {
            let w = try await Issue1221Window()
            defer { w.close() }
            if end != "leave" { w.context.mark() }
            try await w.startCopy()
            switch end {
            case "close":
                w.ui.answer = .discard
                let window = try #require(w.controller.window)
                #expect(w.controller.windowShouldClose(window))
                window.close()
            case "change image":
                w.ui.answer = .discard
                var retried = false
                _ = w.controller.annotateAllowsImageChange { retried = true }
                #expect(retried)
            case "leave":
                w.controller.leaveAnnotateMode(.escape, proceed: {})
                #expect(!w.controller.session.isAnnotating)
            default:
                try w.startLeave(.close)
                try w.answer(.save)
            }
            try await issue1221Bounded("\(end): render cancelled") { w.render.cancelled == 1 }
            #expect((end == "save" ? w.controller.annotateViews.busy?.action != .copy : !w.busy), "\(end): the copy ended (#1222: a save it led to is busy)")
            try await w.succeed()
            #expect(w.writes == 0 && w.ui.failures.isEmpty && w.hud == nil, "\(end): a cancelled render shows nothing")
        }
        // A finished copy is not cancelled, not even by leaving afterwards.
        let w = try await Issue1221Window()
        defer { w.close() }
        try await w.startCopy()
        try await w.succeed()
        w.controller.leaveAnnotateMode(.escape, proceed: {})
        try await Task.sleep(for: .milliseconds(50))
        #expect(w.render.cancelled == 0 && w.writes == 1, "a finished copy is never cancelled")
    }
}

/// fix1 M3: the text system's Copy while an image copy runs. It writes `.general`, so this suite saves that
/// pasteboard's items and puts them back afterwards.
@MainActor @Suite(.serialized) struct Issue1221Fix1TextCopyTests {
    @Test(.timeLimit(.minutes(3))) func issue1221Fix1CommandCCopiesTheSelectedTextWhileCopying() async throws {
        let general = NSPasteboard.general
        let previous: [[(NSPasteboard.PasteboardType, Data)]] = (general.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        defer {
            general.clearContents()
            general.writeObjects(previous.map { pairs in
                let item = NSPasteboardItem()
                for (type, data) in pairs { item.setData(data, forType: type) }
                return item
            })
        }
        general.clearContents()
        general.setString("general before", forType: .string)

        let w = try await Issue1221Window()
        defer { w.close() }
        try w.clickCopy()
        try await w.waitForRender()
        try w.context.key("t", code: 17)
        try w.context.click(CGPoint(x: 600, y: 400))
        try w.context.type("abcd")
        let editor = try #require(w.controller.window?.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        // Edit › Copy: the menu item's nil-targeted copy: travels the responder chain from the first responder.
        func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        let copy = NSSelectorFromString("copy:")
        let main = try #require(NSApp.mainMenu)
        let item = try #require(all(main).first { $0.action == copy }, "Edit › Copy")
        let responder = try #require(w.controller.window?.firstResponder)
        #expect(responder === editor && responder.tryToPerform(copy, with: item), "the text view took Copy")
        #expect(general.string(forType: .string) == "bc", "exactly the selected text is on the clipboard")
        #expect(w.busy && w.writes == 0, "the image copy is still running and untouched")
        try w.context.escape()
        try await w.succeed()
        #expect(w.writes == 1 && w.hud != nil && w.clipboardHasImage, "the image copy finished afterwards")
        #expect(general.string(forType: .string) == "bc", "the image copy wrote its own pasteboard, not the text's")
    }
}
