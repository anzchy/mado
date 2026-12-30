import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1236 (P7-11, EDIT-07, EDIT-08): the shared departure prompt (an unsaved rotation, no unsaved marks) while the window
// is in Annotate Mode. 保存副本 that fails or whose panel is cancelled keeps the window in Annotate Mode as it was; a
// successful one leaves the mode and carries on. Real departure path; the save's result comes from the writer hook
// (failure), the panel seam (cancel) or the real write (success).

/// How the departure starts.
private enum Issue1236Leave: CaseIterable { case close, changeImage }

/// How 保存副本 ends without saving.
private enum Issue1236Unsaved: CaseIterable { case failed, cancelled }

@MainActor private final class Issue1236Window {
    let w: Issue1221Window
    var controller: CanvasWindowController { w.controller }
    var context: Issue690Context { w.context }
    var results: [SaveEditedCopyResult] = []
    var closes = 0
    var retries = 0
    private var observer: NSObjectProtocol?

    /// Annotate Mode with the arrow tool, over an unsaved quarter turn and no marks.
    init(grant: Bool = true) async throws {
        w = try await Issue1221Window(grant: grant)
        let controller = w.controller
        controller.editedCopyFeedback = { [weak self] in self?.results.append($0) }
        // Rotate is off in Annotate Mode: leave (nothing unsaved), rotate, enter again.
        controller.leaveAnnotateMode(.escape, proceed: {})
        try #require(!controller.session.isAnnotating)
        controller.rotate(.right, actionName: "Rotate Right")
        controller.enterAnnotateMode()
        try #require(controller.session.isAnnotating)
        controller.session.selectAnnotateTool(.arrow)
        controller.syncAnnotateUI()
        try #require(controller.editRecipeUnsaved)
        try #require(controller.session.annotateMode?.needsPrompt == false)
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                          object: controller.window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.closes += 1 }
        }
    }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        w.close()
    }

    /// Starts the departure; the shared prompt stays open.
    func startLeave(_ leave: Issue1236Leave) throws {
        w.ui.answer = nil
        w.ui.pending = nil
        switch leave {
        case .close:
            #expect(!controller.windowShouldClose(try #require(controller.window)), "the prompt holds the close")
        case .changeImage:
            controller.openInput([context.second])
        }
        #expect(w.ui.pending != nil, "\(leave): the shared prompt is open")
        #expect(controller.departureAlertShown)
    }

    func answer(_ choice: AnnotateLeaveChoice) throws {
        let reply = try #require(w.ui.pending)
        w.ui.pending = nil
        reply(choice)
    }

    /// The departure has ended (the copy's result reached the session and the prompt is gone).
    func waitForDepartureEnd(_ what: String) async throws {
        try await waitUntil("\(what): departure ended", timeout: .seconds(60)) {
            !self.controller.departureAlertShown && self.controller.editedCopyTask == nil
        }
    }

    /// A new copy starts, writes and shows ✓ (`renders` in all, counting dropped ones).
    func copyWorksAgain(renders: Int, _ what: String) async throws {
        let writesBefore = w.writes
        try w.clickCopy()
        try await w.waitForRender(renders)
        try await w.succeed()
        #expect(w.writes == writesBefore + 1 && w.hud != nil && !w.busy, "\(what): a new copy works")
    }

    func prepare(_ unsaved: Issue1236Unsaved) {
        switch unsaved {
        case .failed: controller.editedCopyWriterHook = { step, _ in if step == .move { throw ExportWriteError.diskFull } }
        case .cancelled: controller.editedCopyPanel = { _, _, _, _ in nil }
        }
    }
}

@MainActor @Suite(.serialized) struct Issue1236KeepAnnotateTests {
    /// AC 1, 2, 4: a failed save or a cancelled panel, for close and image change: still in Annotate Mode with the same
    /// tool, toolbar, rotation, zoom and focus, the prompt gone, the image and its edits kept; a copy works at once and a
    /// second leave asks again.
    @Test(.timeLimit(.minutes(5))) func issue1236UnsavedDepartureKeepsAnnotateMode() async throws {
        for unsaved in Issue1236Unsaved.allCases {
            for leave in Issue1236Leave.allCases {
                let what = "\(unsaved) \(leave)"
                let t = try await Issue1236Window(grant: unsaved == .failed)
                defer { t.close() }
                let controller = t.controller
                let window = try #require(controller.window)
                let responder = window.firstResponder, zoom = controller.session.zoomMode
                let strip = try t.context.strip()
                t.prepare(unsaved)
                try t.startLeave(leave)
                try t.answer(.save)
                try await t.waitForDepartureEnd(what)
                #expect(t.results == [unsaved == .failed ? .failed(.write(.diskFull)) : .cancelled], "\(what): \(t.results)")
                #expect(controller.session.isAnnotating, "\(what): still in Annotate Mode")
                #expect(controller.session.annotateMode?.tool == .arrow, "\(what): same tool")
                #expect(try t.context.strip() === strip && strip.superview != nil, "\(what): same toolbar")
                #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1), "\(what): rotation kept")
                #expect(controller.editSessionSnapshot?.isDirty == true, "\(what): the edit is still unsaved")
                #expect(controller.session.zoomMode == zoom, "\(what): same zoom")
                #expect(window.firstResponder === responder, "\(what): focus as before")
                #expect(issue1065Showing(t.context, t.context.first), "\(what): the image stayed")
                #expect(t.w.ui.pending == nil && !controller.departureAlertShown, "\(what): the prompt is gone")
                #expect(t.closes == 0, "\(what): the window stayed open")
                #expect(!t.context.exists("a-edited.png"), "\(what): nothing written")
                // A copy works again right away.
                try await t.copyWorksAgain(renders: 1, what)
                // A second leave asks again.
                try t.startLeave(leave)
                #expect(t.w.ui.asked.count == 2, "\(what): asked again")
                try t.answer(.cancel)
                try await t.waitForDepartureEnd("\(what) second")
                #expect(controller.session.isAnnotating, "\(what): 取消 keeps Annotate Mode")
            }
        }
    }

