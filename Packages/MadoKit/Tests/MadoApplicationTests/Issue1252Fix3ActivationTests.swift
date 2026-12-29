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

@Test func issue1273OwnTableActivationDoesNotConsumeUserOpeningWindow() {
    var marked = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    let own = marked.shouldShow(at: 100.5, ownActivation: true)
    let user = marked.shouldShow(at: 102.9, ownActivation: false)
    let again = marked.shouldShow(at: 103, ownActivation: false)
    #expect(!own)
    #expect(user)
    #expect(!again)

    var late = CaptureMarkedLaunchActivation(heldByMark: true, launchedAt: 100)
    let lateUser = late.shouldShow(at: 103.1, ownActivation: false)
    #expect(!lateUser)

    var normal = CaptureMarkedLaunchActivation(heldByMark: false, launchedAt: 100)
    let normalUser = normal.shouldShow(at: 100.5, ownActivation: false)
    #expect(!normalUser)
}
