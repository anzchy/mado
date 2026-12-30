import AppKit
import MadoApplication
import MadoInfrastructure
import MadoMacUI

@main enum CaptureHelperMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = CaptureHelperDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor private final class CaptureHelperDelegate: NSObject, NSApplicationDelegate {
    private var panel: NSPanel?
    private var statusPanel: NSPanel?
    private var status: NSTextField?
    private var selectionPanels: [CaptureSelectionPanel] = []
    private let selectionAdmission = CaptureSelectionAdmission()
    private let session: CaptureSession
    /// The Capture Folder: ~/Downloads, or the folder chosen in this helper's open panel (ADR-0021).
    private let folder: CaptureFolderAccess
    private let shortcuts: any CaptureShortcutPreferencePort =
        UserDefaultsCaptureShortcutPreferences.shared() ?? UserDefaultsCaptureShortcutPreferences(defaults: .standard)
    private let registrar = CarbonHotKeyRegistrar()
    private let hotKeys: CaptureHotKeyCoordinator
    private let layout: any CaptureBarLayoutPort =
        UserDefaults(suiteName: CaptureBarIdentity.appGroupID).map(UserDefaultsCaptureBarLayout.init(defaults:))
        ?? UserDefaultsCaptureBarLayout(defaults: .standard)
    private var collapse: CaptureBarCollapseController?
    private var bar: CaptureBarView?
    private var folderPanel: NSOpenPanel?
    private var recordingGeneration = 0
    /// How the helper quits (#1290): every quit below goes through it.
    private let termination = CaptureHelperTermination.live()
    /// The app the user was in when the capture started (#973 fix2 r1, #977 fix1), named in every table request. It
    /// follows activations from launch, so a Capture started with the helper in front names that app.
    private let frontNote = CaptureFrontAppNote()
    private let thumbnails = CaptureThumbnailPresenter()
    /// 截图并识别文字's notice and panel (#687); its window exists from launch, so every Capture can leave it out.
    private let textPresenter = CaptureRecogniseTextPresenter()
    /// Read at every Capture, so a Settings change applies without restarting the helper.
    private let outputPreferences = UserDefaultsCaptureOutputPreferences.shared()
    private lazy var lifecycle = CaptureHelperLifecycle(preferences: CaptureHelperSwitchPreferences(),
                                                       exit: CaptureHelperExit(termination: termination))
    /// 退出截图工具条 in the collapsed icon's menu (#1011): the shared switch goes off, an open Settings is told
    /// (#1021), then the helper exits. The login item is Mado's to remove: from here `SMAppService` fails (error 22).
    /// The helper does not observe `barQuitNotification`, so the post does not reach its own exit observer.
    private lazy var quitBar = CaptureBarQuit(preferences: CaptureHelperSwitchPreferences(),
                                              exit: CaptureHelperExit(termination: termination), announce: {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(CaptureBarIdentity.barQuitNotification as CFString), nil, nil, true)
    })
    /// Held for the process lifetime; the kernel drops it when the helper exits.
    private let instanceLock = FlockCaptureHelperInstanceLock.appGroup()
    /// The Mado that embeds this helper (#686).
    private let mado = CaptureMadoLauncher()
    private lazy var textSender = CaptureTextSender.live(mado: mado)
    /// 截图并识别表格's requests to Mado (#878); its store is nil without the App Group container.
    private lazy var tableSender: CaptureTableSender = {
        let sender = CaptureTableSender(store: FileCaptureTableHandoff.shared(),
                                        wake: { [mado] in try await mado.deliverTableRequest($0) })
        sender.isCurrentRun = { [tableTextOnlyClaim] nonce in tableTextOnlyClaim?.hasClaim(nonce) == true }
        sender.didHold = { [weak self] nonce in self?.observeTextOnly(nonce) }
        sender.didRelease = { [weak self, tableTextOnlyClaim] nonce in
            self?.stopObservingTextOnly(nonce)
            tableTextOnlyClaim?.discardHeld(nonce)
        }
        sender.frontApp = { [weak self] in self?.frontNote.atCapture }
        return sender
    }()
    /// Reads per-request owner/action records; the image remains held by `tableSender`.
    private let tableTextOnlyClaim = UserDefaultsCaptureTableTextOnlyClaim.shared()

    override init() {
        // The real home folder: in the sandbox NSHomeDirectory() is the container. ~/Downloads is open to the helper
        // through its Downloads entitlement.
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir), isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let folder = CaptureFolderAccess(
            scope: SystemSecurityScope(),
            preferences: UserDefaultsCaptureFolderPreferences.shared() ?? UserDefaultsCaptureFolderPreferences(defaults: .standard),
            downloads: home.appendingPathComponent("Downloads", isDirectory: true), home: home)
        self.folder = folder
        session = CaptureSession(screen: ScreenCaptureKitScreen(),
                                 files: MadoInfrastructure.DownloadsCaptureFilePort(folder: { await folder.currentFolder() },
                                                                                   display: { await folder.currentDisplay() }))
        hotKeys = CaptureHotKeyCoordinator(preferences: shortcuts, registrar: registrar)
        super.init()
        termination.willQuit = { [weak self] in self?.quitStarted() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One helper at a time (#685 fix r3, device N1): a second copy, for example launchd's login item while the
        // bar already runs, exits here with no bar, no hotkeys and no Screen Recording request.
        CaptureHelperStartup.launch(lock: instanceLock, barEnabled: { Self.barEnabled() }, exit: { termination.quit() },
                                    start: { start() })
    }

    /// A recognise read still pending when the helper quits shows and copies nothing (#687c fix r1 F1).
    func applicationWillTerminate(_ notification: Notification) {
        textPresenter.dismiss()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        termination.shouldTerminate()
    }

    /// The shared switch as this launch finds it.
    private static func barEnabled() -> Bool {
        UserDefaults(suiteName: CaptureBarIdentity.appGroupID)?.bool(forKey: CaptureBarIdentity.enabledKey) == true
    }

    /// Only after `CaptureHelperStartup.launch` found the switch on.
    private func start() {
        CaptureTextSender.clearOnHelperLaunch()
        textPresenter.cloudRecogniseWithProgress = { [textSender, weak self] png, selectedAt, observeAsking in
            let front = await MainActor.run { self?.frontNote.atCapture }
            return try await textSender.recognise(png, selectedAt: selectedAt, frontApp: front,
                                                  observeAsking: observeAsking)
        }
        let bar = CaptureBarView(captureAction: { [weak self] in self?.capture() },
                                 regionAction: { [weak self] in self?.startSelection(.region) },
                                 windowAction: { [weak self] in self?.startSelection(.window) },
                                 recognizeAction: { [weak self] in self?.startSelection(.region, purpose: .recogniseText) },
                                 tableAction: { [weak self] in self?.requestTable() },
                                 collapseAction: { [weak self] in self?.collapse?.collapse() },
                                 madoAction: { [weak self] in self?.openMado() },
                                 // #1012: the bar menu routes as the collapsed icon's menu (#1011), Quit included.
                                 menuAction: { [weak self] in self?.collapse?.perform($0) })
        self.bar = bar
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: bar.frame.width, height: 40),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        if #available(macOS 26, *) { panel.collectionBehavior.insert(.canJoinAllApplications) }
        panel.contentView = bar
        panel.isMovableByWindowBackground = true
        let display = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let display {
            panel.setFrameOrigin(CaptureBarPlacement.defaultOrigin(barSize: bar.frame.size, visibleFrame: display.visibleFrame))
        }
        let statusPanel = NSPanel(contentRect: NSRect(x: panel.frame.minX, y: panel.frame.minY - 42,
                                                        width: bar.frame.width, height: 36),
                                  styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        statusPanel.level = .screenSaver
        statusPanel.collectionBehavior = panel.collectionBehavior
        statusPanel.backgroundColor = DesignColor.popoverBackground.nsColor
        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 10, y: 7, width: bar.frame.width - 20, height: 22)
        status.font = DesignMetrics.font("uiSmall")
        status.textColor = DesignColor.textPrimary.nsColor
        statusPanel.contentView?.addSubview(status)
        self.statusPanel = statusPanel
        self.status = status
        self.panel = panel
        let layout = layout
        collapse = CaptureBarCollapseController(bar: panel, changed: { [weak self] collapsed in
            self?.bar?.hideTooltip()  // the bar is gone: so is its tooltip (#985)
            Task { await layout.setCollapsed(collapsed) }
        }, openMado: { [weak self] in self?.openMado() }, quit: { [quitBar] in Task { await quitBar.quit() } },
           // #1290 fix1: Quit chosen while Captures run starts the quit at once; the process ends after them.
           quitChosen: { [termination] in termination.begin() })
        if let collapse { termination.attach(collapse) }
        NotificationCenter.default.addObserver(self, selector: #selector(barMoved(_:)), name: NSWindow.didMoveNotification,
                                               object: panel)
        Task { await restoreLayout(of: panel) }
        // The app the user is in, followed from launch (#977 fix1); the helper process keeps the observer for life.
        frontNote.activated(Self.front(NSWorkspace.shared.frontmostApplication))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app { self?.frontNote.activated(Self.front(app)) } }
        }
        // A table request left from an earlier run that Mado never took (#878 fix1 WI-2).
        Task { await tableSender.sweepStale() }
        // #879: the recognised-text panel's 按表格重新识别 sends that run's image, as the thumbnail does.
        textPresenter.recogniseTable = { [weak self] png, frame in self?.sendTableImage(png, visibleFrame: frame) }
        for name in [CaptureBarIdentity.switchChangedNotification, CaptureBarIdentity.shortcutsChangedNotification,
                     CaptureBarIdentity.chooseFolderNotification, CaptureBarIdentity.recordingBeganNotification,
                     CaptureBarIdentity.recordingEndedNotification, CaptureBarIdentity.tableSelectNotification] {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(), { _, observer, name, _, _ in
                    guard let observer, let name else { return }
                    let helper = Unmanaged<CaptureHelperDelegate>.fromOpaque(observer).takeUnretainedValue()
                    let received = name.rawValue as String
                    Task { @MainActor in helper.received(received) }
                }, name as CFString, nil, .deliverImmediately)
        }
        registrar.install { [weak self] id in
            guard let action = CaptureHotKeyCoordinator.action(forHotKeyID: id) else { return }
            self?.shortcutPressed(action)
        }
        applyShortcuts()
        stopIfSwitchOff()
    }

    /// While quitting no Darwin notice does anything (#1290 fix1): the quit already under way covers a switch change.
    private func received(_ name: String) {
        guard !termination.isQuitting else { return }
        switch name {
        case CaptureBarIdentity.shortcutsChangedNotification: applyShortcuts()
        case CaptureBarIdentity.chooseFolderNotification: chooseFolder()
        case CaptureBarIdentity.recordingBeganNotification: suspendShortcuts()
        case CaptureBarIdentity.recordingEndedNotification: resumeShortcuts()
        case CaptureBarIdentity.tableSelectNotification: startSelection(.region, purpose: .recogniseTable)
        default:
            if UserDefaultsCaptureTableTextOnlyClaim.nonce(from: name) != nil {
                recogniseTableRegionText(notification: name)
            } else { stopIfSwitchOff() }
        }
    }

    /// Darwin does not accept a nil observation name. Register the exact nonce before the helper sends its image,
    /// then remove that observer when the held image leaves. No global Text Only signal can pick a different image.
    private func observeTextOnly(_ nonce: UUID) {
        let name = UserDefaultsCaptureTableTextOnlyClaim.notification(for: nonce)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(), { _, observer, name, _, _ in
                guard let observer, let name else { return }
                let helper = Unmanaged<CaptureHelperDelegate>.fromOpaque(observer).takeUnretainedValue()
                let received = name.rawValue as String
                Task { @MainActor in helper.received(received) }
            }, name as CFString, nil, .deliverImmediately)
    }

    private func stopObservingTextOnly(_ nonce: UUID) {
        let name = UserDefaultsCaptureTableTextOnlyClaim.notification(for: nonce)
        CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(), CFNotificationName(name as CFString), nil)
    }

    /// The saved origin for this display arrangement, clamped on screen; the bar starts shown (#1011).
    private func restoreLayout(of panel: NSPanel) async {
        let pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        await CaptureBarLaunchLayout.restore(panel: panel, layout: layout, collapse: collapse,
                                             arrangement: CaptureBarPlacement.arrangementKey(NSScreen.screens.map(\.frame)),
                                             visibleFrames: NSScreen.screens.map(\.visibleFrame),
                                             pointerVisibleFrame: pointer?.visibleFrame ?? panel.frame)
    }

    @objc private func barMoved(_ notification: Notification) {
        guard let panel, !termination.isQuitting else { return }
        let origin = panel.frame.origin
        let key = CaptureBarPlacement.arrangementKey(NSScreen.screens.map(\.frame))
        Task { await layout.setOrigin(origin, forArrangement: key) }
        statusPanel?.setFrameOrigin(NSPoint(x: origin.x, y: origin.y - 42))
    }

    /// Registers the stored bindings again (no restart), then tells Settings to read the failures.
    private func applyShortcuts() {
        Task {
            await hotKeys.apply()
            let bindings = await shortcuts.bindings()
            let ids: [(String, CaptureShortcutAction)] = [("capture.region", .region), ("capture.window", .window),
                                                          ("capture.screen", .fullScreen), ("capture.text", .recognizeText),
                                                          ("capture.table", .recognizeTable)]
            var labels: [String: String] = [:]
            for (id, action) in ids { labels[id] = bindings[action]?.display }
            guard !termination.isQuitting else { return }  // #1290 fix1: Settings is not told while quitting
            bar?.setShortcuts(labels)
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(CaptureBarIdentity.shortcutStatusNotification as CFString), nil, nil, true)
        }
    }

    /// Settings is recording a shortcut. If it never says it finished (it quit, or the field lost its window
    /// without telling us), the hotkeys come back after 30 seconds anyway.
    /// The generation is the coordinator's sequence: these tasks may reach it out of order (#685 fix r1).
    private func suspendShortcuts() {
        recordingGeneration += 1
        let generation = recordingGeneration
        Task {
            await hotKeys.recordingChanged(true, sequence: UInt64(generation))
            try? await Task.sleep(for: .seconds(30))
            if generation == recordingGeneration { resumeShortcuts() }
        }
    }

    private func resumeShortcuts() {
        recordingGeneration += 1
        let generation = recordingGeneration
        Task {
            await hotKeys.recordingChanged(false, sequence: UInt64(generation))
            applyShortcuts()
        }
    }

    private func shortcutPressed(_ action: CaptureShortcutAction) {
        guard !termination.isQuitting else { return }  // #1290 fix1: no shortcut does anything while quitting
        bar?.hideTooltip()  // a Capture or a collapse must not find the tooltip on screen (#985)
        switch CaptureHelperCommand.command(for: action) {
        case .selectRegion(let purpose): startSelection(.region, purpose: purpose)
        case .selectWindow: startSelection(.window)
        case .captureFullScreen: capture()
        case .toggleBar: collapse?.toggle()
        case .requestTable: requestTable()
        }
    }

    /// The Capture Folder open panel runs here, in the helper, so the security-scoped bookmark is the helper's own
    /// (ADR-0021). Settings only asks for it.
    private func chooseFolder() {
        guard !termination.isQuitting else { return }
        if let folderPanel { folderPanel.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.allowsMultipleSelection = false
        openPanel.canCreateDirectories = true
        openPanel.prompt = String(localized: "Choose")
        openPanel.message = String(localized: "Choose the folder new captures are saved to.")
        folderPanel = openPanel
        NSApp.activate()
        Task { [termination] in
            openPanel.directoryURL = await folder.currentFolder()
            guard !termination.isQuitting else { folderPanel = nil; return }
            let response = await openPanel.begin()
            folderPanel = nil
            // #1290 fix1: the quit cancelled the panel; its answer is not saved and Settings is not told.
            guard !termination.isQuitting else { return }
            if response == .OK, let url = openPanel.url {
                try? await folder.choose(url)
                _ = await folder.currentFolder()
            }
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(CaptureBarIdentity.folderChangedNotification as CFString), nil, nil, true)
        }
    }

    /// A quit started (#1290): the bar and its panels go at once, also while the quit waits for the user's work and the
    /// withdrawals, and no Capture, selection or recognition starts from then on. The Capture Folder panel closes; its
    /// answer is not saved (#1290 fix1).
    private func quitStarted() {
        textPresenter.dismiss()
        thumbnails.dismiss()
        folderPanel?.cancel(nil)
        bar?.hideTooltip()
        selectionPanels.forEach { $0.orderOut(nil) }
        selectionPanels.removeAll()
        statusPanel?.orderOut(nil)
        collapse?.quitStarted()
        panel?.orderOut(nil)
    }

    private func stopIfSwitchOff() {
        Task { await lifecycle.switchChanged() }
    }

    @objc private func capture() {
        noteFrontApp()
        thumbnails.dismiss()
        textPresenter.dismiss()
        capture(request: nil, selectedDisplay: nil)
    }

    private func startSelection(_ mode: CaptureSelectionPanel.Mode, purpose: CaptureSelectionPurpose = .capture) {
        // A shortcut or Mado's table request: the bar's tooltip goes first (#985).
        CaptureBarView.selectionStarts(on: bar)
        // With Quit pending no drag starts (#1011 fix2 #7b): its Capture would be refused.
        guard !termination.isQuitting, selectionPanels.isEmpty, selectionAdmission.begin() else { return }
        noteFrontApp()
        thumbnails.dismiss()  // the new Capture replaces it; it must not be in the image
        textPresenter.dismiss()  // so does a recognised-text notice or panel (#687)
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main,
              let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        else { selectionAdmission.end(); return }
        if mode == .region {
            showSelection(on: screen, displayID: displayID, mode: mode, purpose: purpose, windows: [])
        } else {
            Task { [weak self] in
                guard let self else { return }
                defer { selectionAdmission.end() }
                let excluded = Set(NSApp.windows.compactMap { UInt32(exactly: $0.windowNumber) })
                // A window list that arrives after the quit started shows no overlay (#1290 fix1 M1).
                await CaptureHelperWork.showUnlessQuitting(termination, {
                    try await ScreenCaptureKitScreen().selectableWindows(excluding: excluded)
                }, show: { windows in
                    self.showSelection(on: screen, displayID: displayID, mode: mode, purpose: purpose, windows: windows)
                }, failed: { self.report($0) })
            }
        }
    }

    private func showSelection(on screen: NSScreen, displayID: UInt32, mode: CaptureSelectionPanel.Mode,
                               purpose: CaptureSelectionPurpose, windows: [ScreenCaptureKitScreen.WindowCandidate]) {
        selectionAdmission.end()
        let screens = mode == .window ? NSScreen.screens : [screen]
        for item in screens {
            let id = (item.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? displayID
            let overlay = CaptureSelectionPanel(screen: item, displayID: id, mode: mode, windows: windows) {
                [weak self] target in
                guard let self else { return }
                let overlays = selectionPanels
                guard !overlays.isEmpty else { return }  // another display's panel already finished
                selectionPanels.forEach { $0.orderOut(nil) }
                selectionPanels.removeAll()
                guard let target else { return }  // Esc: nothing captured, nothing recognised
                let request = CaptureHelperWindows.resolver(target: target, bar: panel, status: statusPanel,
                                                            thumbnails: thumbnails, overlays: overlays,
                                                            others: { [textPresenter] in textPresenter.windows })
                switch CaptureSelectionOutcome.route(purpose: purpose, target: target) {
                case .capture: capture(request: request, selectedDisplay: id, keepingAlive: overlays)
                case .recognise: recogniseText(request: request, selectedDisplay: id, keepingAlive: overlays)
                case .recogniseTable: recogniseTable(request: request, selectedDisplay: id, keepingAlive: overlays)
                case .none: break
                }
            }
            selectionPanels.append(overlay)
        }
        selectionPanels.first { $0.frame.contains(NSEvent.mouseLocation) }?.makeKey()
    }

    /// `overlays` stay alive until the capture finishes, so nothing depends on when AppKit frees them.
    /// `selectedDisplay` is the display whose selection overlay finished. The pointer is read once, now, so the
    /// thumbnail lands on the display captured even when the pointer moves during the Capture.
    private func capture(request: (@MainActor () -> CaptureRequest)?, selectedDisplay: UInt32?,
                         keepingAlive overlays: [NSWindow] = []) {
        let pointer = NSEvent.mouseLocation
        // The app the user was in, for the thumbnail's 识别表格 (#977): noted when ⌃⌥3, the bar's 截图 or the
        // selection started.
        let capturedFrom = frontNote.atCapture
        // Admitted now, before the first await (#1011 fix1 F1): a Quit chosen while the preferences are read waits for
        // this Capture; with Quit pending it does not start. The bar (and `collapse`) exists before any capture entry.
        guard let collapse, let admission = collapse.admitCapture() else { return }
        Task { [weak self] in
            defer { admission.end() }
            guard let self else { return }
            defer { withExtendedLifetime(overlays) {} }
            // The read, file and clipboard finish under the admission even when a quit starts meanwhile; the thumbnail
            // and a failure's status line do not appear then (#1290 fix1).
            await CaptureHelperWork.showUnlessQuitting(termination, { [outputPreferences, session] in
                let policy = await outputPreferences?.outputPolicy() ?? .standard
                let clipboard = PasteboardCaptureClipboard()
                let read: @MainActor () async throws -> (CaptureThumbnailState, NSRect) = { [session] in
                    try await CaptureThumbnailFlow.capture(
                        request: request, selectedDisplay: selectedDisplay, session: session, policy: policy,
                        clipboard: clipboard, pointer: { pointer }, screens: CaptureThumbnailPlacement.screens,
                        // The menu bar icon's window is not one of ours to exclude; whileCapturing hides it (fix r2 F1).
                        fullScreenRequest: { ScreenCaptureKitScreen.fullScreenRequest(
                            displayID: $0, windows: NSApp.windows.filter { $0.level != .statusBar }) })
                }
                let (state, frame) = try await collapse.whileCapturing(admission, read)
                return (state, frame, clipboard)
            }, show: { state, frame, clipboard in
                statusPanel?.orderOut(nil)
                let model = CaptureThumbnailModel(state: state, session: session, clipboard: clipboard,
                                                  trash: FileManagerCaptureTrash())
                thumbnails.present(CaptureThumbnailController(model: model, visibleFrame: frame, opener: mado,
                    frontApp: capturedFrom, recogniseTable: { [weak self] png, frame, front in
                        self?.sendTableImage(png, visibleFrame: frame, capturedFrom: front) },
                    admit: { [weak collapse] in collapse?.admitCapture() }))
            }, failed: { self.report($0) })
        }
    }

    /// 截图并识别文字 (#687): the region is read into memory under the same admission as a Capture, never saved and
    /// never thumbnailed; the 「截图之后」 switches do not apply. Busy and Screen Recording failures report as a Capture's.
    private func recogniseText(request: @escaping @MainActor () -> CaptureRequest, selectedDisplay: UInt32?,
                               keepingAlive overlays: [NSWindow]) {
        guard let collapse, let admission = collapse.admitCapture() else { return }  // as capture(request:…)
        // Taken now, on the selection's completion: a Capture, selection or quit before the Task runs makes it stale.
        let ticket = textPresenter.ticket(visibleFrame: CaptureThumbnailPlacement.visibleFrame(
            displayID: selectedDisplay, screens: CaptureThumbnailPlacement.screens()))
        Task { [weak self] in
            defer { admission.end() }
            guard let self else { return }
            defer { withExtendedLifetime(overlays) {} }
            do {
                let read: @MainActor () async throws -> (png: Data, visibleFrame: NSRect) = { [session] in
                    try await CaptureRecogniseTextFlow.capture(request: request, selectedDisplay: selectedDisplay,
                                                              session: session, screens: CaptureThumbnailPlacement.screens)
                }
                // A Capture or selection started meanwhile dismissed the presenter: this read is then dropped (fix r1 F1).
                _ = try await textPresenter.recognise(
                    ticket: ticket, read: { try await collapse.whileCapturing(admission, read) },
                    willPresent: { [statusPanel] in statusPanel?.orderOut(nil) })
            } catch {
                report(error)
            }
        }
    }

    /// 截图并识别表格 (#878): Mado checks setup first and, when ready, asks for the region selection.
    private func requestTable() {
        guard !termination.isQuitting, selectionPanels.isEmpty else { return }
        noteFrontApp()
        sendToMado { await $0.send(.setup, image: nil) }
    }

    /// The selected region is read into memory, as for 截图并识别文字 (never saved, no thumbnail), and goes to Mado,
    /// which recognises it through Recognise Table's flow.
    private func recogniseTable(request: @escaping @MainActor () -> CaptureRequest, selectedDisplay: UInt32?,
                                keepingAlive overlays: [NSWindow]) {
        guard let collapse, let admission = collapse.admitCapture() else { return }  // as capture(request:…)
        let entry = CaptureTableEntry { textPresenter.clipboardChangeCount }
        Task { [weak self] in
            defer { admission.end() }
            guard let self else { return }
            defer { withExtendedLifetime(overlays) {} }
            do {
                let read: @MainActor () async throws -> (png: Data, visibleFrame: NSRect) = { [session] in
                    try await CaptureRecogniseTextFlow.capture(request: request, selectedDisplay: selectedDisplay,
                                                              session: session, screens: CaptureThumbnailPlacement.screens)
                }
                // Mado gets the request before the admission ends (fix2 F2): a Quit chosen meanwhile waits for it.
                try await collapse.whileCapturing(admission, read, then: { region in
                    await self.deliverTableImage(region.png, visibleFrame: region.visibleFrame, entry: entry)
                })
            } catch {
                report(error)
            }
        }
    }

    /// An image for Recognise Table goes to Mado: a selected region (#878), the Capture Thumbnail's image or the
    /// recognised-text panel's original (#879). The sender holds it, tied to its request, for Recognise Text Only.
    /// `capturedFrom` is the app a thumbnail's Capture started in (#977): with the helper in front at the click, the
    /// request names it, not the note of an earlier Capture.
    /// The request is user work a quit waits for (#1290 fix1): admitted now, refused once quitting.
    private func sendTableImage(_ png: Data, visibleFrame: NSRect, capturedFrom: CaptureTableRequest.FrontApp? = nil) {
        guard let admission = collapse?.admitCapture() else { return }
        frontNote.tableSent(front: Self.front(NSWorkspace.shared.frontmostApplication), capturedFrom: capturedFrom)
        let entry = CaptureTableEntry { textPresenter.clipboardChangeCount }
        Task { [weak self] in
            defer { admission.end() }
            await self?.deliverToMado { await entry.send(png, visibleFrame: visibleFrame, via: $0) }
        }
    }

    /// A selected region for Recognise Table, as `sendTableImage`, returning once Mado has the request or the failure
    /// shows (fix2 F2): the region's admission lasts until then.
    private func deliverTableImage(_ png: Data, visibleFrame: NSRect, entry: CaptureTableEntry) async {
        frontNote.tableSent(front: Self.front(NSWorkspace.shared.frontmostApplication), capturedFrom: nil)
        await deliverToMado { await entry.send(png, visibleFrame: visibleFrame, via: $0) }
    }

    /// Recognise Text Only from Mado's table result or failure: the image of the request Mado names, on this Mac
    /// (#878, #879 fix1 WI-1); a claim for an earlier request than the held image's gets nothing.
    private func recogniseTableRegionText(notification: String) {
        guard !termination.isQuitting else { return }  // quitting (#1290)
        tableSender.performTextOnly(notification: notification, claims: tableTextOnlyClaim) { [weak self] region in
            // A region that arrives after the quit started is not recognised and copies nothing (#1290 fix1, #1252).
            guard let self, !termination.isQuitting else { return }
            let ticket = textPresenter.ticket(visibleFrame: region.visibleFrame,
                                              clipboardCount: region.clipboardCount)
            Task { [weak self] in
                guard let self else { return }
                _ = try? await textPresenter.recognise(ticket: ticket, read: { (region.png, region.visibleFrame) },
                                                       willPresent: { [statusPanel] in statusPanel?.orderOut(nil) },
                                                       useCloud: false)
            }
        }
    }

    /// The request goes to Mado (CaptureTableSender); any failure leaves no region behind and shows the status line.
    private func sendToMado(_ send: @escaping @MainActor (CaptureTableSender) async -> CaptureTableSender.Failure?) {
        Task { [weak self] in await self?.deliverToMado(send) }
    }

    private func deliverToMado(_ send: @MainActor (CaptureTableSender) async -> CaptureTableSender.Failure?) async {
        guard await send(tableSender) != nil else { return }
        status?.stringValue = String(localized: "Couldn't open Mado")
        showStatus()
    }

    /// A Capture, selection or table request starts: notes the app the user was in (#973 fix2 r1, #977 fix1).
    private func noteFrontApp() {
        frontNote.captureStarted(front: Self.front(NSWorkspace.shared.frontmostApplication))
    }

    /// An app as the front-app note reads it; nil for no app.
    private static func front(_ app: NSRunningApplication?) -> CaptureFrontAppNote.Front? {
        app.map { CaptureFrontAppNote.Front(bundleID: $0.bundleIdentifier, processID: $0.processIdentifier,
                                            isHelper: $0 == NSRunningApplication.current,
                                            isRegular: $0.activationPolicy == .regular) }
    }

    /// The bar's 打开 Mado (#686): Mado comes to the front with a new or existing window, as its own reopen does.
    private func openMado() {
        guard !termination.isQuitting else { return }
        Task { [weak self] in
            guard let self else { return }
            do { try await mado.bringMadoForward() } catch {
                status?.stringValue = String(localized: "Couldn't open Mado")
                showStatus()
            }
        }
    }

    /// Nothing is reported once quitting (#1290 fix1): no status line, no System Settings.
    private func report(_ error: Error) {
        guard !termination.isQuitting else { return }
        switch error {
        case ScreenCaptureKitScreen.Failure.permissionNotAsked:
            status?.stringValue = String(localized: "Allow Mado in System Settings › Privacy & Security › Screen & System Audio Recording, then try Capture again.")
        case ScreenCaptureKitScreen.Failure.permissionDenied:
            status?.stringValue = String(localized: "Capture requires Screen & System Audio Recording, which is currently denied. System Settings has been opened.")
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        case CaptureSessionError.busy:
            status?.stringValue = String(localized: "Capture in progress")
        default:
            status?.stringValue = String(format: String(localized: "Capture failed: %@"), error.localizedDescription)
        }
        showStatus()
    }

    /// The status line fits its message (#878): the icon-only bar is too narrow for most of them. It keeps the bar's
    /// left edge and never gets narrower than the bar.
    private func showStatus() {
        guard let statusPanel, let status, let panel, !termination.isQuitting else { return }
        let width = max(panel.frame.width, ceil(status.fittingSize.width) + 20)
        statusPanel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.minY - 42, width: width, height: 36), display: false)
        status.frame = NSRect(x: 10, y: 7, width: width - 20, height: 22)
        statusPanel.orderFrontRegardless()
    }
}
