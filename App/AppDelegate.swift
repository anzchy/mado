import AppKit
import UniformTypeIdentifiers
import os
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

/// Mado's own activations on the table path, which must not reveal a viewer a marked launch holds (#1252, #1273).
@MainActor final class CaptureOwnActivation {
    static let shared = CaptureOwnActivation()
    private let clock: @MainActor () -> TimeInterval
    private var pendingUntil: TimeInterval = 0

    /// Table dialogs and result panels Mado has on screen; an activation while one is up is Mado's own.
    private let dialogs = NSHashTable<AnyObject>.weakObjects()

    init(clock: @escaping @MainActor () -> TimeInterval = CaptureContinuousClock.seconds) { self.clock = clock }

    /// Mado is about to activate itself. An active Mado gets no activation, so nothing is noted: a note left behind
    /// would take the user's next activation for Mado's own.
    func note(isActive: Bool) {
        guard !isActive else { return }
        pendingUntil = clock() + 1
    }
    func dialogShown(_ owner: AnyObject) { dialogs.add(owner) }
    func dialogGone(_ owner: AnyObject) { dialogs.remove(owner) }
    func take() -> Bool {
        let own = clock() <= pendingUntil || !dialogs.allObjects.isEmpty
        pendingUntil = 0
        return own
    }
}

#if DEBUG
struct AppDelegateProbeHooks {
    enum ProductEvent {
        case windowOpened, sessionRestored, recentItemsTouched, openURL
    }

