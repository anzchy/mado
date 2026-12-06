/// Quit Capture Bar from the collapsed icon's menu (#1011; owner on #984: 「Quit turns the switch off」): the shared
/// switch goes off, the login item is removed as Settings' own switch removes it (fix1 F2; owner: Quit is turning the
/// switch off), then the helper exits. Mado need not be running. Quit never turns the switch back on: the bar returns
/// only when the user turns it on in Settings, or Mado starts it again.
public actor CaptureBarQuit {
    private let preferences: any CaptureBarPreferencePort
    private let exit: any CaptureBarExitPort
    private let loginItem: (any CaptureLoginItemPort)?
    private let removalFailed: @Sendable (any Error) -> Void
    private let announce: @Sendable () -> Void
    /// Set by the first Quit; a second one (chosen again while the first is still writing) does nothing.
    private var quitting = false

    /// `loginItem`: nil where the caller has no login-item port; the switch still goes off and the helper still exits.
    /// `removalFailed`: told, before the exit, when the login item could not be removed (#1011 fix2 F1); the helper
    /// logs it, so a device run and the field can see a failed removal.
    public init(preferences: any CaptureBarPreferencePort, exit: any CaptureBarExitPort,
                loginItem: (any CaptureLoginItemPort)? = nil,
                removalFailed: @escaping @Sendable (any Error) -> Void = { _ in },
                announce: @escaping @Sendable () -> Void = {}) {
        self.preferences = preferences
        self.exit = exit
        self.loginItem = loginItem
        self.removalFailed = removalFailed
        self.announce = announce
    }

    public func quit() async {
        guard !quitting else { return }
        quitting = true
        await preferences.setCaptureBarEnabled(false)
        // As CaptureBarControl.setEnabled(false): a failure leaves the item registered with the switch off, which
        // Settings already shows as a failed removal with a retry; the helper it starts at login exits at once.
        do { try await loginItem?.unregister() } catch { removalFailed(error) }
        await exit.exitCaptureBar()
    }
}
