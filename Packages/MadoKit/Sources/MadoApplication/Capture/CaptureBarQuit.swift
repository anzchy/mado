/// Quit Capture Bar from the collapsed icon's menu (#1011; owner on #984: 「Quit turns the switch off」): the shared
/// switch goes off, Settings is told, then the helper exits. Mado need not be running. Quit never turns the switch back
/// on: the bar returns only when the user turns it on in Settings, or Mado starts it again.
///
/// The login item is not touched here (#1021): from the helper, `SMAppService.loginItem(identifier:)` fails with error
/// 22 whether or not the item is registered. Mado removes a login item left with the switch off on its launch and
/// whenever Settings reads the row (`CaptureLoginReconciliation`); a helper started at login with the switch off exits
/// before it shows a bar.
public actor CaptureBarQuit {
    private let preferences: any CaptureBarPreferencePort
    private let exit: any CaptureBarExitPort
    private let announce: @Sendable () -> Void
    /// Set by the first Quit; a second one (chosen again while the first is still writing) does nothing.
    private var quitting = false

    /// `announce`: told once the switch is off and before the exit; the helper posts
    /// `CaptureBarIdentity.barQuitNotification`, which an open Settings window reads again on (#1021).
    public init(preferences: any CaptureBarPreferencePort, exit: any CaptureBarExitPort,
                announce: @escaping @Sendable () -> Void = {}) {
        self.preferences = preferences
        self.exit = exit
        self.announce = announce
    }

    public func quit() async {
        guard !quitting else { return }
        quitting = true
        await preferences.setCaptureBarEnabled(false)
        announce()
        await exit.exitCaptureBar()
    }
}
