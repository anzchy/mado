import AppKit
import Testing
import MadoApplication

@MainActor private final class Table1254Board: TextPasteboardWriting {
    var changeCount = 1
    var text: String?
    func copy(_ text: String) -> Bool { self.text = text; changeCount += 1; return true }
    func userCopies(_ text: String) { self.text = text; changeCount += 1 }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254TestPasteboardCountsOwnAndUserWrites() {
    let board = Table1254Board()
    #expect(board.changeCount == 1)
    board.userCopies("from another app")
    #expect(board.changeCount == 2)
    #expect(board.copy("recognised text"))
    #expect(board.changeCount == 3)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1254TableEntrySnapshotsBeforeReadAndAfterEarlierCopies() async throws {
    for source in ["bar-selection", "thumbnail-action", "text-panel-action"] {
        let rig = Rig878Run()
        defer { rig.close() }
        let sender = CaptureTableSender(store: rig.store, wake: { _ in })
        sender.post = {}
        sender.after = { _, _ in }
        let board = Table1254Board()
        if source == "thumbnail-action" { #expect(board.copy("thumbnail image")) }
        if source == "text-panel-action" { #expect(board.copy("earlier recognised text")) }
        // This is the synchronous selection-completed or table-action boundary used by the helper.
        let entry = CaptureTableEntry { board.changeCount }
        let expected = board.changeCount
        await Task.yield() // The bar can still be reading the screen or Mado can still be processing the table.
        board.userCopies("copied during table recognition")
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        #expect(await entry.send(Data([1]), visibleFrame: frame, via: sender) == nil)
        #expect(sender.heldImage?.clipboardCount == expected, "\(source) keeps the entry count")
        #expect(board.changeCount == expected + 1)
    }
}

// The count belongs to the image Mado received. The table callback may arrive after another copy or image.
@MainActor @Test(.timeLimit(.minutes(3)))
func issue1254TableTextOnlyKeepsEachEntrysOriginalClipboardCount() async throws {
    _ = NSApplication.shared
    for source in ["bar", "thumbnail", "text-panel"] {
        for userChanged in [false, true] {
            let rig = Rig878Run()
            defer { rig.close() }
            let sender = CaptureTableSender(store: rig.store, wake: { _ in })
            sender.post = {}
            sender.after = { _, _ in }
            let board = Table1254Board()
            // A thumbnail or text-panel action follows Mado's own image copy. Its count is taken now.
            if source != "bar" { board.userCopies("image") }
            let capturedCount = board.changeCount
            let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
            #expect(await sender.sendImage(Data([1]), visibleFrame: frame, clipboardCount: capturedCount) == nil)
            let nonce = try #require(rig.store.held?.request.nonce)
            if userChanged { board.userCopies("user's newer copy") }
            let region = try #require(sender.takeForTextOnly(claim: nonce))
            var now: TimeInterval = 20
            var delay: TimeInterval?
            let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
                TextRecognitionResult(text: "table text", characterCount: 10, engine: .onDevice, isEmpty: false)
            }, pasteboard: board, scheduleWorking: { seconds, _ in delay = seconds }, announce: { _ in })
            presenter.continuousTime = { now }
            let ticket = presenter.ticket(visibleFrame: region.visibleFrame, clipboardCount: region.clipboardCount)
            #expect(delay == 0.5, "the table callback starts the working clock")
            now = 20.1
            let task = try #require(await presenter.recognise(ticket: ticket,
                read: { (region.png, region.visibleFrame) }, useCloud: false))
            await task.value
            if userChanged {
                #expect(board.text == "user's newer copy", "\(source) must preserve the user's clipboard")
                let notice = try #require(presenter.overlay.noticeView)
                #expect(notice.messageLabel.stringValue.contains("Not copied"))
                notice.onOpen?()
                #expect(presenter.overlay.panelView?.textView.string == "table text")
            } else {
                #expect(board.text == "table text", "\(source) may copy when the count is unchanged")
            }
            presenter.dismiss()
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1254NewerTableRegionDoesNotReplaceOlderClipboardCount() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    let sender = CaptureTableSender(store: rig.store, wake: { _ in })
    sender.post = {}
    sender.after = { _, _ in }
    var accepted: UUID?
    sender.currentRun = { accepted }
    let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    #expect(await sender.sendImage(Data([1]), visibleFrame: frame, clipboardCount: 7) == nil)
    accepted = try #require(rig.store.held?.request.nonce)
    #expect(await sender.sendImage(Data([2]), visibleFrame: frame, clipboardCount: 11) == nil)
    let newer = try #require(rig.store.held?.request.nonce)
    #expect(sender.takeForTextOnly(claim: accepted)?.clipboardCount == 7)
    #expect(sender.takeForTextOnly(claim: newer)?.clipboardCount == 11)
}
