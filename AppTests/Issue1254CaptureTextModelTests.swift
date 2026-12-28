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

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254ChangedClipboardKeepsResultForManualCopy() async {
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

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254WorkingClockAndCancelLeaveClipboardAlone() async {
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

private actor Capture1254FallbackGate {
    private var entered = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    func pause() async {
        entered = true
        waiting?.resume(); waiting = nil
        await withCheckedContinuation { release = $0 }
    }
    func waitEntered() async {
        if entered { return }
        await withCheckedContinuation { waiting = $0 }
    }
    func open() { release?.resume(); release = nil }
}

private actor Capture1254FallbackCalls {
    private var count = 0
    func add() { count += 1 }
    func read() -> Int { count }
}

@Test(.timeLimit(.minutes(2))) func issue1254CancelBeforeFallbackNeverStartsOnDevice() async {
    let gate = Capture1254FallbackGate()
    let calls = Capture1254FallbackCalls()
    let client = CaptureCloudTextClient(store: nil, mayUseCloud: { false }, wake: {},
        postRequest: {}, postWithdraw: {}, now: Date.init, continuousTime: { 0 }, poll: {})
    let sender = CaptureTextSender(client: client, onDevice: { _ in
        await calls.add()
        return TextRecognitionResult(text: "late", characterCount: 4, engine: .onDevice, isEmpty: false)
    })
    let task = Task {
        try await sender.recognise(Data([1]), selectedAt: 0, observeAsking: { _ in await gate.pause() })
    }
    await gate.waitEntered()
    task.cancel()
    await gate.open()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await calls.read() == 0)
}