    /// AC 2: a copy running when 保存副本 was chosen stays dropped after the save failed; a new copy works.
    @Test(.timeLimit(.minutes(5))) func issue1236RunningCopyStaysDroppedAfterAFailedSave() async throws {
        for leave in Issue1236Leave.allCases {
            let what = "\(leave)"
            let t = try await Issue1236Window()
            defer { t.close() }
            t.prepare(.failed)
            try t.w.clickCopy()
            try await t.w.waitForRender(1)
            try t.startLeave(leave)
            try t.answer(.save)
            #expect(t.controller.annotateViews.busy?.action != .copy, "\(what): 保存副本 ended the copy at once")
            try await t.waitForDepartureEnd(what)
            #expect(t.controller.session.isAnnotating, "\(what): still in Annotate Mode")
            try await t.w.succeed()
            #expect(t.w.writes == 0 && t.w.hud == nil && t.w.clipboardMarker == "before", "\(what): the dropped copy did nothing")
            try await t.copyWorksAgain(renders: 2, what)
        }
    }

    /// AC 3: a successful save leaves Annotate Mode and carries on with the close or the image change.
    @Test(.timeLimit(.minutes(5))) func issue1236SuccessfulSaveLeavesAndCarriesOn() async throws {
        for leave in Issue1236Leave.allCases {
            let what = "\(leave)"
            let t = try await Issue1236Window()
            defer { t.close() }
            try t.startLeave(leave)
            try t.answer(.save)
            try await t.waitForDepartureEnd(what)
            #expect(t.context.exists("a-edited.png"), "\(what): the copy was written")
            #expect(!t.controller.session.isAnnotating, "\(what): Annotate Mode ended")
            switch leave {
            case .close:
                #expect(t.closes == 1, "\(what): the window closed")
            case .changeImage:
                try await waitUntil("b.png shown", timeout: .seconds(60)) {
                    t.controller.session.imageStatus == .showing && issue1065Showing(t.context, t.context.second)
                }
            }
        }
    }

    /// AC 4: 不保存 and 取消 behave as before: 不保存 leaves and carries on, 取消 keeps Annotate Mode and the edit.
    @Test(.timeLimit(.minutes(5))) func issue1236DiscardAndCancelAsBefore() async throws {
        for leave in Issue1236Leave.allCases {
            let what = "\(leave)"
            let t = try await Issue1236Window()
            defer { t.close() }
            try t.startLeave(leave)
            try t.answer(.cancel)
            try await t.waitForDepartureEnd("\(what) cancel")
            #expect(t.controller.session.isAnnotating && t.controller.editRecipeUnsaved, "\(what): 取消 keeps everything")
            try t.startLeave(leave)
            try t.answer(.discard)
            try await t.waitForDepartureEnd("\(what) discard")
            #expect(!t.controller.session.isAnnotating, "\(what): 不保存 leaves")
            #expect(!t.context.exists("a-edited.png"))
            switch leave {
            case .close: #expect(t.closes == 1, "\(what): the window closed")
            case .changeImage:
                try await waitUntil("b.png shown", timeout: .seconds(60)) {
                    t.controller.session.imageStatus == .showing && issue1065Showing(t.context, t.context.second)
                }
            }
        }
    }

    /// AC 5: while the departure's save runs no mark is drawn and no key, strip button or command changes the image or
    /// ends the mode; a second close or quit is refused. Then the save fails and the window is still in Annotate Mode.
    @Test(.timeLimit(.minutes(5))) func issue1236InputHeldWhileTheDepartureSaveRuns() async throws {
        for leave in Issue1236Leave.allCases {
            let what = "\(leave)"
            let t = try await Issue1236Window()
            defer { t.close() }
            let controller = t.controller
            let hold = Issue1065Hold()
            controller.editedCopyWriterHook = { step, _ in
                if step == .move {
                    await hold.wait()
                    throw ExportWriteError.diskFull
                }
            }
            try t.startLeave(leave)
            try t.answer(.save)
            try await waitUntil("\(what): departure save held", timeout: .seconds(30)) { await hold.entered }
            #expect(controller.session.isAnnotating, "\(what): Annotate Mode holds while the save runs")
            let marks = controller.session.annotateMode?.document.marks.count
            try t.context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
            #expect(controller.session.annotateMode?.document.marks.count == marks, "\(what): no mark drawn")
            try t.context.key("\u{1b}", code: 53)
            _ = controller.routeAnnotateEscape()
            try t.context.key("r", code: 15)
            try t.context.arrow(issue1065RightArrow)
            try t.context.strip().button(.done).performClick(nil)
            try t.context.strip().button(.rectangle).performClick(nil)
            #expect(controller.session.isAnnotating, "\(what): nothing ended the mode")
            #expect(controller.session.annotateMode?.tool == .arrow, "\(what): no tool change")
            controller.openInput([t.context.second])
            #expect(!controller.windowShouldClose(try #require(controller.window)), "\(what): a second close is refused")
            #expect(t.context.quit.shouldTerminate() == .terminateCancel, "\(what): quit is refused")
            #expect(t.w.ui.asked.count == 1, "\(what): never a second prompt")
            await hold.release()
            try await t.waitForDepartureEnd(what)
            #expect(controller.session.isAnnotating, "\(what): still in Annotate Mode after the failure")
            #expect(issue1065Showing(t.context, t.context.first), "\(what): the image never changed")
            #expect(t.closes == 0)
        }
    }
}
