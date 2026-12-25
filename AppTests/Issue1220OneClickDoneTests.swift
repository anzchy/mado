import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1220 (P7-11, EDIT-07; spec #1218): one click on 完成 applies a pending crop and goes on into the existing unsaved
// prompt (owner 「#1204 选择 C」). Matrix tests-20261225-i1220.md cases 4.1–4.13; groups A–E each open one window at
// page 39's size, so overlay drags map to image pixels as in Issue693RedactionCropTests.

private let undoAction = NSSelectorFromString("undo:")
private let redoAction = NSSelectorFromString("redo:")

/// The flatten held until the test lets it go, so a save stays in flight (a copy of Issue690FlattenGate, which is
/// private to its file). Calls the real flattener.
private final class Issue1220FlattenGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var calls = 0
    var entered: Int { lock.withLock { calls } }
    func open() { release.signal() }
    var flatten: @Sendable (CGImage, Int, [AnnotationMark], CGRect?) throws -> CGImage {
        { [self] image, orientation, marks, crop in
            lock.withLock { calls += 1 }
            _ = release.wait(timeout: .now() + 15)
            return try AnnotationFlattener.flatten(image, orientation: orientation, marks: marks, crop: crop)
        }
    }
}

/// What a refused click must leave untouched (law a).
private struct Issue1220Snapshot: Equatable {
    let crop: CGRect?, pendingCrop: CGRect?, marks: [AnnotationMark], canUndo: Bool, asked: [AnnotateLeaveReason]
    let annotating: Bool
    @MainActor init(_ context: Issue690Context) {
        crop = context.crop()
        pendingCrop = context.pendingCrop()
        marks = context.marks()
        canUndo = context.controller.session.annotateMode?.document.canUndo ?? false
        asked = context.ui.asked
        annotating = context.controller.session.isAnnotating
    }
}

/// What a refused 完成 must leave untouched with the text editor open (fix1 F1).
private struct Issue1220EditorSnapshot: Equatable {
    let base: Issue1220Snapshot, editing: Bool, editorText: String?, editingMark: Int?
    @MainActor init(_ context: Issue690Context) throws {
        base = Issue1220Snapshot(context)
        let overlay = try context.overlay()
        editing = overlay.isEditingText
        editorText = overlay.textEditor?.stringValue
        editingMark = overlay.editingMark
    }
}

extension Issue690Context {
    func done() throws { try strip().button(.done).performClick(nil) }
}

@MainActor @Suite(.serialized) struct Issue1220OneClickDoneTests {
    /// A: 4.1 one click applies and asks once; 4.2 取消 keeps the crop as one undo step; 4.3 the next 完成 asks again.
    @Test(.timeLimit(.minutes(3))) func issue1220DoneWithPendingCropAsksOnceThenCancelKeepsUndoableCrop() async throws {
        let context = try await Issue690Context(size: page39Size)
        defer { context.close() }
        let controller = try await context.open()
        controller.enterAnnotateMode()
        context.ui.answer = nil
        try context.key("c", code: 8)
        let p = try #require(context.expectedCrop(CGPoint(x: 400, y: 200), CGPoint(x: 500, y: 300)))
        try context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        #expect(context.pendingCrop() == p && context.crop() == nil)
        // 4.1
        try context.done()
        #expect(context.crop() == p, "完成 applied the pending crop")
        #expect(context.pendingCrop() == nil)
        #expect(context.ui.asked == [.escape], "and went on into the unsaved prompt in the same click")
        #expect(context.ui.pending != nil)
        #expect(controller.session.isAnnotating, "the prompt is still open")
        // 4.2
        context.ui.pending?(.cancel)
        #expect(controller.session.isAnnotating && context.crop() == p, "取消 stays with the crop applied")
        #expect(controller.canvas.tryToPerform(undoAction, with: nil))
        #expect(context.crop() == nil, "one undo restores the crop before the click")
        #expect(controller.session.annotateMode?.document.canUndo == false, "the click was exactly one undo step")
        #expect(controller.canvas.tryToPerform(redoAction, with: nil))
        #expect(context.crop() == p)
        // 4.3
        context.ui.answer = .cancel
        try context.done()
        #expect(context.ui.asked == [.escape, .escape], "after 取消 the next 完成 asks again")
        #expect(controller.session.isAnnotating && context.crop() == p)
    }

