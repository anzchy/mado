/// Quit Capture Bar from the collapsed icon's menu (#1011; owner on #984: 「Quit turns the switch off」): the shared
/// switch goes off, then the helper exits. Mado need not be running. Quit never turns the switch back on: the bar
/// returns only when the user turns it on in Settings, or Mado starts it again.
public actor CaptureBarQuit {
    private let preferences: any CaptureBarPreferencePort
    private let exit: any CaptureBarExitPort
    /// Set by the first Quit; a second one (chosen again while the first is still writing) does nothing.
    private var quitting = false

    public init(preferences: any CaptureBarPreferencePort, exit: any CaptureBarExitPort,
                loginItem: (any CaptureLoginItemPort)? = nil) {
        self.preferences = preferences
        self.exit = exit
    }

    public func quit() async {
        guard !quitting else { return }
        quitting = true
        await preferences.setCaptureBarEnabled(false)
        await exit.exitCaptureBar()
    }
}
