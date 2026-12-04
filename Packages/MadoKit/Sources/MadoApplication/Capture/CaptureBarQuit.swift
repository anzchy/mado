/// Quit Capture Bar from the collapsed icon's menu (#1011; owner on #984: 「Quit turns the switch off」): the shared
/// switch goes off, then the helper exits. Mado need not be running.
public actor CaptureBarQuit {
    private let preferences: any CaptureBarPreferencePort
    private let exit: any CaptureBarExitPort

    public init(preferences: any CaptureBarPreferencePort, exit: any CaptureBarExitPort) {
        self.preferences = preferences
        self.exit = exit
    }

    public func quit() async {}
}
