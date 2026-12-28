import Testing
import MadoApplication

@Test func issue1252Fix3MarkedLaunchActivationWindow() {
    var atLaunch = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    let activeAtLaunch = atLaunch.shouldShow(at: 100, ownActivation: false)
    let activeAgain = atLaunch.shouldShow(at: 100.1, ownActivation: false)
    #expect(activeAtLaunch)
    #expect(!activeAgain)

    var near = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    let activeNear = near.shouldShow(at: 102.9, ownActivation: false)
    let activeNearAgain = near.shouldShow(at: 102.95, ownActivation: false)
    #expect(activeNear)
    #expect(!activeNearAgain)

    var late = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    let activeLate = late.shouldShow(at: 103.1, ownActivation: false)
    #expect(!activeLate)
    var own = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    let activeOwn = own.shouldShow(at: 101, ownActivation: true)
    #expect(!activeOwn)
    var unmarked = CaptureMarkedLaunchActivation(heldByMark: false, launchedAt: 100)
    let activeUnmarked = unmarked.shouldShow(at: 101, ownActivation: false)
    #expect(!activeUnmarked)
}
