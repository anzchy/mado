import Foundation
import Testing
@testable import MadoApplication

@Test func issue1254RunEventAndClipboardMatrix() {
    for resultAt in [0.1, 0.6, Double.infinity] {
        for engine in ["cloud", "on-device"] {
            for cancelAt in [nil, 0.2, 0.7] as [Double?] {
                for superseded in [false, true] {
                    for changed in [false, true] {
                        var run = CaptureTextRunState(selectedAt: 0, clipboardChangeCount: 4)
                        let currentCount = changed ? 5 : 4
                        if superseded { run.supersede() }
                        if resultAt == 0.1 {
                            #expect(run.mayCopy(currentChangeCount: currentCount) == (!superseded && !changed))
                            run.result()
                        }
                        if cancelAt == 0.2 { run.cancel() }
                        run.elapsed(at: 0.5)
                        if resultAt == 0.1 { #expect(!run.showsWorking) }
                        if resultAt == 0.6 {
                            #expect(run.mayCopy(currentChangeCount: currentCount) == (!superseded && cancelAt != 0.2 && !changed))
                            run.result()
                        }
                        if cancelAt == 0.7 { run.cancel() }
                        if superseded {
                            #expect(run.phase == .superseded)
                        } else if resultAt.isFinite && (cancelAt.map { resultAt < $0 } ?? true) {
                            #expect(run.phase == .result, "\(engine) at \(resultAt)")
                        } else if cancelAt != nil {
                            #expect(run.phase == .cancelled)
                        } else {
                            #expect(run.showsWorking)
                            #expect(run.mayCopy(currentChangeCount: currentCount) == !changed)
                        }
                    }
                }
            }
        }
    }
    var early = CaptureTextRunState(selectedAt: 10, clipboardChangeCount: 3)
    early.elapsed(at: 10.49)
    #expect(early.phase == .selected)
    #expect(early.mayCopy(currentChangeCount: 3))
    #expect(!early.mayCopy(currentChangeCount: 4))
    early.elapsed(at: 10.5)
    #expect(early.showsWorking)
    early.asking()
    #expect(early.phase == .asking)
    #expect(!early.showsWorking)
    early.answered(at: 40)
    #expect(early.phase == .selected)
    early.elapsed(at: 40.49)
    #expect(!early.showsWorking)
    early.elapsed(at: 40.5)
    #expect(early.showsWorking)
    early.result()
    #expect(early.phase == .result)
    var asking = CaptureTextRunState(selectedAt: 0, clipboardChangeCount: 3)
    asking.asking()
    asking.elapsed(at: 10)
    #expect(!asking.showsWorking)
    asking.cancel()
    asking.answered(at: 11)
    #expect(asking.phase == .cancelled)
    #expect(!asking.mayCopy(currentChangeCount: 3))
}

@Test func issue1254RandomEventOrdersNeverReviveTerminalRun() {
    var seed: UInt64 = 0x1254
    for _ in 0..<500 {
        var run = CaptureTextRunState(selectedAt: 0, clipboardChangeCount: 12)
        var terminal = false
        var changed = false
        for step in 0..<24 {
            seed = seed &* 2862933555777941757 &+ 3037000493
            switch seed % 7 {
            case 0: run.asking()
            case 1: run.answered(at: Double(step))
            case 2: run.elapsed(at: Double(step))
            case 3: run.cancel(); terminal = true
            case 4: run.supersede(); terminal = true
            case 5: run.result(); terminal = true
            default: changed = true
            }
            if terminal && run.phase == .asking { terminal = false }
            #expect(!(terminal && run.acceptsResult))
            #expect(!(changed && run.mayCopy(currentChangeCount: 13)))
            #expect(run.showsWorking == (run.phase == .working))
        }
    }
}
