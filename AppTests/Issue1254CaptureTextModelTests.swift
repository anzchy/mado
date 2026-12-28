import AppKit
import Testing
import MadoApplication

@MainActor private final class Capture1254Board: TextPasteboardWriting {
    var changeCount = 1
    var text: String?
    func copy(_ text: String) -> Bool {
        self.text = text
        changeCount += 1
        return true
    }
}

@MainActor @Test func issue1254ChangedClipboardKeepsResultForManualCopy() async {
    let board = Capture1254Board()
    let model = RecogniseTextModel(recognise: { _ in
        TextRecognitionResult(text: "sample", characterCount: 6, engine: .onDevice, isEmpty: false)
    }, pasteboard: board, isCurrent: { _ in true }, captureSelectedAt: 1)
    let task = model.start(Data([1]), identity: UUID())
    board.changeCount = 2
    await task.value
    #expect(board.text == nil)
    #expect(model.notice == .notCopied(count: 6, engine: .onDevice))
    model.openPanel()
    #expect(model.panelText == "sample")
    model.copyEditedText()
    #expect(board.text == "sample")
}

@MainActor @Test func issue1254WorkingClockAndCancelLeaveClipboardAlone() async {
    let board = Capture1254Board()
    var now: TimeInterval = 10
    var tick: (@MainActor () -> Void)?
    let model = RecogniseTextModel(recognise: { _ in
        TextRecognitionResult(text: "late", characterCount: 4, engine: .cloud, isEmpty: false)
    }, pasteboard: board, isCurrent: { _ in true }, captureSelectedAt: 10,
        continuousTime: { now }, scheduleWorking: { _, action in tick = action })
    let task = model.start(Data([1]), identity: UUID())
    now = 10.5
    tick?()
    #expect(model.isWorking)
    model.cancelCapture()
    await task.value
    #expect(!model.isWorking)
    #expect(model.notice == nil)
    #expect(board.text == nil)
}