    /// B: 4.4 the window's real alert → 存储 writes a copy at the cropped size, then leaves; 4.5 → 不存储 writes nothing.
    @Test(.timeLimit(.minutes(3))) func issue1220DoneThenSaveOrDiscard() async throws {
        let context = try await Issue690Context(size: page39Size)
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        controller.enterAnnotateMode()
        try context.key("c", code: 8)
        try context.drag(from: CGPoint(x: 380, y: 180), to: CGPoint(x: 700, y: 600))
        let p = try #require(context.pendingCrop())
        // 4.4
        try context.done()
        #expect(context.alerts.count == 1, "one click, one alert")
        #expect(context.crop() == p)
        context.answerAlert(.save)
        try await waitUntil("left after 存储", timeout: .seconds(60)) { !controller.session.isAnnotating }
        #expect(context.exists("a-annotated.png"))
        let copy = try issue690Image(context.file("a-annotated.png"))
        #expect(copy.width == Int(p.width) && copy.height == Int(p.height), "\(copy.width)×\(copy.height) vs \(p)")
        #expect(context.alerts.count == 1)
        // 4.5
        let before = try context.names()
        controller.enterAnnotateMode()
        try context.key("c", code: 8)
        try context.drag(from: CGPoint(x: 380, y: 180), to: CGPoint(x: 700, y: 600))
        #expect(context.pendingCrop() != nil)
        try context.done()
        #expect(context.alerts.count == 2)
        context.answerAlert(.discard)
        #expect(!controller.session.isAnnotating, "不存储 leaves")
        #expect(try context.names() == before, "and writes nothing")
    }

    /// C: 4.6 Esc and Return keep their behaviour; 4.7 a pending crop equal to the applied one and 4.8 a whole-image
    /// crop still leave in one click.
    @Test(.timeLimit(.minutes(3))) func issue1220EscReturnAndEqualOrWholeImageCrop() async throws {
        let context = try await Issue690Context(size: page39Size)
        defer { context.close() }
        let controller = try await context.open()
        controller.enterAnnotateMode()
        context.ui.answer = .cancel
        try context.key("c", code: 8)
        let p = try #require(context.expectedCrop(CGPoint(x: 400, y: 200), CGPoint(x: 500, y: 300)))
        // 4.6
        try context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        try context.escape()
        #expect(context.pendingCrop() == nil && context.crop() == nil)
        #expect(context.ui.asked.isEmpty && controller.session.isAnnotating, "Esc drops the proposal, no prompt")
        try context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        try context.returnKey()
        #expect(context.crop() == p && context.pendingCrop() == nil)
        #expect(context.ui.asked.isEmpty && controller.session.isAnnotating, "Return only applies")
        // 4.7
        try context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        // A drag inside the applied crop does not propose one; the equal proposal is set directly.
        controller.session.setPendingCrop(p)
        #expect(context.pendingCrop() == p)
        context.ui.answer = .discard
        try context.done()
        #expect(!controller.session.isAnnotating, "the same crop again: one click leaves")
        #expect(context.ui.asked == [.escape], "one prompt, for the unsaved crop")
        // 4.8
        controller.enterAnnotateMode()
        try context.key("c", code: 8)
        controller.session.setPendingCrop(CGRect(origin: .zero, size: page39Size))
        #expect(context.pendingCrop() != nil)
        let asked = context.ui.asked.count
        try context.done()
        #expect(!controller.session.isAnnotating, "a whole-image crop: one click leaves")
        #expect(context.ui.asked.count - asked <= 1)
    }

