import Testing
import MadoApplication

@Test func issue1252Fix3MarkedLaunchActivationWindow() {
    var atLaunch = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    #expect(atLaunch.shouldShow(at: 100, ownActivation: false))
    #expect(!atLaunch.shouldShow(at: 100.1, ownActivation: false))

    var near = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    #expect(near.shouldShow(at: 102.9, ownActivation: false))
    #expect(!near.shouldShow(at: 102.95, ownActivation: false))

    var late = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    #expect(!late.shouldShow(at: 103.1, ownActivation: false))
    var own = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    #expect(!own.shouldShow(at: 101, ownActivation: true))
    var unmarked = CaptureMarkedLaunchActivation(heldByMark: false, launchedAt: 100)
    #expect(!unmarked.shouldShow(at: 101, ownActivation: false))
}
