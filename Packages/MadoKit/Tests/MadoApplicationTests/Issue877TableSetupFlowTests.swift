import Foundation
import Testing
import MadoCore
@testable import MadoApplication

// #877 WI-1: first-use guidance in the Recognise Table flow model (state 41 `setup` and `off`). With nothing set up,
// or with Allow Cloud Recognition off, nothing is sent; Set Up / Open Settings keeps the image in memory; only
// Continue Recognition goes on, and it runs every check again, consent included. The real TableRecognitionService
// runs underneath with the #869 fakes, so "sends nothing" is counted at the transport.

@MainActor private final class Clipboard877: TableClipboardWriting {
    func writeTable(html: String, tabSeparated: String) -> Bool { true }
}

/// Counts how often the run reads its image: the waiting image is read only when the run goes on to send.
private actor ImageReads877 {
    private(set) var count = 0
    func read() -> Data { count += 1; return makePNG869(4, 3) }
}

@MainActor private struct Rig877 {
    let settings: FakeTableSettings869
    let keys: FakeTableKeys869
    let transport = RecordingTransport869()
    let reads = ImageReads877()
    let flow: RecogniseTableFlow

    init(options: TableRecognitionOptions = .default869, keys: FakeTableKeys869 = FakeTableKeys869([:])) {
        let settings = FakeTableSettings869(options)
        self.settings = settings
        self.keys = keys
        flow = RecogniseTableFlow(settings: settings, credentials: keys, transport: transport, clipboard: Clipboard877(),
            recordConsent: { host in
                let current = await settings.options()
                await settings.set(TableRecognitionOptions(cloudEnabled: current.cloudEnabled, endpoint: current.endpoint,
                    consent: TableRecognitionConsentRecord(host: host, granted: true)))
            }, report: { _ in })
    }

    var image: @Sendable () async throws -> Data {
        let reads = self.reads
        return { await reads.read() }
    }

    func addKey() async { await keys.set("sk-test-ds-0001", for: .deepSeekDefault869) }
}

/// Lets queued work run, then checks that nothing moved on by itself.
private func idle877() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(30))
}

private func isResult877(_ state: RecogniseTableState) -> Bool {
    if case .result = state { return true }
    return false
}