    let arguments: [String]
    let runProbe: () -> Void
    let terminate: () -> Void
    let makeAccessServices: () -> Task<AccessServices, Error>
    let record: (ProductEvent) -> Void
}
#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let thumbnailCache = ThumbnailDiskCache()
    private lazy var imagePipeline = ImageIOPipeline(cacheTrace: UntestedNativeResourceSnapshotTrace(),
                                                     thumbnailCache: thumbnailCache)
    private lazy var memoryPressure = UntestedNativeMemoryPressureForwarder(pipeline: imagePipeline) { [weak self] level in
        self?.windowController?.memoryPressure(level != .normal)
    }
    private let displayPreferences = UserDefaultsDisplayPreferencesStore(defaults: .standard)
    private lazy var appearanceAdapter = WindowAppearanceAdapter(preferencesStore: displayPreferences)
    private lazy var motionPolicy = MotionPolicy(source: UntestedNativeReduceMotionSource())
    private var commandMenu: CommandMenu?
    private var settingsWindow: SettingsPanelWindow?
    private var diagnosticsWindow: DiagnosticsWindow?
    private(set) var shortcutWindow: ShortcutWindow?
    private var windowController: CanvasWindowController?
    private lazy var editQuit = EditQuitController { [weak self] in self?.windowController.map { [$0] } ?? [] }
    #if DEBUG && PICSEE_UI_TEST_FIXTURE
    private var uiTestFixtureRoot: URL?
    #endif
    private lazy var accessServices: Task<AccessServices, Error> = {
        #if DEBUG
        if let probeHooks { return probeHooks.makeAccessServices() }
        #endif
        let sha = Bundle.main.object(forInfoDictionaryKey: "MadoGitSHA") as? String ?? "unknown"
        #if DEBUG && PICSEE_UI_TEST_FIXTURE
        let fixtureRoot = uiTestFixtureRoot
        return Task.detached {
            if let fixtureRoot { return try AccessServices(buildSHA: sha, fixtureRoot: fixtureRoot) }
            return try AccessServices(buildSHA: sha)
        }
        #else
        return Task.detached { try AccessServices(buildSHA: sha) }
        #endif
    }()
    private let logger = Logger(subsystem: "io.github.anzchy.mado", category: "lifecycle")

    /// The #694 Capture hand-off store read on each Launch Services open (injectable for tests).
    private let annotateHandoff: any CaptureAnnotateHandoffPort
    #if DEBUG
    private let probeHooks: AppDelegateProbeHooks?
    init(probeHooks: AppDelegateProbeHooks? = nil,
         annotateHandoff: any CaptureAnnotateHandoffPort = CaptureAnnotateHandoffStores.shared()) {
        self.probeHooks = probeHooks
        self.annotateHandoff = annotateHandoff
        super.init()
    }
    #else
    init(annotateHandoff: any CaptureAnnotateHandoffPort = CaptureAnnotateHandoffStores.shared()) {
        self.annotateHandoff = annotateHandoff
        super.init()
    }
    #endif

    private var launchArguments: [String] {
        #if DEBUG
        if let probeHooks { return probeHooks.arguments }
        #endif
        return ProcessInfo.processInfo.arguments
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let sha = Bundle.main.object(forInfoDictionaryKey: "MadoGitSHA") as? String ?? "unknown"
        logger.notice("Mado launch git=\(sha, privacy: .public)")
        #if DEBUG
        if let probeHooks {
            if AccessProbeRunner.runIfRequested(
                arguments: probeHooks.arguments,
                runProbe: probeHooks.runProbe,
                terminate: probeHooks.terminate
            ) { return }
        } else if AccessProbeRunner.runIfRequested(arguments: launchArguments) { return }
        if let probeHooks {
            probeHooks.record(.windowOpened)
            probeHooks.record(.sessionRestored)
            probeHooks.record(.recentItemsTouched)
            return
        }
        #endif
        _ = memoryPressure
        Task { await CloudRecognitionAppServices.refreshCaptureAvailability() }
        #if DEBUG && PICSEE_UI_TEST_FIXTURE
        do {
            uiTestFixtureRoot = try UITestFixtureLaunch.prepare(arguments: ProcessInfo.processInfo.arguments,
                environment: ProcessInfo.processInfo.environment)
        } catch {
            logger.error("UI fixture staging failed: \(String(describing: error), privacy: .private)")
        }
        #endif
        Task { [weak self] in
            do { try await SettingsPanelWindow.restoreCaptureBarOnLaunch() }
            catch { self?.logger.error("Capture Bar restore failed: \(String(describing: error), privacy: .private)") }
        }

        commandMenu = CommandMenu(preferencesStore: displayPreferences,
                                  openWithoutWindow: { [weak self] in self?.viewer().route(.open, from: .menu) },
                                  openSettings: { [weak self] in self?.showSettings() },
                                  openDiagnostics: { [weak self] in self?.showDiagnostics() },
                                  openShortcuts: { [weak self] in self?.showShortcuts() })
        // Capture hand-offs use a one-shot App Group mark: sandboxed helpers cannot pass launch arguments.
        holdViewer(marked: Self.launchIsMarked(FileCaptureBackgroundLaunchMark.shared(container:
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CaptureBarIdentity.appGroupID)),
            now: Date()))
        if NSApp.isActive, launchActivation?.shouldShow(at: activationClock(), ownActivation: false) == true {
            deferredViewer = false
        }
        if !deferredViewer { viewer().showWindow(nil) }
        viewer().refreshRecents()
        #if DEBUG && PICSEE_UI_TEST_FIXTURE
        if let uiTestFixtureRoot { viewer().openGrantedFolder(uiTestFixtureRoot) }
        #endif
        if !deferredViewer { NSApplication.shared.activate(ignoringOtherApps: true) }
        // 截图并识别表格 (#878): the helper's requests, including one left before Mado was running. The app the user
        // was in before the capture helper is followed from here on, for the give-back (#973 fix2).
        FrontApps.start()
        CaptureTableReceiver.start()
        CaptureTextReceiver.start()
        if !deferredViewer { startUpdatesOnce() }
    }

    /// A hand-off launch kept the viewer back (#878 fix1 WI-3); the user opening Mado shows it, as a normal launch
    /// would have, and starts updates.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        logger.notice("reopen visible=\(flag, privacy: .public)")
        if deferredViewer {
            showDeferredViewer()
            return false
        }
        if flag { return true }
        let controller = viewer()
        if controller.window?.isMiniaturized == true { controller.window?.deminiaturize(nil) }
        controller.showWindow(nil)
        sender.activate(ignoringOtherApps: true)
        #if DEBUG
        issue841ActivationRequestForTest?()
        #endif
        return false
    }

    private func showDeferredViewer() {
        guard deferredViewer else { return }
        deferredViewer = false
        viewer().showWindow(nil)
        startUpdatesOnce()
    }

    /// Runs after the first window is front, so Sparkle's second-launch question opens on top of it (#359).
    private func startUpdatesOnce() {
        guard !updatesStarted, let updates else { return }
        updatesStarted = true
        updates.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        CaptureTextReceiver.shared.stopForTermination()
        #if DEBUG && PICSEE_UI_TEST_FIXTURE
        guard let uiTestFixtureRoot else { return }
        do { try UITestFixtureLaunch.removeRun(folder: uiTestFixtureRoot) }
        catch { logger.error("UI fixture cleanup failed: \(String(describing: error), privacy: .private)") }
        #endif
    }

    /// Returning to the foreground reconciles every watched folder (events may have been coalesced or lost),
    /// and a window whose watch failed rescans and subscribes again.
    func applicationDidBecomeActive(_ notification: Notification) {
        #if DEBUG
        if AccessProbeRunner.isRequested(arguments: launchArguments) { return }
        #endif
        if launchActivation?.shouldShow(at: activationClock(), ownActivation: ownActivation.take()) == true {
            showDeferredViewer()
        }
        let services = accessServices
        Task { try? await services.value.watch.reconcileAll() }
        windowController?.session.folderScan?.reconcileUnwatched()
        windowController?.reconcileStandaloneImage()
    }

    /// #1066: ⌘Q, logout and restart ask once over every window with unsaved edits (today at most one).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        editQuit.shouldTerminate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        #if DEBUG
        if AccessProbeRunner.isRequested(arguments: launchArguments) { return }
        #endif
        #if DEBUG
        if let probeHooks {
            probeHooks.record(.openURL)
            return
        }
        #endif
        // #694: a Capture opened by the thumbnail's 标注 left a one-shot record naming it in the App Group.
        // i694-fix1: one notice per open; the outcome and a coarse age only, never a path.
        let handoff = CaptureAnnotateHandoff.resolve(annotateHandoff, opened: urls, now: Date())
        logger.notice("capture annotate handoff outcome=\(handoff.outcome.rawValue, privacy: .public) age=\(handoff.ageBucket, privacy: .public)")
        viewer().openInput(urls, annotate: handoff.url)
        application.activate(ignoringOtherApps: true)
        if deferredViewer {
            deferredViewer = false
            startUpdatesOnce()
        }
    }

    private func viewer() -> CanvasWindowController {
        if let windowController { return windowController }
        let controller = CanvasWindowController(pipeline: imagePipeline, preferencesStore: displayPreferences, accessServices: accessServices, motionPolicy: motionPolicy)
        controller.appearanceAdapter = appearanceAdapter
        controller.onOpenRequest = { [weak self] in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image, .folder]
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            if panel.runModal() == .OK, let url = panel.url {
                if url.hasDirectoryPath { self?.viewer().openGrantedFolder(url) }
                else { self?.viewer().openInput([url]) }
            }
        }
        controller.menuTracking = { [weak self] in self?.commandMenu?.isTracking ?? false }
        controller.onRecentsChanged = { [weak self] folders in
            self?.commandMenu?.setRecentFolders(folders) { [weak self] folder in self?.viewer().openRecent(folder) }
        }
        windowController = controller
        return controller
    }

    /// Set before the app runs; started once at the end of launch and read once when the Settings window is first built.
    var updates: (any AppUpdatePort)?
    private var updatesStarted = false
    /// Launched for a table hand-off and not yet opened by the user (#878 fix1 WI-3).
    private var deferredViewer = false
    private var launchActivation: CaptureMarkedLaunchActivation?
    /// The clock of the marked launch's activation window; tests inject one.
    var activationClock: @MainActor () -> TimeInterval = CaptureContinuousClock.seconds
    /// Where the table path notes Mado's own activations; tests inject their own.
    var ownActivation = CaptureOwnActivation.shared

    /// Whether this launch serves a Capture hand-off: the helper's one-shot App Group mark, taken once (#1252,
    /// #1273; a sandboxed helper cannot pass launch arguments).
    static func launchIsMarked(_ mark: (any CaptureBackgroundLaunchMarkPort)?, now: Date) -> Bool {
        mark?.take(now: now) == true
    }

    /// A marked launch holds the viewer back until the user opens Mado.
    private func holdViewer(marked: Bool) {
        deferredViewer = marked
        launchActivation = CaptureMarkedLaunchActivation(heldByMark: marked, launchedAt: activationClock())
    }

    #if DEBUG
    /// Test seam for a Launch Services table hand-off without starting app-wide receivers.
    func issue841PrepareDeferredViewerForTest() { deferredViewer = true }
    /// Test seam for a marked launch (#1273 fix1): the viewer is held and the activation window starts now.
    func issue1273BeginMarkedLaunchForTest() { holdViewer(marked: true) }
    var issue1273ViewerHeldForTest: Bool { deferredViewer }
    var issue841ActivationRequestForTest: (() -> Void)?
    #endif

    func makeSettingsWindow(defaults: UserDefaults = .standard,
                            cloudRecognition: CloudRecognitionSettingsEnvironment? = nil,
                            tableRecognition: TableRecognitionSettingsEnvironment? = nil) -> SettingsPanelWindow {
        SettingsPanelWindow(cache: thumbnailCache, appearanceAdapter: appearanceAdapter,
                            preferencesStore: displayPreferences, defaults: defaults, updates: updates,
                            cloudRecognition: cloudRecognition, tableRecognition: tableRecognition)
    }

    private func showSettings() {
        if settingsWindow == nil {
            // Only the real Settings window reads and writes the keychain keys (#689, #871).
            settingsWindow = makeSettingsWindow(cloudRecognition: .live, tableRecognition: .live)
        }
        settingsWindow?.show()
    }

    /// Settings › 截图 at one group: where Recognise Table's first-use dialogs send the user (#877).
    func showSettings(revealing group: SettingsCaptureGroup) {
        showSettings()
        settingsWindow?.reveal(group)
    }

    private func showDiagnostics() {
        if diagnosticsWindow == nil {
            diagnosticsWindow = DiagnosticsWindow(source: imagePipeline, appearanceAdapter: appearanceAdapter)
        }
        diagnosticsWindow?.show()
    }

    func showShortcuts() {
        if shortcutWindow == nil, let mainMenu = NSApp.mainMenu {
            shortcutWindow = ShortcutWindow(menu: mainMenu, appearanceAdapter: appearanceAdapter)
        }
        shortcutWindow?.show()
    }
}

/// Untested native forwarding only; injected source behavior is covered in MadoMacUI.
@MainActor private final class UntestedNativeReduceMotionSource: NSObject, ReduceMotionSource {
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var onChange: (@MainActor () -> Void)?
    override init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changed(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    @objc private func changed(_ notification: Notification) { onChange?() }
}
