public enum CaptureBarIdentity {
    public static let bundleID = "io.github.anzchy.mado.capture-helper"
    public static let appGroupID = "GRT84NAK4T.io.github.anzchy.mado.capture"
    public static let enabledKey = "captureBar.enabled.v1"
    public static let permissionKey = "captureBar.permission.v1"
    public static let permissionRequestedKey = "captureBar.permissionRequested.v1"
    public static let saveToFolderKey = "capture.afterCapture.saveToFolder.v1"
    public static let copyToClipboardKey = "capture.afterCapture.copyToClipboard.v1"
    public static let switchChangedNotification = "io.github.anzchy.mado.capture.switchChanged"
    /// Settings → helper: the shortcut bindings changed; register them again (#685).
    public static let shortcutsChangedNotification = "io.github.anzchy.mado.capture.shortcutsChanged"
    /// Helper → Settings: registration finished; read the failures again (#685).
    public static let shortcutStatusNotification = "io.github.anzchy.mado.capture.shortcutStatus"
    /// Settings → helper: show the Capture Folder open panel (#685, ADR-0021).
    public static let chooseFolderNotification = "io.github.anzchy.mado.capture.chooseFolder"
    /// Helper → Settings: the Capture Folder record changed (#685).
    public static let folderChangedNotification = "io.github.anzchy.mado.capture.folderChanged"
    /// Settings → helper: a shortcut field started recording; release the hotkeys (#685).
    public static let recordingBeganNotification = "io.github.anzchy.mado.capture.recordingBegan"
    /// Settings → helper: recording ended; register the hotkeys again (#685).
    public static let recordingEndedNotification = "io.github.anzchy.mado.capture.recordingEnded"
    /// Helper → Mado: 截图并识别表格 left a request in the App Group; take it (#878).
    public static let tableRequestNotification = "io.github.anzchy.mado.capture.tableRequest"
    public static let textRequestNotification = "io.github.anzchy.mado.capture.textRequest"
    public static let textReplyNotification = "io.github.anzchy.mado.capture.textReply"
    public static let textWithdrawNotification = "io.github.anzchy.mado.capture.textWithdraw"
    /// Mado → helper: setup is done; start the region selection for 截图并识别表格 (#878; also Select Again).
    public static let tableSelectNotification = "io.github.anzchy.mado.capture.tableSelect"
    /// Mado → helper: Recognise Text Only on the region last sent for a table (#878).
    public static let tableTextOnlyNotification = "io.github.anzchy.mado.capture.tableTextOnly"
    /// Helper → Settings: Quit Capture Bar turned the switch off; read the capture rows and the login item again
    /// (#1021). The helper does not observe it, so its own exit observer is not triggered again.
    public static let barQuitNotification = "io.github.anzchy.mado.capture.barQuit"
}

public enum CapturePermissionState: String, Sendable {
    case granted, denied, notAsked
}

public protocol CaptureBarPreferencePort: Sendable {
    func isCaptureBarEnabled() async -> Bool
    func setCaptureBarEnabled(_ enabled: Bool) async
    func capturePermissionState() async -> CapturePermissionState?
}

public extension CaptureBarPreferencePort {
    func capturePermissionState() async -> CapturePermissionState? { nil }
}

public protocol CaptureBarExitPort: Sendable {
    func exitCaptureBar() async
}

public actor CaptureHelperLifecycle {
    private let preferences: any CaptureBarPreferencePort
    private let exit: any CaptureBarExitPort

    public init(preferences: any CaptureBarPreferencePort, exit: any CaptureBarExitPort) {
        self.preferences = preferences
        self.exit = exit
    }

    public func switchChanged() async {
        if !(await preferences.isCaptureBarEnabled()) { await exit.exitCaptureBar() }
    }
}

public protocol CaptureBarProcessPort: Sendable {
    func startCaptureBar() async throws
    func stopCaptureBar() async throws
    /// The Capture Bar helper processes running now (#1290 fix1). Turning the bar on while the switch was off waits
    /// for these: they are quitting.
    func runningCaptureBars() async -> Set<Int32>
    /// Waits, bounded and without blocking, until none of `processes` runs; false when one still runs after the bound.
    func waitUntilGone(_ processes: Set<Int32>) async -> Bool
}

/// A port that cannot see processes: nothing is waited for.
public extension CaptureBarProcessPort {
    func runningCaptureBars() async -> Set<Int32> { [] }
    func waitUntilGone(_ processes: Set<Int32>) async -> Bool { true }
}

/// Why turning the bar on failed (#1290 fix1).
public enum CaptureBarControlError: Error, Equatable, Sendable {
    /// The helper that was quitting still runs after the wait.
    case previousHelperStillRunning
    /// While the start waited, the quitting helper's own Quit turned the switch off.
    case switchTurnedOff
}

public actor CaptureBarControl {
    private let preferences: any CaptureBarPreferencePort
    private let process: any CaptureBarProcessPort
    private let loginItem: (any CaptureLoginItemPort)?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    /// Test seam (Issue 850): calls parked in `acquire()` behind the one in progress.
    func pendingWaiters() -> Int { waiters.count }

    private func release() {
        if waiters.isEmpty { busy = false }
        else { waiters.removeFirst().resume() }
    }

    /// `loginItem`: turning the bar off also removes the login item (design page 35: 「关闭即停止助手并移除登录项」).
    public init(preferences: any CaptureBarPreferencePort, process: any CaptureBarProcessPort,
                loginItem: (any CaptureLoginItemPort)? = nil) {
        self.preferences = preferences
        self.process = process
        self.loginItem = loginItem
    }

    /// Turning the bar on while the switch was off (#1290 fix1): a helper still running then is quitting (turned off,
    /// or quit from its own menu). The start waits for it to be gone, reads the switch again, then launches; a helper
    /// that stays, or a switch its Quit turned off meanwhile, ends with the switch off and the error thrown.
    public func setEnabled(_ enabled: Bool) async throws {
        await acquire()
        defer { release() }
        var leaving: Set<Int32> = []
        if enabled, !(await preferences.isCaptureBarEnabled()) { leaving = await process.runningCaptureBars() }
        await writeSwitch(enabled)
        if enabled {
            do {
                if !leaving.isEmpty {
                    guard await process.waitUntilGone(leaving) else {
                        throw CaptureBarControlError.previousHelperStillRunning
                    }
                    guard await preferences.isCaptureBarEnabled() else { throw CaptureBarControlError.switchTurnedOff }
                }
                try await process.startCaptureBar()
            } catch {
                await writeSwitch(false)
                throw error
            }
        } else {
            do {
                try await process.stopCaptureBar()
            } catch {
                await writeSwitch(true)
                throw error
            }
            // A failure here leaves a login item that starts the helper, which then exits because the switch is off.
            try? await loginItem?.unregister()
        }
    }

    /// #1026: through the login item, so a removal running at the same time sees a bar-on write.
    private func writeSwitch(_ enabled: Bool) async {
        if let loginItem {
            await loginItem.setCaptureBarEnabled(enabled, preferences: preferences)
        } else {
            await preferences.setCaptureBarEnabled(enabled)
        }
    }

    public func restoreOnMadoLaunch() async throws {
        await acquire()
        defer { release() }
        if await preferences.isCaptureBarEnabled() {
            try await process.startCaptureBar()
        } else {
            // #1021: a login item left by the helper's Quit (the helper cannot remove it) goes now.
            if let loginItem { _ = await loginItem.reconcile(barEnabled: false, preferences: preferences) }
            try await process.stopCaptureBar()
        }
    }
}