    /// D: 4.9 no pending crop is unchanged; 4.10 typing is committed first; 4.13 a key equivalent leaves no strip
    /// button highlighted.
    @Test(.timeLimit(.minutes(3))) func issue1220DoneWithoutPendingCropOrWhileTyping() async throws {
        let context = try await Issue690Context(size: page39Size)
        defer { context.close() }
        let controller = try await context.open()
        // 4.9
        controller.enterAnnotateMode()
        try context.done()
        #expect(!controller.session.isAnnotating && context.ui.asked.isEmpty, "clean: leaves without a prompt")
        controller.enterAnnotateMode()
        try context.key("r", code: 15)
        try context.drag(from: CGPoint(x: 400, y: 500), to: CGPoint(x: 500, y: 600))
        context.ui.answer = .cancel
        try context.done()
        #expect(context.ui.asked == [.escape] && controller.session.isAnnotating, "dirty: asks once")
        #expect(context.marks().count == 1)
        // 4.10
        try context.key("t", code: 17)
        try context.click(CGPoint(x: 600, y: 400))
        #expect(try context.overlay().isEditingText)
        try context.type("Hi")
        try context.done()
        #expect(context.marks().contains { $0.text == "Hi" }, "the text was committed first")
        #expect(try !context.overlay().isEditingText)
        #expect(context.ui.asked == [.escape, .escape], "this click asked once")
        // 4.13
        let strip = try context.strip()
        let count = context.marks().count
        try context.key("z", code: 6, modifiers: [.command])
        #expect(context.marks().count == count - 1, "⌘Z reached Undo")
        for item in AnnotateStripItem.allCases { #expect(!strip.button(item).isHighlighted, "⌘Z: \(item)") }
        try context.key("Z", code: 6, modifiers: [.command, .shift])
        #expect(context.marks().count == count, "⇧⌘Z reached Redo")
        for item in AnnotateStripItem.allCases { #expect(!strip.button(item).isHighlighted, "⇧⌘Z: \(item)") }
    }

    /// E: 4.11 refused while a leave is pending and 4.12 while a save is in flight: the click changes nothing (law a).
    @Test(.timeLimit(.minutes(3))) func issue1220DoneRefusedWhileLeaveOrSavePending() async throws {
        let context = try await Issue690Context(size: page39Size)
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.enterAnnotateMode()
        context.ui.answer = nil
        try context.key("r", code: 15)
        try context.drag(from: CGPoint(x: 400, y: 500), to: CGPoint(x: 500, y: 600))
        try context.key("c", code: 8)
        // 4.11
        #expect(!controller.windowShouldClose(window))
        #expect(context.ui.asked == [.closeWindow] && context.ui.pending != nil, "the close prompt is open")
        let b = try #require(context.expectedCrop(CGPoint(x: 600, y: 400), CGPoint(x: 700, y: 600)))
        controller.session.setPendingCrop(b)
        let held = Issue1220Snapshot(context)
        #expect(held.pendingCrop == b && held.crop == nil)
        try context.done()
        #expect(Issue1220Snapshot(context) == held, "refused while a leave is pending: nothing changed")
        context.ui.pending?(.cancel)
        context.ui.pending = nil
        context.ui.answer = .cancel
        try context.done()
        #expect(context.crop() == b && context.ui.asked.last == .escape, "the refusal came from the pending leave")
        // 4.12
        let gate = Issue1220FlattenGate()
        controller.annotateFlatten = gate.flatten
        controller.saveAnnotatedCopy()
        #expect(await issue690Eventually { gate.entered == 1 })
        #expect(controller.session.annotateMode?.isSaving == true)
        let c = try #require(context.expectedCrop(CGPoint(x: 400, y: 200), CGPoint(x: 500, y: 300)))
        controller.session.setPendingCrop(c)
        let saving = Issue1220Snapshot(context)
        #expect(saving.pendingCrop == c && saving.crop == b)
        try context.done()
        #expect(Issue1220Snapshot(context) == saving, "refused while a save is in flight: nothing changed")
        gate.open()
        #expect(await issue690Eventually { context.ui.saved.count == 1 })
    }
    /// F (fix1 F1): 完成 refused while a save is in flight, and while a leave prompt is open, with the text editor
    /// holding typed text: document, undo, the editor and its text, and the pending crop all unchanged. With nothing
    /// pending, 完成 commits the typed text and asks once.
    @Test(.timeLimit(.minutes(3))) func issue1220Fix1DoneRefusedKeepsTheOpenTextEditor() async throws {
        let context = try await Issue690Context(size: page39Size)
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.enterAnnotateMode()
        context.ui.answer = nil
        try context.key("r", code: 15)
        try context.drag(from: CGPoint(x: 400, y: 500), to: CGPoint(x: 500, y: 600))
        // While a save is in flight
        let gate = Issue1220FlattenGate()
        controller.annotateFlatten = gate.flatten
        controller.saveAnnotatedCopy()
        #expect(await issue690Eventually { gate.entered == 1 })
        try context.key("t", code: 17)
        try context.click(CGPoint(x: 600, y: 400))
        try context.type("Hi")
        // A pending crop needs the crop tool and typing the text tool (a tool change ends the other), so here the
        // pending crop is none and must stay none; E (4.12) holds a pending crop through a refused click.
        let saving = try Issue1220EditorSnapshot(context)
        #expect(saving.editing && saving.editorText == "Hi" && saving.base.pendingCrop == nil, "set up: \(saving)")
        try context.done()
        #expect(try Issue1220EditorSnapshot(context) == saving, "refused while saving: nothing changed")
        gate.open()
        #expect(await issue690Eventually { context.ui.saved.count == 1 })
        // While a leave prompt is open
        #expect(!controller.windowShouldClose(window))
        #expect(context.ui.asked.last == .closeWindow && context.ui.pending != nil, "the close prompt is open")
        try context.key("t", code: 17)
        try context.click(CGPoint(x: 300, y: 300))
        try context.type("Yo")
        let pending = try Issue1220EditorSnapshot(context)
        #expect(pending.editing && pending.editorText == "Yo", "set up: \(pending)")
        try context.done()
        #expect(try Issue1220EditorSnapshot(context) == pending, "refused while a leave is pending: nothing changed")
        context.ui.pending?(.cancel)
        context.ui.pending = nil
        // Nothing pending: committed, then one prompt
        context.ui.answer = .cancel
        let asked = context.ui.asked.count
        let marks = context.marks().count
        try context.done()
        #expect(context.marks().contains { $0.text == "Yo" } && context.marks().count == marks + 1, "committed first")
        #expect(try !context.overlay().isEditingText)
        #expect(context.ui.asked.count == asked + 1 && context.ui.asked.last == .escape, "asked once")
    }
}