// MARK: - Not configured (state 41 `setup`)

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877NoKeySetUpKeepsTheImageAndNothingGoesUntilContinue() async {
    let rig = Rig877()
    await rig.flow.start(image: rig.image).value
    #expect(rig.flow.state == .setupNeeded)
    #expect(rig.flow.isBusy, "the first-use dialog is up: a second run cannot start")
    #expect(rig.flow.beginSetup() == .connectService, "Set Up opens Settings › 截图 › 表格识别")
    #expect(rig.flow.state == .awaitingSetup(.connectService))
    #expect(rig.flow.isBusy)
    // The user sets up: the key is saved. Nothing goes by itself.
    await rig.addKey()
    await idle877()
    #expect(rig.flow.state == .awaitingSetup(.connectService), "no automatic upload after setup")
    #expect(await rig.transport.callCount == 0)
    #expect(await rig.reads.count == 0, "the waiting image is not even read before Continue")
    // Continue Recognition: the waiting image goes, once.
    let resumed = rig.flow.continueRecognition()
    #expect(resumed != nil)
    await resumed?.value
    #expect(isResult877(rig.flow.state), "\(rig.flow.state)")
    #expect(await rig.transport.callCount == 1)
    #expect(await rig.reads.count == 1, "the image waiting from before setup is the one sent")
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877ContinueStillAsksConsentForAHostWithoutIt() async {
    let rig = Rig877(options: .options869(consentHost: nil))
    await rig.flow.start(image: rig.image).value
    #expect(rig.flow.state == .setupNeeded)
    #expect(rig.flow.beginSetup() == .connectService)
    await rig.addKey()
    await rig.flow.continueRecognition()?.value
    #expect(rig.flow.state == .consent(host: "api.deepseek.com"), "the consent dialog still applies")
    #expect(await rig.transport.callCount == 0)
    #expect(await rig.reads.count == 0)
    await rig.flow.answerConsent(true)?.value
    #expect(isResult877(rig.flow.state), "\(rig.flow.state)")
    #expect(await rig.transport.callCount == 1)
    #expect(await rig.reads.count == 1)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877DecliningConsentAfterContinueSendsNothing() async {
    let rig = Rig877(options: .options869(consentHost: nil))
    await rig.flow.start(image: rig.image).value
    rig.flow.beginSetup()
    await rig.addKey()
    await rig.flow.continueRecognition()?.value
    #expect(rig.flow.answerConsent(false) == nil)
    #expect(rig.flow.state == .idle)
    #expect(await rig.transport.callCount == 0)
    #expect(await rig.settings.options().consent == nil)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877ContinueWhileStillNotSetUpAsksAgainAndSendsNothing() async {
    let rig = Rig877()
    await rig.flow.start(image: rig.image).value
    rig.flow.beginSetup()
    await rig.flow.continueRecognition()?.value
    #expect(rig.flow.state == .setupNeeded, "still no key: the first-use dialog again")
    #expect(await rig.transport.callCount == 0)
    // The image still waits: Set Up, save the key, Continue.
    #expect(rig.flow.beginSetup() == .connectService)
    await rig.addKey()
    await rig.flow.continueRecognition()?.value
    #expect(isResult877(rig.flow.state), "\(rig.flow.state)")
    #expect(await rig.transport.callCount == 1)
    #expect(await rig.reads.count == 1)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877AKeyRemovedJustBeforeSendingAlsoWaitsForSetup() async {
    // The checks pass and consent is asked; the key goes while the dialog is up. The service refuses before sending,
    // and the run offers setup with its image still waiting.
    let rig = Rig877(options: .options869(consentHost: nil), keys: FakeTableKeys869())
    await rig.flow.start(image: rig.image).value
    #expect(rig.flow.state == .consent(host: "api.deepseek.com"))
    await rig.keys.set(nil, for: .deepSeekDefault869)
    await rig.flow.answerConsent(true)?.value
    #expect(rig.flow.state == .setupNeeded)
    #expect(await rig.transport.callCount == 0)
    #expect(rig.flow.beginSetup() == .connectService)
    await rig.addKey()
    await idle877()
    #expect(await rig.transport.callCount == 0)
    await rig.flow.continueRecognition()?.value
    #expect(isResult877(rig.flow.state), "consent was recorded before: \(rig.flow.state)")
    #expect(await rig.transport.callCount == 1)
}

// MARK: - Allow Cloud Recognition off (state 41 `off`)

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877SwitchOffOpenSettingsWaitsAndContinueSendsOnlyOnClick() async {
    let rig = Rig877(options: .options869(enabled: false), keys: FakeTableKeys869())
    await rig.flow.start(image: rig.image).value
    #expect(rig.flow.state == .cloudOff)
    #expect(rig.flow.isBusy)
    #expect(rig.flow.beginSetup() == .turnOnCloudRecognition, "Open Settings opens the 云识别 group")
    #expect(rig.flow.state == .awaitingSetup(.turnOnCloudRecognition))
    await rig.settings.set(.options869())
    await idle877()
    #expect(rig.flow.state == .awaitingSetup(.turnOnCloudRecognition))
    #expect(await rig.transport.callCount == 0)
    #expect(await rig.reads.count == 0)
    await rig.flow.continueRecognition()?.value
    #expect(isResult877(rig.flow.state), "\(rig.flow.state)")
    #expect(await rig.transport.callCount == 1)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877ContinueWithTheSwitchStillOffSendsNothing() async {
    let rig = Rig877(options: .options869(enabled: false), keys: FakeTableKeys869())
    await rig.flow.start(image: rig.image).value
    rig.flow.beginSetup()
    await rig.flow.continueRecognition()?.value
    #expect(rig.flow.state == .cloudOff)
    #expect(await rig.transport.callCount == 0)
    // Switch on but no key: the next thing to set up is the service.
    await rig.settings.set(.options869())
    await rig.keys.set(nil, for: .deepSeekDefault869)
    rig.flow.beginSetup()
    await rig.flow.continueRecognition()?.value
    #expect(rig.flow.state == .setupNeeded)
    #expect(await rig.transport.callCount == 0)
}

// MARK: - Cancel, close, and the other states

@MainActor @Test(.timeLimit(.minutes(2)), arguments: ["setup", "off", "awaiting setup", "awaiting off"])
func issue877CancelDropsTheWaitingImageAndSendsNothing(_ at: String) async {
    let off = at.hasSuffix("off")
    let rig = Rig877(options: .options869(enabled: !off), keys: off ? FakeTableKeys869() : FakeTableKeys869([:]))
    await rig.flow.start(image: rig.image).value
    if at.hasPrefix("awaiting") { #expect(rig.flow.beginSetup() != nil, "\(at)") }
    rig.flow.cancel()
    #expect(rig.flow.state == .idle, "\(at)")
    #expect(!rig.flow.isBusy, "\(at)")
    // Set up afterwards: nothing is waiting any more.
    await rig.settings.set(.options869())
    await rig.addKey()
    #expect(rig.flow.continueRecognition() == nil, "\(at)")
    #expect(rig.flow.beginSetup() == nil, "\(at)")
    await idle877()
    #expect(await rig.transport.callCount == 0, "\(at)")
    #expect(await rig.reads.count == 0, "\(at)")
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877CloseWhileAwaitingSetupLeavesNothingWaiting() async {
    let rig = Rig877()
    await rig.flow.start(image: rig.image).value
    rig.flow.beginSetup()
    rig.flow.close()
    #expect(rig.flow.state == .idle)
    await rig.addKey()
    #expect(rig.flow.continueRecognition() == nil)
    #expect(await rig.transport.callCount == 0)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877SetUpAndContinueDoNothingOutsideTheFirstUseDialogs() async {
    let rig = Rig877(keys: FakeTableKeys869())
    #expect(rig.flow.beginSetup() == nil, "idle")
    #expect(rig.flow.continueRecognition() == nil, "idle")
    await rig.flow.start(image: rig.image).value
    #expect(isResult877(rig.flow.state))
    #expect(rig.flow.beginSetup() == nil, "result")
    #expect(rig.flow.continueRecognition() == nil, "result")
    // Set Up then Set Up again: the second does nothing.
    let unset = Rig877()
    await unset.flow.start(image: unset.image).value
    #expect(unset.flow.continueRecognition() == nil, "Continue comes only after Set Up")
    #expect(unset.flow.state == .setupNeeded)
    #expect(unset.flow.beginSetup() == .connectService)
    #expect(unset.flow.beginSetup() == nil)
    #expect(await unset.transport.callCount == 0)
}

// MARK: - The setup check on its own (the capture shortcut path asks it before the region selection, #878)

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877SetupStepNamesWhatToSetUpBeforeAnyImage() async {
    let whitespace = FakeTableKeys869([.deepSeekDefault869: "  \n"])
    let cases: [(String, TableRecognitionOptions, FakeTableKeys869, TableRecognitionSetupStep?)] = [
        ("switch off, no key", .options869(enabled: false), FakeTableKeys869([:]), .turnOnCloudRecognition),
        ("switch off, key", .options869(enabled: false), FakeTableKeys869(), .turnOnCloudRecognition),
        ("no key", .options869(), FakeTableKeys869([:]), .connectService),
        ("blank key", .options869(), whitespace, .connectService),
        ("no endpoint", .options869(endpoint: nil), FakeTableKeys869(), .connectService),
        ("unusable custom address", .options869(endpoint: .custom869("")), FakeTableKeys869([.custom869(""): "sk-1"]),
         .connectService),
        ("ready, consent given", .options869(), FakeTableKeys869(), nil),
        ("ready, consent not asked yet", .options869(consentHost: nil), FakeTableKeys869(), nil),
    ]
    for (name, options, keys, expected) in cases {
        let step = await RecogniseTableFlow.setupStep(settings: FakeTableSettings869(options), credentials: keys)
        #expect(step == expected, "\(name)")
    }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue877WithTheSwitchOffTheKeychainIsNotRead() async {
    // #878 asks before every region selection: with Cloud Recognition off there is nothing to read a key for.
    let keys = FakeTableKeys869()
    #expect(await RecogniseTableFlow.setupStep(settings: FakeTableSettings869(.options869(enabled: false)),
                                               credentials: keys) == .turnOnCloudRecognition)
    #expect(await keys.readCount == 0)
    let rig = Rig877(options: .options869(enabled: false), keys: FakeTableKeys869())
    await rig.flow.start(image: rig.image).value
    #expect(rig.flow.state == .cloudOff)
    #expect(await rig.keys.readCount == 0)
    // Switched on, the key is read once per check.
    #expect(await RecogniseTableFlow.setupStep(settings: FakeTableSettings869(.options869()), credentials: keys) == nil)
    #expect(await keys.readCount == 1)
}
