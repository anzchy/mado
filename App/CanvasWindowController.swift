import AppKit
import os
import MadoCore
import MadoApplication
import MadoMacUI
import MadoInfrastructure
import SwiftUI
import Observation
import Darwin
import UniformTypeIdentifiers

/// Keep the resolved lease location when its actual file open/read fails during a rename race.
private struct FileGrantProbeFailure: Error {
    let url: URL
    let underlying: any Error
}

/// The file-grant subscription owns its wake token, including the foreground-only vnode fallback.
private final class FileGrantWakeObservation: @unchecked Sendable {
    private let center = NSWorkspace.shared.notificationCenter
    private let token: any NSObjectProtocol
    init(handler: @escaping @Sendable () -> Void) {
        token = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in handler() }
    }
    deinit { center.removeObserver(token) }
}

/// Window intent is isolated; decode admission and buffers are shared by the pipeline.
@MainActor
final class CanvasWindowController: NSWindowController, NSWindowDelegate {
    /// Internal for Annotate Mode's strip reserve and overlay (#690).
    let canvas: CanvasInputBridge
    private let filesystemLogger = Logger(subsystem: "io.github.anzchy.mado", category: "filesystem")
    private let pipeline: any ImagePipeline
    private var fileURL: URL?
    struct WaitingAccessPosition {
        let rootID: AccessRootID
        let folderURL: URL
        let currentItemID: ItemID?
        let currentImageURL: URL?
        var wasViewing: Bool
        let conditions: FolderViewConditions
        let recursive: Bool
        let searchTerm: String
        let scrollOffset: NSPoint
        var counter: UInt64
        var folderReference: AccessFolderRecoveryReference?
        var resourceIdentifier: String?
        var recoveryIdentifier: String?
        var automaticRecovery = true
    }
    private(set) var waitingAccessPosition: WaitingAccessPosition?
    private(set) var accessLossCause: AccessLossCause?
    private var presentationRootID: AccessRootID?
    private var accessMonitor: AccessMonitor?
    private var accessObserver: UUID?
    private var accessReadinessObserver: UUID?
    private var accessRecoveryTask: Task<Void, Never>?
    private var accessRecoveryID: UUID?
    private var accessRecoveryScan: FolderScanCoordinator?
    private var pendingAccessRecovery = false
    private var folderRecoveryReference: AccessFolderRecoveryReference?
    private var folderRecoveryURLs: Set<URL> = []
    private var accessAttachmentTask: Task<Void, Never>?
    private var accessAttachmentGeneration = UUID()
    private var scanReadContext: AccessMonitor.ReadContext?
    private var presentationReadContext: AccessMonitor.ReadContext?
    private var generation: UUID { session.imageLoader.generation }
    private let accessIntent = AccessIntent()
    private let inputIntent = AccessIntent()
    /// #1222 fix1: the window's current input open request; a save HUD held back for the next image belongs to it.
    var annotateInputRequest: AccessOperation { inputIntent.current }
    private let rootScanAdmission = RootScanAdmission()

    /// Internal so Annotate Mode can step the viewer chrome aside (#690).
    var chromeOverlay: ViewerChromeOverlay!
    var cropBar: ViewerCropBar!
    private var stateHost: ViewerStateHost!
    private var lostAccessView: LostAccessStateView!
    private struct ReboundLocation {
        let result: AccessRebindResult
        let position: WaitingAccessPosition
        let volumeUUID: String?
    }
    private var reboundLocation: ReboundLocation?
    private var rebindStrip: AccessRebindStripView?
    private var undoRebindBusy = false
    var accessTransactionFailureReporter: (AccessRootID, String, String) -> Void = { root, stage, kind in
        AccessDiagnostics().emit("AccessTransactionUI root=\(root.rawValue.uuidString) stage=\(stage) outcome=error kind=\(kind)")
        NSSound.beep()
    }

    private var accessAnnouncementTask: Task<Void, Never>?
    private var retryIntent: ViewerRetryIntent?
    private var retryFromFolderScan = false
    private let chromeTimer = ChromeTimerAdapter()
    private var chromeEvents: ChromeEventBridge?
    private var chromeGeneration: UUID?
    private var chromeHasImage = false
    private var gridProjection = FolderGridProjection()
    private var viewedRefreshVersion: SnapshotVersion?
    private let gridSearch = GridSearchState()
    private let searchProjection = GridSearchProjectionScheduler()
    private var gridView: GridBrowserView!
    var fileRevealer: any FileRevealing = WorkspaceFileRevealer()
    var pathCopier: any PathCopying = PasteboardPathCopier()
    private var activeImageContextMenu: GridImageContextMenu?
    private var imageContextActionTask: Task<Void, Never>?
    private var imageContextActionGeneration = UUID()
    private var imageContextWindowClosed = false
    private var gridShell: GridShellView!
    private var sidebarTreeTask: Task<Void, Never>?
    private var sidebarLoader: SidebarFolderLoadSession?
    private var sidebarTreeGeneration = UUID()
    private var sidebarWatchSubscription: (any FolderWatchSubscription)?
    private var sidebarWatchGeneration: UUID?
    var sidebarBrowserOverride: SidebarFolderBrowser?
    /// Tests swap the folder lister; the controller still builds and observes its own coordinators.
    var folderScanningOverride: (any FolderScanning)?
    /// #1222 fix1b (tests only; nil in production): awaited inside an input open's probe, after the open noted the
    /// navigation and the load it started from, so a test can browse while the probe is still out.
    var inputProbeHold: (@Sendable (URL) async -> Void)?
    /// #1239 fix1 (tests only; nil in production): called once an input open's work has ended, whatever it decided, so a
    /// test can check that a late probe opened nothing without waiting a fixed time.
    var inputOpenFinished: (@MainActor ([URL]) -> Void)?
    /// #1239 fix3 (tests only; nil in production): awaited by a folder entry's task just before its scan begins, so a
    /// test can open an image while the entry is about to read.
    var folderScanBeginHold: (@MainActor () async -> Void)?
    /// #600: tests watch each folder-open task start, scan, finish or get rejected. Nil in production; never logged.
    var folderOpenLifecycleObserver: (@MainActor (FolderOpenLifecycleEvent) -> Void)?
    private var folderOpenTaskCount = 0
    /// Tests answer the folder grant prompt in place of the alert and system open panel.
    var folderGrantPromptOverride: ((_ folder: URL, _ selected: @escaping (URL) -> Void) -> Void)?
    /// Tests answer the prompt with its wording and its decline path (#686), in place of the alert and open panel.
    var folderGrantRequestOverride: ((FolderGrantPromptRequest) -> Void)?
    /// #686: whether ←/→ on an image outside every Access Root is in the Capture Folder the helper publishes in the
    /// App Group (none while the App Group holds no value), and which Capture Folders were declined in this Mado
    /// session. Tests replace it.
    lazy var captureFolderGate: CaptureFolderGrantGate = {
        let preferences = UserDefaultsCaptureFolderPreferences.shared()
        // The real home folder: in the sandbox NSHomeDirectory() is the container.
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir), isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return CaptureFolderGrantGate(record: { await preferences?.publishedFolderRecord() }, home: home)
    }()
    private var sidebarKnownCounts: [URL: Int] = [:]
    // A failed main read retains its parent's tree throughout Retry, until a complete main snapshot wins.
    private var sidebarFailedReadFolder: URL?
    // The incoming/main read owns its count mask independently of sidebar selection.
    private var readingFolderOwner: URL?
    private var awaitingFolderReadStart = false
    private func setReadingFolderOwner(_ folder: URL?, awaitingStart: Bool = false) {
        readingFolderOwner = folder
        awaitingFolderReadStart = awaitingStart
        gridShell.readingFolderURL = folder
    }
    func completeGridDisplay(_ snapshot: FolderSnapshot, currentItemID: ItemID?, offset: NSPoint?) {
        guard waitingAccessPosition == nil, scanReadContext?.permit.isCurrent != false else { return }
        setReadingFolderOwner(nil)
        searchProjection.cancel()
        let filtered = gridSearch.project(snapshot)
        let current = currentItemID ?? gridSearch.currentItemID(in: filtered, currentItemID: gridView.currentItemID)
        session.updateItems(filtered.navigationEntries.map(\.itemID),
            sourceVersion: .init(snapshot.version.generation))
        presentation.showCompletedGrid(filtered, selection: session.selection,
            currentItemID: current, offset: offset)
        pendingGridCurrentItemID = nil
        if let current = gridView.currentItemID { session.focus(current) }
        gridShell.showSearchEmpty(!gridSearch.term.isEmpty && filtered.navigationEntries.isEmpty, term: gridSearch.term)
        gridShell.setSearchStatus(resultCount: filtered.navigationEntries.count, term: gridSearch.term)
        layoutRebindStrip()
    }
    private var presentation: GridViewerPresentation!
    private var gridFolderRoot: AccessRootID?
    private var latestRecents: [RecentFolder] = []
    private var viewerEmptyFolderChildren: URL?
    private var gridFolderURL: URL?
    private var gridPreviewScrollOffset: NSPoint?
    private var folderEntryRestore: ((FolderEntryRestoreTarget) -> Void)?
    private var pendingGridCurrentItemID: ItemID?
    let session: ViewerSession
    let inspector: InspectorModel
    private let motionPolicy: MotionPolicy
    private let router = CommandRouter()
    let accessServices: Task<AccessServices, Error>
    private var navigationTask: Task<Void, Never>?
    private var standaloneGrantURL: URL?
    private var standaloneWake: FileGrantWakeObservation?
    private var standaloneReadInput: AccessOperation?
    private var standaloneReadProbe: Task<Void, Never>?
    private var fileReconnectionContext: (original: URL, setMember: URL?, access: AccessOperation, input: AccessOperation)?
    private var standaloneWatch: (any DispatchSourceFileSystemObject)?
    private var standaloneWatchTask: Task<Void, Never>?
    private let standaloneWatchFallback = FileGrantWatchFallback()
    private var standaloneReconcileTask: Task<Void, Never>?
    private var standaloneReconcilePending = false
    private var standaloneRecheckAfterOpen = false
    /// #785 diagnostic seam: tests record which path asked for the reconnect sheet and why. Nil in production.
    var fileReconnectionTrace: ((String) -> Void)?
    /// #785 test seams, unchanged in production: the read probe a loader failure was deferred to, and the File
    /// Grant watch opener (a test that returns -1 runs the existing foreground-only mode without a vnode watch).
    var fileGrantReadFailureDeferred: ((Task<Void, Never>) -> Void)?
    var fileGrantWatchOpener: @Sendable (URL) -> Int32 = { Darwin.open($0.path, O_EVTONLY) }
    var onRecentsChanged: (([RecentFolder]) -> Void)?
    var canNavigate: Bool { fileURL != nil && window?.attachedSheet == nil }
    /// The grid surface; the shell also shows in the viewer as its sidebar (#444), which is not the grid.
    var gridShellVisible: Bool { gridShell != nil && gridShell.isGridSurface }
    /// ⌃⌘S: the grid's sidebar, or the viewer's sidebar beside a preview entered from the grid (one shared visibility).
    var sidebarToggleAvailable: Bool { gridShellVisible || session.canToggleViewerSidebar }
    /// The viewer's own sidebar state for the View menu item; nil elsewhere (the menu reads the grid's preference).
    var viewerSidebarMenuState: Bool? { session.canToggleViewerSidebar ? session.isViewerSidebarShown : nil }
    func toggleGridSidebar() {
        if gridShellVisible { gridShell.toggleSidebar() }
        else { session.perform(intent: .toggleSidebar) }
    }
    var gridSearchAvailable: Bool { gridShellVisible && !gridView.isHidden && gridShell.searchAvailable }
    private var inspectorHost: NSHostingView<MotionPolicyContent<InspectorPanel>>!
    private var inspectorOverlayMode = false
    var onOpenRequest: (() -> Void)?
    var accessAnnouncementObserver: ((String) -> Void)?
    var menuTracking: () -> Bool = { false }
    var appearanceAdapter: WindowAppearanceAdapter?
    // #690 Annotate Mode wiring lives in CanvasWindowController+Annotate.swift.
    lazy var annotateUI: any AnnotateNativeUI = InWindowAnnotateUI(controller: self)
    /// Page 39's views while Annotate Mode is on (#690 WI-6).
    var annotateViews = AnnotateWindowViews()
    lazy var recogniseTextAdapter = ViewerRecogniseTextAdapter(controller: self)
    lazy var recogniseTableAdapter = ViewerRecogniseTableAdapter(controller: self)
    lazy var selectTextAdapter = ViewerSelectTextAdapter(controller: self)
    /// #690 fix r1: flattening for ⌘S and ⌘C; tests replace it to prove it runs off the main actor.
    var annotateFlatten: @Sendable (CGImage, Int, [AnnotationMark], CGRect?) throws -> CGImage = AnnotationFlattener.flatten
    /// #693 fix r1: reads the original for the overlay's redaction patches; tests replace it to hold or fail the read.
    var annotateRedactionSourceRead: (@MainActor (URL) async -> AnnotationOverlayView.RedactionSource?)?
    /// #1223: reads the access 存储's title asks the save rule with; tests replace it to hold or change the answer.
    var annotateSaveAccessRead: (@MainActor (URL) async -> AnnotatedCopyAccess?)?
    var annotateSaveTask: Task<Void, Never>?
    /// #1061: the Viewer copy uses an independent encoder and writer hook so native tests can hold the operation.
    var editedCopyEngine: any ExportEngine = ExportEncoder()
    var editedCopyWriterHook: ExportWriter.StepHook?
    var editedCopyTask: Task<SaveEditedCopyResult, Never>? {
        didSet { editedCopyTaskChanged(editedCopyTask, previous: oldValue) }
    }
    /// #1065: the window's Edit Session and its departure (CanvasWindowController+EditSession.swift).
    let editState = EditSessionWindowState()
    /// #1050 fix 2: looks up the Edit menu's Undo/Redo titles in the App's catalog; tests read another language's.
    var localizeUndoTitle: (String) -> String = { key in Bundle.main.localizedString(forKey: key, value: nil, table: nil) }
    var editedCopyInFlight: UUID?
    var editedCopySequence: (source: URL, generation: UUID, nextNumber: Int)?
    var editedCopyPanel: (@MainActor (URL, String, UTType, NSWindow?) async -> URL?)?
    var editedCopyFeedback: (@MainActor (SaveEditedCopyResult) -> Void)?
    var annotatePendingLeave: AnnotatePendingLeave?
    var annotatePasteboard: NSPasteboard = .general
    /// #1221: the copy's busy look and Result HUD count time on this clock; tests advance it by hand.
    lazy var annotateFeedbackClock: any AnnotateFeedbackClock = MainQueueFeedbackClock()
    /// #1221: renders the copied image from the click's snapshot; nil decodes and flattens the original. Tests suspend
    /// or fail it.
    var annotateCopyRender: (@MainActor (URL, [AnnotationMark], CGRect?) async -> Result<CGImage, AnnotatedCopyError>)?
    /// #1237: encodes the copied image for the clipboard; nil uses `annotateClipboardEncoder`. Tests hold or refuse it.
    var annotateCopyEncode: (@MainActor (CGImage, Int) async -> AnnotatedCopyClipboardPayload?)?
    /// #1237 fix1 M2: runs one clipboard encode at a time, off the main actor; tests watch their own.
    var annotateClipboardEncoder = AnnotatedCopyClipboardEncoder.shared
    /// #1237: the largest clipboard data, in bytes, a copy may write; tests lower it.
    var annotateClipboardLimit = AnnotatedCopyClipboard.pasteboardLimit
    /// #1221: clears the pasteboard and writes the copy; false when the write was refused. Tests make it refuse.
    var annotateClipboardWrite: @MainActor (NSPasteboard, [any NSPasteboardWriting]) -> Bool = { pasteboard, objects in
        pasteboard.clearContents()
        return pasteboard.writeObjects(objects)
    }
    /// #1221: the VoiceOver announcement of a Result HUD; tests count it.
    var annotateAnnounce: @MainActor (String, NSWindow?) -> Void = { message, window in
        NSAccessibility.post(element: window ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    /// #1222: runs one Annotated Copy save; nil plans, writes and asks as usual. Tests suspend or fail it.
    var annotateSaveRun: (@MainActor (AnnotateSaveRequest) async -> AnnotateSaveResult)?
    /// 在访达中显示 on page 39's confirmation; tests record it instead of driving Finder.
    var annotateRevealInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    override func showWindow(_ sender: Any?) {
        imageContextWindowClosed = false
        attachAccessMonitor()
        if let window { appearanceAdapter?.register(window) }
        super.showWindow(sender)
    }

    /// Under memory pressure the grid keeps only visible thumbnails; prefetch resumes when it ends.
    func memoryPressure(_ active: Bool) { gridView.setMemoryPressure(active) }

    init(pipeline: any ImagePipeline, preferencesStore: any DisplayPreferencesStore, accessServices: Task<AccessServices, Error>,
         motionPolicy: MotionPolicy, inspectorReader: (any InspectorMetadataReading)? = nil) {
        self.pipeline = pipeline
        self.accessServices = accessServices
        session = ViewerSession(preferencesStore: preferencesStore, imageLoader: ViewerImageLoader(trace: NativeFirstPreviewTrace(), presentation: pipeline as? any ImagePresentationPinning))
        canvas = CanvasInputBridge(frame: .zero, session: session)
        inspector = InspectorModel(reader: inspectorReader ?? WindowInspectorReader(services: accessServices, pipeline: pipeline))
        self.motionPolicy = motionPolicy
        let window = CommandWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        WindowImageTitle.apply(to: window, imageURL: nil)
        window.titlebarAppearsTransparent = true
        window.acceptsMouseMovedEvents = true
        window.autorecalculatesKeyViewLoop = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.center()
        super.init(window: window)
        session.host = self
        session.imageLoader.host = self
        bindFileGrantInspectorFailure(input: inputIntent.current)
        window.delegate = self
        let content = ViewerDropView(frame: window.contentView!.bounds,
            acceptsDrop: { [weak window] in window?.attachedSheet == nil },
            onDrop: { [weak self] in self?.openInput($0) })
        content.wantsLayer = true
        canvas.frame = content.bounds
        canvas.autoresizingMask = [.width, .height]
        canvas.focusRingType = .exterior
        canvas.setAccessibilityIdentifier("viewer.canvas")
        content.addSubview(canvas)
        stateHost = ViewerStateHost(frame: content.bounds, session: session)
        stateHost.autoresizingMask = [.width, .height]
        content.onDragActive = { [weak self] active in self?.stateHost?.setFirstLaunchDragActive(active) }
        stateHost.onRetry = { [weak self] in
            self?.retryIntent?.reopen { url, request in
                guard let self else { return }
                self.session.supersedePendingInput()
                let retainsFolder = self.session.folderScan?.preservesPresentationAuthorityForRetry(url, accessRequest: request) == true
                self.open(url, accessRequest: request, fromFolderScan: self.retryFromFolderScan || retainsFolder)
            }
        }
        stateHost.onCancelFolderReading = { [weak self] in self?.cancelFolderEntry() }
        content.addSubview(stateHost)
        let dragStrip = ChromeDragStrip(frame: NSRect(x: 0, y: content.bounds.height - 28, width: content.bounds.width, height: 28))
        dragStrip.autoresizingMask = [.width, .minYMargin]
        dragStrip.setAccessibilityIdentifier("chrome.drag-strip")
        content.addSubview(dragStrip)
        inspectorHost = NSHostingView(rootView: inspectorRootView(overlay: false))
        inspectorHost.frame = InspectorPanelLayout.frame(in: content.bounds, grid: false)
        inspectorHost.autoresizingMask = [.minXMargin, .height]
        inspectorHost.isHidden = true
        content.addSubview(inspectorHost)
        // #331: the Home (page 21) shows only its centre; the viewer controls come back once an image opens.
        chromeOverlay = ViewerChromeOverlay(frame: content.bounds, session: session, motionPolicy: motionPolicy,
                                            hidesOnHome: true)
        chromeOverlay.autoresizingMask = [.width, .height]
        chromeOverlay.setAccessibilityIdentifier("chrome.tools")
        chromeOverlay.menuPresenter = PopUpChromeMenuPresenter()
        // #444: 更多 lists the App menu's implemented viewer items for this window's image.
        chromeOverlay.moreMenuProvider = { [weak self] in
            guard let self, let owner = (NSApp.mainMenu as? CommandMainMenu)?.commandOwner else { return nil }
            return owner.makeViewerMoreMenu(fileName: self.session.imageLoader.fileURL?.lastPathComponent)
        }
        content.addSubview(chromeOverlay)
        canvas.onBackdropChange = { [weak self] frame in
            self?.chromeOverlay?.setBackdropFrame(frame)
            self?.annotateBackdropChanged(frame)
            self?.selectTextAdapter.backdropChanged(frame)
        }
        chromeOverlay.setBackdropFrame(canvas.backdropFrame)
        gridShell = GridShellView(frame: NSRect(x: 0, y: 0, width: content.bounds.width,
                                                height: content.bounds.height - 28), preferencesStore: preferencesStore)
        gridShell.autoresizingMask = [.width, .height]
        gridShell.isHidden = true
        gridShell.onSearchChange = { [weak self] term in self?.updateGridSearch(term) }
        gridShell.onSelectFolder = { [weak self] folder in
            // A viewer page-22 tile has no grid root yet; the empty folder's scan root covers its children.
            guard let self, let rootID = self.gridFolderRoot ?? self.session.folderScan?.sourceSnapshot?.version.rootID
            else { return }
            guard self.editAllowsImageChange(retry: { [weak self] in self?.gridShell.onSelectFolder?(folder) }) else { return }
            self.openFolder(folder, rootID: rootID)
        }
        gridShell.session = session
        gridShell.onOpenRecent = { [weak self] folder in self?.openRecent(folder) }
        gridShell.onDropFolders = { [weak self] urls in self?.openInput(urls) }
        gridShell.mirrorEmptyFolderPage(to: stateHost)
        gridShell.onSort = { [weak self] action in self?.applyGridSort(action) }
        gridShell.onOpenSortMenu = { button, menu in
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        }
        gridShell.sortConditions = { [weak self] in self?.session.folderConditions ?? .init() }
        content.addSubview(gridShell)
        gridView = GridBrowserView(frame: NSRect(origin: .zero, size: gridShell.mainFrame.size))
        gridView.thumbnailLoader = { [accessServices, pipeline] entry, rootID, coverage, priority in
            let services = try await accessServices.value
            let context = try await services.monitor.readContext(for: rootID)
            do {
                let source = try await AccessImageSource.open(.root(rootID, file: entry.url),
                    access: services.files, pipeline: pipeline, accessPermit: context.permit)
                do {
                    let result = try await source.image(covering: coverage, priority: priority)
                    await source.close()
                    try Task.checkCancellation()
                    try context.permit.check()
                    return result
                } catch { await source.close(); throw error }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    await services.monitor.reportReadFailure(rootID, from: context.stamp, error: error, file: entry.url)
                }
                throw error
            }
        }
        gridView.thumbnailPinning = pipeline as? any ImagePresentationPinning
        gridView.thumbnailPrefetchResumption = pipeline as? any PrefetchResuming
        gridView.autoresizingMask = [.width, .height]
        gridView.isHidden = true
        gridView.setAccessibilityHidden(true)
        gridView.onSelect = { [weak self] id in
            self?.gridSearch.userChoseCurrentItem(id)
            self?.session.select(id)
        }
        gridView.onSelectionGesture = { [weak self] id, modifier in
            guard let self else { return BrowserSelection() }
            self.session.select(id, modifier: modifier)
            self.syncInspector()
            return self.session.selection
        }
        gridView.onClearSelection = { [weak self] in
            self?.session.clearSelection()
            self?.syncInspector()
            return self?.session.selection ?? BrowserSelection()
        }
        gridView.onCurrentChange = { [weak self] id in
            self?.session.focus(id)
            self?.syncInspector()
        }
        gridView.onContextMenu = { [weak self] id in self?.makeGridImageContextMenu(for: id) }
        gridView.onContextEntriesChange = { [weak self] in self?.activeImageContextMenu?.updateAvailability() }
        gridView.onDeselect = { [weak self] in
            guard let self else { return }
            self.session.clearSelection()
            self.gridView.synchronizeSelection(self.session.selection)
        }
        gridShell.mainContent.addSubview(gridView)
        lostAccessView = LostAccessStateView(frame: gridShell.mainContent.bounds)
        lostAccessView.autoresizingMask = [.width, .height]
        lostAccessView.isHidden = true
        lostAccessView.setAccessibilityHidden(true)
        lostAccessView.onReselectFolder = { [weak self] in self?.chooseAccessFolder(reselect: true) }
        lostAccessView.onChooseAnotherFolder = { [weak self] in self?.chooseAccessFolder(reselect: false) }
        gridShell.mainContent.addSubview(lostAccessView)
        observeAccessMotionPolicy()
        observeAnnotateMode()
        observeEditSessionInputs()
        content.addSubview(stateHost, positioned: .above, relativeTo: gridShell)
        content.addSubview(inspectorHost, positioned: .above, relativeTo: stateHost)
        content.addSubview(chromeOverlay, positioned: .above, relativeTo: inspectorHost)
        cropBar = ViewerCropBar(frame: content.bounds)
        cropBar.autoresizingMask = [.width, .height]
        cropBar.isHidden = true
        cropBar.setAccessibilityIdentifier("viewer.crop.bar")
        cropBar.onCancel = { [weak self] in self?.cancelCrop() }
        cropBar.onAccept = { [weak self] in self?.acceptCrop() }
        cropBar.onTab = { [weak self] reverse in self?.cropTab(reverse: reverse) }
        content.addSubview(cropBar, positioned: .above, relativeTo: chromeOverlay)
        canvas.onCropChange = { [weak self] in self?.syncCropBar() }
        presentation = GridViewerPresentation(canvas: canvas, chrome: chromeOverlay, state: stateHost,
            grid: gridView, inspector: inspectorHost, shell: gridShell)
        let trailingKeyViews = chromeOverlay.trailingKeyViews
        chromeOverlay.trailingKeyViews = { [weak self] in
            trailingKeyViews() + (self?.recogniseTextAdapter.trailingKeyViews ?? [])
        }
        let sidebarKeyViewsChanged = gridShell.onViewerSidebarKeyViewsChange
        gridShell.onViewerSidebarKeyViewsChange = { [weak self] in
            sidebarKeyViewsChanged?()
            self?.relinkRecogniseTextNotice()
        }
        let previousMainFrameChange = gridShell.onMainFrameChange
        gridShell.onMainFrameChange = { [weak self] frame in
            previousMainFrameChange?(frame)
            self?.layoutRebindStrip()
        }
        // The shell resets main-content frames on every layout pass, not only when the main frame moves.
        gridShell.onMainContentLayout = { [weak self] in self?.placeRebindStrip() }
        window.contentView = content
        chromeOverlay.linkKeyViews(to: canvas)
        stateHost.linkKeyViews(to: canvas, chrome: chromeOverlay)
        inspectorHost.nextKeyView = canvas
        session.chromeHost = self
        session.installChromeScheduler(chromeTimer)
        chromeEvents = ChromeEventBridge(window: window, overlay: chromeOverlay, timer: chromeTimer)
        window.makeFirstResponder(canvas)
        window.preserveResponder = { [weak self] responder in
            guard let self else { return false }
            // While the panel opens, the Inspector's focus replay must not take the editor's keys (#687b r2). An
            // intentional move is let through: the panel's own Tab (#687 fix r5) or a click in the Inspector.
            if self.recogniseTextAdapter.panelEditor != nil, !self.recogniseTextAdapter.allowsInspectorFocus,
               self.window?.currentEvent?.type != .leftMouseDown,
               let view = responder as? NSView,
               view === self.inspectorHost || view.isDescendant(of: self.inspectorHost) {
                return true
            }
            return responder === self.canvas && self.session.inspectorFocus.focus != .canvas
                && self.window?.firstResponder !== self.recogniseTextAdapter.focusableNotice
        }
        window.didChangeResponder = { [weak self] in
            guard let self else { return }
            // SwiftUI briefly resigns its field editor to the window while clearing FocusState.
            // It is not panel focus; preserving canvas intent lets the field-release callback restore it.
            guard self.window?.firstResponder !== self.window else { return }
            self.session.updateFocus(self.focusContext)
        }
        window.consumeKey = { [weak self] event in self?.consumePanelKey(event) ?? false }
        // #692 fix r3: while a text mark is typed the window keeps undo:/redo:, which carry out the field editor's
        // typing undo; otherwise Annotate Mode's Undo/Redo go on to the controller and act on the marks.
        // #1050 fix 2: the viewer with an image hands them on too, so the controller's titles and guards (crop draft,
        // held save, departure alert) apply, except while a text field of the window is typed. The grid and a
        // window without an image keep NSWindow's own.
        window.yieldsUndoRedo = { [weak self] in
            guard let self else { return false }
            if self.session.isAnnotating { return self.annotateViews.overlay?.isEditingText != true }
            guard !self.gridShellVisible, !self.canvas.isHidden, self.canvas.hasImage else { return false }
            return !(self.window?.firstResponder is NSText)
        }
        window.observeMouseDown = { [weak self, weak window] event in
            guard let self else { return }
            // AppKit asks to focus the hit view before delivering mouseDown. Release the
            // Session's tool/panel focus guard only for a primary press that hits the canvas.
            // A non-key window's first press may only activate it and retain the tool responder.
            if event.type == .leftMouseDown, window?.isKeyWindow == true, let content = window?.contentView,
               let parent = content.superview,
               content.hitTest(parent.convert(event.locationInWindow, from: nil)) === self.canvas {
                self.session.updateFocus(.canvas)
            }
            self.gridShell?.dismissDisplayPanel(forMouseDown: event)
        }
        canvas.pointerIsOverPanel = { [weak self] in
            guard let self, !self.inspectorHost.isHidden, let window = self.window else { return false }
            return self.inspectorHost.bounds.contains(
                self.inspectorHost.convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
        // Explicit opens change generation; revision retries within a decode retain it.
        canvas.openingGeneration = { [weak self] in self?.generation ?? UUID() }
        canvas.onCanvasFocus = { [weak self] in self?.session.updateFocus(.canvas) }
        canvas.onTab = { [weak self] reverse in
            guard let self else { return }
            if self.session.hasCropDraft { self.cropTab(reverse: reverse) }
            else { self.session.tab(reverse: reverse) }
        }
        canvas.onCommand = { [weak self] id in self?.route(id, from: .key) ?? false }
        installSelectTextInput()
        canvas.onResolutionNeeded = { [weak self] maximum in
            guard let self else { return }
            let wasSettled = self.session.imageLoader.phase == .settled
            self.session.requireImageResolution(maximum)
            if wasSettled, self.session.imageLoader.phase == .refining,
               self.standaloneGrantURL != nil, self.presentationRootID == nil {
                // A genuinely new detail demand may renew authority; an in-flight read may not.
                self.standaloneReadInput = self.inputIntent.current
            }
        }
        attachAccessMonitor()
    }

    private func observeAccessMotionPolicy() {
        withObservationTracking {
            lostAccessView.reduceMotion = motionPolicy.reduceMotion
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeAccessMotionPolicy() }
        }
    }

    private func attachAccessMonitor() {
        guard accessObserver == nil, accessAttachmentTask == nil else { return }
        let attachment = accessAttachmentGeneration
        accessAttachmentTask = Task { @MainActor [weak self, accessServices] in
            guard let services = try? await accessServices.value, let self,
                  !Task.isCancelled, self.accessAttachmentGeneration == attachment else { return }
            let monitor = services.monitor
            self.bindAccessMonitor(monitor)
            await monitor.start()
            guard !Task.isCancelled, self.accessAttachmentGeneration == attachment else { return }
            self.accessAttachmentTask = nil
            self.applyCurrentAccessState()
        }
    }
    private func bindAccessMonitor(_ monitor: AccessMonitor) {
        guard accessObserver == nil else { return }
        accessMonitor = monitor
        accessObserver = monitor.state.observe { [weak self] change in
            guard let self else { return }
            switch change {
            case .lost(let id, let counter): self.handleAccessLoss(id, counter: counter)
            case .recovered(let id, let counter): self.recoverWaitingAccess(id, counter: counter)
            }
        }
        accessReadinessObserver = monitor.observeReadiness { [weak self] id in
            guard let self, let counter = self.accessMonitor?.state.snapshot(for: id)?.counter else { return }
            self.recoverWaitingAccess(id, counter: counter)
        }
    }
    private func applyCurrentAccessState() {
        guard let root = gridFolderRoot ?? presentationRootID,
              let snapshot = accessMonitor?.state.snapshot(for: root),
              case .lost = snapshot.availability else { return }
        handleAccessLoss(root, counter: snapshot.counter)
    }
    private func leaveWaitingAccess(endedRoot: AccessRootID? = nil) {
        if let root = endedRoot ?? waitingAccessPosition?.rootID {
            accessMonitor?.endWaiting(root, window: ObjectIdentifier(self))
        }
        accessRecoveryID = nil
        accessRecoveryTask?.cancel(); accessRecoveryTask = nil
        accessRecoveryScan?.end(); accessRecoveryScan = nil
        pendingAccessRecovery = false
        accessAnnouncementTask?.cancel(); accessAnnouncementTask = nil
        waitingAccessPosition = nil
        accessLossCause = nil
        lostAccessView?.isHidden = true
        lostAccessView?.setAccessibilityHidden(true)
    }
    private func handleAccessLoss(_ rootID: AccessRootID, counter: UInt64,
                                  initialPosition: WaitingAccessPosition? = nil) {
        guard gridFolderRoot == rootID || presentationRootID == rootID || waitingAccessPosition?.rootID == rootID else { return }
        if undoRebindBusy, reboundLocation?.result.rootID == rootID {
            canvas.showFailure()
            inspector.select(itemID: nil, url: nil, access: nil)
            gridView.clearPresentation()
            WindowImageTitle.apply(to: window, imageURL: nil)
            return
        }
        let cause: AccessLossCause
        if case .lost(let known)? = accessMonitor?.state.snapshot(for: rootID)?.availability { cause = known }
        else { cause = .unknown }
        if waitingAccessPosition?.rootID == rootID {
            // A cause refinement or another eject during recovery belongs to the
            // same waiting episode; retain the original private position.
            waitingAccessPosition?.counter = counter
            if initialPosition == nil { waitingAccessPosition?.automaticRecovery = true }
            accessRecoveryID = nil
            accessRecoveryTask?.cancel(); accessRecoveryTask = nil
            accessRecoveryScan?.end(); accessRecoveryScan = nil
            accessLossCause = cause
            if let folder = waitingAccessPosition?.folderURL {
                gridShell.showFolderTree(current: GridSidebarFolder(url: folder, accessLossCause: cause),
                    parent: gridShell.folderTree.parent, children: [])
            }
            showWaitingAccessState()
            return
        }
        let folder = gridFolderURL ?? session.folderScan?.sourceSnapshot?.version.folder
            ?? fileURL?.deletingLastPathComponent()
        guard let folder else { return }
        waitingAccessPosition = initialPosition ?? WaitingAccessPosition(rootID: rootID, folderURL: folder,
            currentItemID: session.currentItemID ?? session.folderScan?.currentItemID,
            currentImageURL: fileURL, wasViewing: session.mode == .viewing,
            conditions: session.folderConditions, recursive: session.folderRecursiveEnabled,
            searchTerm: gridSearch.term,
            scrollOffset: gridView.contentOffset, counter: counter)
        if initialPosition == nil {
            if folderRecoveryReference?.rootID == rootID, folderRecoveryURLs.contains(folder.standardizedFileURL) {
                waitingAccessPosition?.folderReference = folderRecoveryReference
            }
            let current = waitingAccessPosition?.currentItemID
            waitingAccessPosition?.recoveryIdentifier = session.folderScan?.sourceSnapshot?.entries.first { $0.itemID == current }?.recoveryIdentifier
            waitingAccessPosition?.resourceIdentifier = session.folderScan?.sourceSnapshot?.entries.first { $0.itemID == current }?.resourceIdentifier
                ?? session.imageLoader.presented?.key.revision.resourceIdentifier
        }
        accessLossCause = cause

        // Revoke every visible/AX value synchronously. Cancellation below only
        // retires I/O; it does not provide the presentation boundary.
        canvas.showFailure()
        inspector.select(itemID: nil, url: nil, access: nil)
        inspectorHost.isHidden = true
        gridView.clearPresentation()
        gridShell.showFolderTree(current: GridSidebarFolder(url: folder, accessLossCause: cause),
            parent: gridShell.folderTree.parent, children: [])
        gridShell.setSearchTerm("")
        gridShell.showSearchEmpty(false)
        WindowImageTitle.apply(to: window, imageURL: nil)
        retryIntent = nil; retryFromFolderScan = false
        fileURL = nil
        gridProjection = FolderGridProjection()
        viewedRefreshVersion = nil
        pendingGridCurrentItemID = nil
        gridPreviewScrollOffset = nil
        gridFolderRoot = nil; gridFolderURL = nil
        folderEntryRestore = nil
        session.completeFolderEntry()
        accessIntent.invalidate()
        endInput()
        searchProjection.cancel()
        cancelSidebarTree()
        standaloneWatch?.cancel(); standaloneWatch = nil
        standaloneWatchTask?.cancel(); standaloneWatchTask = nil
        standaloneReconcileTask?.cancel(); standaloneReconcileTask = nil
        standaloneGrantURL = nil; standaloneReconcilePending = false; standaloneRecheckAfterOpen = false
        navigationTask?.cancel(); navigationTask = nil
        session.endFolderScan()
        session.enterFolderGrid(items: [], sourceVersion: .init(0))
        scanReadContext = nil; presentationReadContext = nil
        chromeOverlay.refresh(session: session)
        stateHost.refresh()
        showWaitingAccessState()
    }
    func showWaitingAccessState() {
        guard let position = waitingAccessPosition else { return }
        setReadingFolderOwner(nil)
        presentation.showGrid(reading: true)
        // Page 26 keeps the reading surface's disabled footer actions, but nothing is being read.
        gridShell.setReadingStatus(false)
        stateHost.isHidden = true
        stateHost.setAccessibilityHidden(true)
        inspectorHost.isHidden = true
        let copy = lostAccessCopy(position)
        lostAccessView.display(cause: accessLossCause ?? .unknown, text: copy)
        lostAccessView.isHidden = false
        lostAccessView.setAccessibilityHidden(false)
        gridShell.mainContent.addSubview(lostAccessView, positioned: .above, relativeTo: nil)
        layoutInspector()
        gridShell.layoutSubtreeIfNeeded()
        lostAccessView.layoutSubtreeIfNeeded()
        if let first = lostAccessView.buttons.first, let last = lostAccessView.buttons.last {
            gridShell.linkKeyViews(from: first, through: last)
            _ = window?.makeFirstResponder(first)
        }
        layoutRebindStrip()
        announceAccessLoss(position.rootID, title: copy.title)
    }
    private func lostAccessCopy(_ position: WaitingAccessPosition) -> LostAccessStateText {
        let disk = accessLossCause == .diskNotConnected
        let expired = accessLossCause == .accessExpired
        let notFound = accessLossCause == .notFound
        let title: String
        if notFound {
            title = String(format: String(localized: "Can’t Find “%@”"), position.folderURL.lastPathComponent)
        } else if expired {
            title = String(format: String(localized: "Unable to Access “%@”"), position.folderURL.lastPathComponent)
        }
        else if disk, let name = accessMonitor?.volumeName(for: position.rootID) {
            title = String(format: String(localized: "External Disk “%@” Is Not Connected"), name)
        } else {
            title = disk ? String(localized: "External Disk Is Not Connected") : String(localized: "Unable to Access This Folder")
        }
        let detail = notFound
            ? String(localized: "Mado can’t find “%@”. Choose its location, or choose another folder to continue.")
            : expired
            ? String(localized: "Access has expired. Choose this folder again to restore access; Mado will return to where you left off.")
            : disk ? String(localized: "“%@” is on an external disk.\nConnect the disk and Mado will verify access before restoring your place.")
            : String(localized: "Mado can’t read “%@” right now. Choose this folder again, or choose another folder to continue.")
        return LostAccessStateText(title: title, detail: String(format: detail, position.folderURL.lastPathComponent),
            waiting: String(localized: "Waiting for the disk…"), reselect: notFound ? String(localized: "Choose at New Location…") : String(localized: "Choose Folder Again…"),
            chooseOther: String(localized: "Choose Another Folder…"))
    }
    private func announceAccessLoss(_ rootID: AccessRootID, title: String) {
        if let accessMonitor {
            accessMonitor.beginWaiting(rootID, window: ObjectIdentifier(self))
            guard accessMonitor.claimAnnouncement(for: rootID, recovered: false) else { return }
            postAccessAnnouncement(([title] + lostAccessView.buttons.map(\.title)).joined(separator: ". "))
        } else if accessAnnouncementTask == nil {
            accessAnnouncementTask = Task { @MainActor [weak self, accessServices] in
                guard let services = try? await accessServices.value, !Task.isCancelled,
                      let self, self.waitingAccessPosition?.rootID == rootID else { return }
                self.bindAccessMonitor(services.monitor)
                self.accessAnnouncementTask = nil
                self.announceAccessLoss(rootID, title: title)
            }
        }
    }
    private func postAccessAnnouncement(_ message: String) {
        accessAnnouncementObserver?(message)
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    private func chooseAccessFolder(reselect: Bool) {
        guard let position = waitingAccessPosition, let window, window.attachedSheet == nil else { return }
        let operation = accessIntent.current
        let replacing = reselect && accessLossCause == .notFound
        let panel = NSOpenPanel()
        panel.title = String(localized: reselect ? "Reconnect Folder" : "Grant Folder Access")
        panel.prompt = replacing ? String(localized: "Choose at New Location…") : String(localized: reselect ? "Choose Folder Again…" : "Grant Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = position.folderURL.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            panel.orderOut(nil)
            DispatchQueue.main.async { [weak self] in
                guard let self, operation.isCurrent, self.waitingAccessPosition?.rootID == position.rootID else { return }
                self.completeAccessFolderSelection(response == .OK ? panel.url : nil, reselect: reselect, replacing: replacing)
            }
        }
    }

    /// Continuation of the system chooser; nil is cancellation, not a new grant.
    func completeAccessFolderSelection(_ url: URL?, reselect: Bool, replacing: Bool? = nil) {
        guard let position = waitingAccessPosition else { return }
        guard let url else {
            self.showWaitingAccessState()
            if self.pendingAccessRecovery, let counter = self.accessMonitor?.state.snapshot(for: position.rootID)?.counter {
                self.recoverWaitingAccess(position.rootID, counter: counter)
            }
            return
        }
        if !reselect { self.openGrantedFolder(url); return }
        if replacing ?? (accessLossCause == .notFound) { rebindAccessFolder(url, position: position); return }
        let selectionOperation = self.accessIntent.begin()
        waitingAccessPosition?.wasViewing = false
        waitingAccessPosition?.automaticRecovery = true
        pendingAccessRecovery = false
        self.accessRecoveryID = nil
        self.accessRecoveryTask?.cancel(); self.accessRecoveryTask = nil
        self.accessRecoveryScan?.end(); self.accessRecoveryScan = nil
        self.navigationTask?.cancel()
        self.navigationTask = Task { @MainActor [weak self, accessServices] in
            do {
                let services = try await selectionOperation.wait { try await accessServices.value }
                let target = try await selectionOperation.wait {
                    try await services.reselect(position.rootID, folder: url, reference: position.folderReference)
                }
                guard let self, selectionOperation.isCurrent else { return }
                self.refreshRecents()
                guard self.waitingAccessPosition?.rootID == position.rootID else { return }
                if target.restored {
                    if let snapshot = services.monitor.state.snapshot(for: position.rootID), snapshot.availability == .readable {
                        self.recoverWaitingAccess(position.rootID, counter: snapshot.counter)
                    } else { self.showWaitingAccessState() }
                } else { self.openFolder(target.url, rootID: target.rootID) }
            } catch {
                guard let self, selectionOperation.isCurrent else { return }
                self.showWaitingAccessState()
            }
        }
    }

    private func rebindAccessFolder(_ url: URL, position: WaitingAccessPosition) {
        lostAccessView.buttons.forEach { $0.isEnabled = false }
        let operation = accessIntent.begin()
        pendingAccessRecovery = false
        accessRecoveryID = nil
        accessRecoveryTask?.cancel(); accessRecoveryTask = nil
        accessRecoveryScan?.end(); accessRecoveryScan = nil
        waitingAccessPosition?.automaticRecovery = false
        accessMonitor?.beginReplacement(position.rootID)
        navigationTask?.cancel()
        navigationTask = Task { @MainActor [weak self, accessServices] in
            do {
                let services = try await operation.wait { try await accessServices.value }
                let volume = services.monitor.state.snapshot(for: position.rootID)?.volumeUUID
                services.monitor.beginReplacement(position.rootID)
                try operation.check()
                // FileAccess checks task cancellation immediately before its synchronous transaction.
                let result = try await services.files.rebind(position.rootID, folder: url, recentStore: services.recent)
                await services.monitor.reconcilePersistedRoots()
                guard let self, operation.isCurrent else {
                    await services.files.discardRebindUndo(result.undo)
                    return
                }
                self.dismissRebindStrip()
                self.reboundLocation = ReboundLocation(result: result, position: position, volumeUUID: volume)
                self.installRebindStrip(path: result.rootURL.path)
                self.refreshRecents()
                // Keep committed result/Undo even if admission or the new read fails.
                await services.monitor.reauthorize(result.rootID, explicitSelection: true, preservingReadableAuthority: true)
                guard operation.isCurrent else { return }
                self.openFolder(result.rootURL, rootID: result.rootID)
                self.layoutRebindStrip()
            } catch {
                guard let self, operation.isCurrent else { return }
                if !(error is CancellationError) {
                    self.accessTransactionFailureReporter(position.rootID, "rebind", AccessDiagnostics.errorKind(error))
                }
                self.showWaitingAccessState()
            }
        }
    }
    private func installRebindStrip(path: String) {
        let strip = AccessRebindStripView(frame: .zero)
        strip.messageLabel.stringValue = String(format: String(localized: "Updated to %@"), path)
        strip.messageLabel.setAccessibilityLabel(strip.messageLabel.stringValue)
        strip.onUndo = { [weak self] in self?.undoReboundLocation() }
        strip.onClose = { [weak self] in self?.dismissRebindStrip() }
        gridShell.mainContent.addSubview(strip)
        rebindStrip = strip
        layoutRebindStrip()
    }
    /// Frames only: the strip takes the top 44pt; the Grid keeps its Bottom Bar extension and other content gets the rest.
    @discardableResult private func placeRebindStrip() -> Bool {
        guard let gridShell, let gridView, let lostAccessView else { return false }
        let bounds = gridShell.mainContent.bounds
        guard bounds.width > 0, bounds.height > 44 else { return false }
        let height: CGFloat = rebindStrip == nil ? 0 : 44
        let content = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, bounds.height - height))
        gridView.frame = gridShell.gridContentFrame(topInset: height)
        lostAccessView.frame = content
        if rebindStrip != nil, gridShell.isGridSurface, !stateHost.isHidden, let parent = stateHost.superview {
            stateHost.frame = gridShell.mainContent.convert(content, to: parent)
        }
        if let strip = rebindStrip {
            strip.frame = NSRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
            strip.autoresizingMask = [.width, .minYMargin]
            strip.layoutSubtreeIfNeeded()
        }
        return true
    }
    private func layoutRebindStrip() {
        guard placeRebindStrip() else { return }
        if let strip = rebindStrip {
            let contentFirst: NSView = waitingAccessPosition == nil ? gridView.collectionView : lostAccessView.buttons.first ?? gridView.collectionView
            let contentLast: NSView = waitingAccessPosition == nil ? gridView.collectionView : lostAccessView.buttons.last ?? gridView.collectionView
            strip.undoButton.nextKeyView = strip.closeButton
            strip.closeButton.nextKeyView = contentFirst
            gridShell.linkKeyViews(from: strip.undoButton, through: contentLast)
        } else if let first = lostAccessView.buttons.first, let last = lostAccessView.buttons.last, waitingAccessPosition != nil {
            gridShell.linkKeyViews(from: first, through: last)
        } else {
            gridShell.linkKeyViews(from: gridView.collectionView)
        }
    }
    private func dismissRebindStrip(force: Bool = false) {
        // Undo's committed completion still has to reconcile this window on close.
        guard force || !undoRebindBusy else { return }
        if let token = reboundLocation?.result.undo {
            Task { [accessServices] in
                if let services = try? await accessServices.value { await services.files.discardRebindUndo(token) }
            }
        }
        let focused = window?.firstResponder as? NSView
        let hadFocus = focused === rebindStrip?.undoButton || focused === rebindStrip?.closeButton
        rebindStrip?.retire()
        rebindStrip = nil; reboundLocation = nil
        layoutRebindStrip()
        if hadFocus {
            let next: NSView = waitingAccessPosition == nil ? gridView.collectionView : lostAccessView.buttons.first ?? gridView.collectionView
            window?.makeFirstResponder(next)
        }
    }
    private func undoReboundLocation() {
        guard let rebound = reboundLocation, !undoRebindBusy else { return }
        undoRebindBusy = true
        rebindStrip?.undoButton.isEnabled = false
        rebindStrip?.closeButton.isEnabled = false
        navigationTask?.cancel()
        let operation = accessIntent.begin()
        navigationTask = Task { @MainActor [weak self, accessServices] in
            do {
                let services = try await operation.wait { try await accessServices.value }
                try operation.check()
                try await services.files.undoRebind(rebound.result.undo)
                await services.monitor.reconcilePersistedRoots()
                services.monitor.restoreLostRoot(rebound.position.rootID, volumeUUID: rebound.volumeUUID, cause: .notFound)
                guard let self else { return }
                self.undoRebindBusy = false
                self.reboundLocation = nil
                self.dismissRebindStrip()
                guard operation.isCurrent else { return }
                self.leaveWaitingAccess()
                self.presentationRootID = rebound.position.rootID
                self.gridFolderRoot = rebound.position.rootID
                self.gridFolderURL = rebound.position.folderURL
                var restored = rebound.position
                restored.counter = services.monitor.state.snapshot(for: restored.rootID)?.counter ?? restored.counter + 1
                restored.automaticRecovery = false
                self.handleAccessLoss(restored.rootID, counter: restored.counter, initialPosition: restored)
                self.refreshRecents()
            } catch {
                guard let self else { return }
                self.undoRebindBusy = false
                self.rebindStrip?.undoButton.isEnabled = true
                self.rebindStrip?.closeButton.isEnabled = true
                if operation.isCurrent, !(error is CancellationError) {
                    self.accessTransactionFailureReporter(rebound.position.rootID, "undo", AccessDiagnostics.errorKind(error))
                }
            }
        }
    }

    private func captureRecoveryPosition(_ folder: URL, rootID: AccessRootID,
                                         services: AccessServices, context: AccessMonitor.ReadContext,
                                         operation: AccessOperation, shownFolder: URL? = nil) async {
        let reference = try? await services.files.captureRecoveryFolder(rootID: rootID, folder: folder)
        guard operation.isCurrent, context.permit.isCurrent, waitingAccessPosition == nil,
              presentationRootID == rootID, shownFolder.map({ gridFolderURL == $0 }) ?? true else { return }
        folderRecoveryReference = reference
        folderRecoveryURLs = [folder.standardizedFileURL]
        if let reference { folderRecoveryURLs.insert(reference.folderURL) }
    }
    /// A watched move keeps the recovery identity with the folder the grid shows.
    /// The identity still proves the folder on resolve; the new spelling only associates it.
    private func followRecoveryPosition(to folder: URL, rootID: AccessRootID) {
        guard let context = scanReadContext, context.permit.isCurrent else { return }
        if folderRecoveryReference?.rootID == rootID { folderRecoveryURLs.insert(folder.standardizedFileURL) }
        let operation = accessIntent.current
        Task { @MainActor [weak self, accessServices] in
            guard let services = try? await accessServices.value, let self else { return }
            await captureRecoveryPosition(folder, rootID: rootID, services: services, context: context,
                operation: operation, shownFolder: folder)
        }
    }

    private func recoverWaitingAccess(_ rootID: AccessRootID, counter: UInt64) {
        guard var position = waitingAccessPosition, position.rootID == rootID, position.automaticRecovery,
              counter >= position.counter, let monitor = accessMonitor,
              let state = monitor.state.snapshot(for: rootID), state.counter == counter,
              state.availability == .readable else { return }
        guard window?.attachedSheet == nil else { pendingAccessRecovery = true; return }
        guard accessRecoveryTask == nil else { return }
        pendingAccessRecovery = false
        position.counter = counter
        waitingAccessPosition?.counter = counter
        let request = UUID(), operation = accessIntent.current
        accessRecoveryID = request
        accessRecoveryTask = Task { @MainActor [weak self, accessServices] in
            guard let self else { return }
            defer {
                if accessRecoveryID == request {
                    accessRecoveryTask = nil
                    accessRecoveryID = nil
                    accessRecoveryScan?.end(); accessRecoveryScan = nil
                }
            }
            var verifiedRoot: URL?
            do {
                let services = try await operation.wait { try await accessServices.value }
                let context = try await operation.wait { try await monitor.readContext(for: rootID) }
                guard mayRestore(position, request: request, operation: operation, context: context),
                      let root = await services.files.rootURL(rootID) else { throw CancellationError() }
                verifiedRoot = root
                var folder = root
                var fallback = true
                var reference: AccessFolderRecoveryReference?
                var grant: SavedAccessGrantSnapshot?
                if let saved = position.folderReference {
                    if let location = try await services.files.resolveRecoveryFolder(saved, verifiedRoot: root) {
                        folder = location.folderURL
                        grant = location.grant
                        reference = saved
                        fallback = false
                    }
                }
                if fallback {
                    let ready = try await recoveryRootLocation(root, rootID: rootID, services: services)
                    reference = ready.0; folder = ready.1.folderURL; grant = ready.1.grant
                }
                guard mayRestore(position, request: request, operation: operation, context: context) else { throw CancellationError() }
                var scan = try await prepareRecoveredFolder(folder, position: position, request: request,
                    operation: operation, context: context, services: services)
                var current: FolderEntry?
                if let recovery = position.recoveryIdentifier {
                    current = scan.sourceSnapshot?.entries.first { $0.recoveryIdentifier == recovery }
                } else {
                    current = position.resourceIdentifier.flatMap { resource in
                        scan.sourceSnapshot?.entries.first { $0.resourceIdentifier == resource }
                    }
                }
                if !fallback, position.currentItemID != nil,
                   current == nil {
                    scan.end()
                    fallback = true; current = nil
                    let ready = try await recoveryRootLocation(root, rootID: rootID, services: services)
                    reference = ready.0; folder = ready.1.folderURL; grant = ready.1.grant
                    scan = try await prepareRecoveredFolder(folder, position: position, request: request,
                        operation: operation, context: context, services: services)
                }
                guard let snapshot = scan.snapshot, snapshot.isComplete, let grant,
                      mayRestore(position, request: request, operation: operation, context: context) else { throw CancellationError() }
                let currentID = fallback ? nil : current?.itemID
                var committed = false
                // Commit only the window's state under the saved-record fence;
                // AppKit, Session observation and announcements run afterward.
                try grant.admitting {
                    guard mayRestore(position, request: request, operation: operation, context: context) else { return }
                    waitingAccessPosition = nil
                    accessLossCause = nil
                    accessRecoveryScan = nil
                    accessRecoveryTask = nil
                    accessRecoveryID = nil
                    presentationRootID = rootID
                    gridFolderRoot = rootID
                    gridFolderURL = folder
                    scanReadContext = context
                    folderRecoveryReference = reference
                    folderRecoveryURLs = [folder.standardizedFileURL]
                    committed = true
                }
                guard committed else { throw CancellationError() }
                let announce = monitor.claimAnnouncement(for: rootID, recovered: true)
                leaveWaitingAccess(endedRoot: rootID)
                session.endFolderScan()
                session.folderScan = scan
                scan.host = self
                configureReadFailureReporting(scan, monitor: monitor)
                gridProjection = FolderGridProjection()
                _ = gridProjection.apply(snapshot)
                gridSearch.reset()
                if !fallback { gridSearch.setTerm(position.searchTerm, currentItemID: currentID) }
                gridShell.setSearchTerm(fallback ? "" : position.searchTerm)
                session.enterFolderGrid(items: snapshot.navigationEntries.map(\.itemID),
                    sourceVersion: .init(snapshot.version.generation))
                loadSidebarTree(folder, rootID: rootID, count: snapshot.navigationEntries.count)
                completeGridDisplay(snapshot, currentItemID: currentID, offset: fallback ? nil : position.scrollOffset)
                observeGridSnapshot(scan)
                if let window { GridWindowIdentity.showFolder(folder, in: window) }
                if !fallback, position.wasViewing, let currentID {
                    session.focus(currentID)
                    // Restoring the place this window lost is automatic; an open the user chose meanwhile stays (#1239).
                    session.presentAutomatically { _ = route(.enter, from: .key) }
                } else { _ = window?.makeFirstResponder(gridView.collectionView) }
                if announce { postAccessAnnouncement(String(localized: "Folder Access Restored")) }
            } catch {
                guard accessRecoveryID == request, waitingAccessPosition?.rootID == rootID else { return }
                accessRecoveryScan?.end(); accessRecoveryScan = nil
                guard !Task.isCancelled, operation.isCurrent else { return }
                if !(error is CancellationError), let root = verifiedRoot,
                   let state = monitor.state.snapshot(for: rootID), state.counter == position.counter,
                   state.availability == .readable {
                    // Only this window's own place failed; the root is readable
                    // again, so show its grid rather than page 26.
                    let announce = monitor.claimAnnouncement(for: rootID, recovered: true)
                    leaveWaitingAccess(endedRoot: rootID)
                    session.presentAutomatically { openFolder(root, rootID: rootID) }
                    if announce { postAccessAnnouncement(String(localized: "Folder Access Restored")) }
                    return
                }
                accessLossCause = .unknown
                showWaitingAccessState()
            }
        }
    }

    private func mayRestore(_ position: WaitingAccessPosition, request: UUID,
                            operation: AccessOperation, context: AccessMonitor.ReadContext) -> Bool {
        !Task.isCancelled && operation.isCurrent && accessRecoveryID == request && context.permit.isCurrent &&
            waitingAccessPosition?.rootID == position.rootID && waitingAccessPosition?.counter == position.counter
    }
    private func recoveryRootLocation(_ root: URL, rootID: AccessRootID,
                                      services: AccessServices) async throws -> (AccessFolderRecoveryReference, AccessFolderRecoveryLocation) {
        guard let reference = try await services.files.captureRecoveryFolder(rootID: rootID, folder: root),
              let location = try await services.files.resolveRecoveryFolder(reference, verifiedRoot: root) else {
            throw FileAccessError.needsReconnection(rootID)
        }
        return (reference, location)
    }
    private func prepareRecoveredFolder(_ folder: URL, position: WaitingAccessPosition, request: UUID,
                                        operation: AccessOperation, context: AccessMonitor.ReadContext,
                                        services: AccessServices) async throws -> FolderScanCoordinator {
        let scan = FolderScanCoordinator(access: services.files, scanner: folderScanningOverride ?? services.browser,
            trace: NativeFolderScanTrace(), metadataReader: ImageFolderMetadataReader(), watcher: services.watch)
        accessRecoveryScan = scan
        _ = scan.setRecursiveEnabled(position.recursive)
        let task = scan.begin(folder: folder, rootID: position.rootID, canPresent: { [weak self, weak scan] in
            guard let self, let scan, context.permit.isCurrent, operation.isCurrent else { return false }
            return self.mayRestore(position, request: request, operation: operation, context: context) ||
                (self.waitingAccessPosition == nil && self.session.folderScan === scan && self.gridFolderRoot == position.rootID)
        })
        scan.setConditions(position.conditions)
        try await task.value
        guard mayRestore(position, request: request, operation: operation, context: context) else { scan.end(); throw CancellationError() }
        guard !scan.isWatchUnavailable, scan.snapshot?.isComplete == true else { scan.end(); throw FileAccessError.startFailed }
        return scan
    }

    required init?(coder: NSCoder) { nil }

    func windowDidResize(_ notification: Notification) {
        gridShell.layoutSubtreeIfNeeded()
        canvas.synchronizeViewport()
        layoutInspector()
    }
    func windowDidEnterFullScreen(_ notification: Notification) { canvas.synchronizeViewport(); session.activity() }
    func windowDidExitFullScreen(_ notification: Notification) { canvas.synchronizeViewport(); session.activity() }

    func open(_ url: URL, accessRequest: AccessRequest? = nil, fromFolderScan: Bool = false) {
        if fromFolderScan, waitingAccessPosition != nil { return }
        if !fromFolderScan {
            session.supersedePendingInput()
            leaveWaitingAccess()
            if case .root(let id, _)? = accessRequest { presentationRootID = id }
            else { presentationRootID = nil }
            scanReadContext = nil
            presentationReadContext = nil
            searchProjection.cancel()
            standaloneReadProbe?.cancel(); standaloneReadProbe = nil
            standaloneReadInput = nil
            standaloneWake = nil
            standaloneWatch?.cancel(); standaloneWatch = nil
            standaloneWatchTask?.cancel(); standaloneWatchTask = nil
            standaloneReconcileTask?.cancel(); standaloneGrantURL = nil
            standaloneReconcilePending = false
            standaloneRecheckAfterOpen = false
            session.endFolderScan()
            session.leaveBrowsing()
            session.completeFolderEntry()
            folderEntryRestore = nil
            gridFolderRoot = nil
            gridFolderURL = nil
            cancelSidebarTree()
            gridShell.showFolder(nil)
            showViewerSurface()
            inspectorHost.isHidden = !inspectorVisible
            layoutInspector()
        }
        retryIntent = ViewerRetryIntent(fileURL: url, accessRequest: accessRequest)
        retryFromFolderScan = fromFolderScan
        if !fromFolderScan { _ = accessIntent.begin() }
        // A nil request can come from a file preview set. Treat it as a provisional
        // File Grant until the background root check finds an Access Root.
        if !fromFolderScan {
            switch accessRequest {
            case .root(_, _)?: break // The explicit Access Root owns recovery.
            case .fileGrant(let granted)?:
                standaloneGrantURL = granted
                standaloneReadInput = inputIntent.current
            case nil:
                standaloneGrantURL = url
                standaloneReadInput = inputIntent.current
            }
        }
        refreshRecents()
        filesystemLogger.notice("Open file=\(url.lastPathComponent, privacy: .private)")
        fileURL = url
        window?.representedURL = url
        syncInspector(refresh: true)
        if !fromFolderScan { navigationTask?.cancel() }
        let scale = window?.backingScaleFactor ?? 1
        let maximum = max(1, Int(ceil(max(canvas.bounds.width, canvas.bounds.height) * scale)))
        session.openImage(url, maximumPixelSize: maximum, opener: ViewerImageLoader.accessOpener(intent: accessIntent) { [weak self, accessServices, pipeline] operation in
            let services = try await operation.wait { try await accessServices.value }
            let request: AccessRequest
            if let accessRequest { request = accessRequest }
            else {
                let root = try await operation.wait { await services.files.rootCovering(url) }
                request = root.map { .root($0, file: url) } ?? .fileGrant(url)
            }
            try operation.check()
            let context: AccessMonitor.ReadContext?
            if case .root(let id, _) = request {
                guard let self else { throw CancellationError() }
                self.bindAccessMonitor(services.monitor)
                self.presentationRootID = id
                self.applyCurrentAccessState()
                context = try await operation.wait { try await services.monitor.readContext(for: id) }
                self.presentationReadContext = context
                self.applyCurrentAccessState()
                if let context {
                    let folder = self.gridFolderRoot == id ? (self.gridFolderURL ?? url.deletingLastPathComponent()) : url.deletingLastPathComponent()
                    await self.captureRecoveryPosition(folder, rootID: id, services: services, context: context, operation: operation)
                }
            } else { context = nil }
            try operation.check()
            do {
                return try await AccessImageSource.open(request, access: services.files, pipeline: pipeline,
                    accessPermit: context?.permit)
            } catch {
                if let context, !Task.isCancelled, case .root(let id, let file) = request, !(error is CancellationError) {
                    await services.monitor.reportReadFailure(id, from: context.stamp, error: error, file: file)
                }
                throw error
            }
        })
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
        if !fromFolderScan {
            let operation = accessIntent.current
            let inputOperation = inputIntent.current
            let scanGeneration = UUID()
            Task { [weak self, accessServices] in
                guard let self, let services = try? await accessServices.value else { return }
                let root: AccessRootID?
                if case .root(let explicitRoot, _)? = accessRequest { root = explicitRoot }
                else { root = await services.files.rootCovering(url) }
                guard operation.isCurrent, self.fileURL == url else { return }
                if let root {
                    // A root takes precedence over the provisional File Grant.
                    self.standaloneGrantURL = nil
                    self.standaloneReadInput = nil
                    self.bindAccessMonitor(services.monitor)
                    self.presentationRootID = root
                    self.applyCurrentAccessState()
                    guard operation.isCurrent, self.rootScanAdmission.claim(scanGeneration) else { return }
                    let scan = self.folderScanner(services)
                    do {
                        let context = try await operation.wait { try await services.monitor.readContext(for: root) }
                        self.scanReadContext = context
                        try await scan.begin(folder: url.deletingLastPathComponent(), rootID: root,
                            input: url, canPresent: { operation.isCurrent && inputOperation.isCurrent && context.permit.isCurrent }).value
                    } catch {
                        self.filesystemLogger.error("Background folder scan outcome=failed error=\(String(describing: error), privacy: .private)")
                    }
                } else {
                    self.standaloneGrantURL = url
                    self.standaloneReadInput = inputOperation
                    self.watchStandaloneFile(at: url)
                    self.reconcileStandaloneImage()
                }
            }
        }
    }

    private func watchStandaloneFile(at url: URL) {
        standaloneReadProbe?.cancel(); standaloneReadProbe = nil
        standaloneWake = nil
        standaloneWatch?.cancel(); standaloneWatch = nil
        standaloneWatchTask?.cancel()
        guard let grant = standaloneGrantURL else { return }
        let operation = accessIntent.current
        standaloneWake = FileGrantWakeObservation { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, operation.isCurrent, self.standaloneGrantURL == grant else { return }
                self.reconcileStandaloneImage()
            }
        }
        standaloneWatchTask = Task { [weak self, accessServices] in
            guard let self, let services = try? await accessServices.value else { return }
            let descriptor: Int32
            do {
                descriptor = try await FileGrantWatchDescriptor.open(grant: grant, access: services.files,
                    opener: self.fileGrantWatchOpener)
            } catch {
                self.reportStandaloneWatchFailure(grant)
                return
            }
            guard descriptor >= 0 else {
                self.reportStandaloneWatchFailure(grant)
                return
            }
            guard !Task.isCancelled, operation.isCurrent, self.standaloneGrantURL == grant else {
                _ = Darwin.close(descriptor)
                return
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .rename, .delete, .revoke], queue: .main)
            source.setEventHandler { [weak self] in self?.reconcileStandaloneImage() }
            source.setCancelHandler { _ = Darwin.close(descriptor) }
            self.standaloneWatch = source
            source.resume()
        }
    }

    private func reportStandaloneWatchFailure(_ grant: URL) {
        guard standaloneWatchFallback.recordFailure(grant) else { return }
        filesystemLogger.warning("File grant vnode watch unavailable; foreground reconciliation remains active file=\(grant.lastPathComponent, privacy: .private)")
    }

    @discardableResult func reconcileStandaloneImage() -> Task<Void, Never>? {
        guard let grant = standaloneGrantURL else { return nil }
        if let task = standaloneReconcileTask { standaloneReconcilePending = true; return task }
        let operation = accessIntent.current
        let input = inputIntent.current
        standaloneReconcileTask = Task { [weak self, accessServices, pipeline] in
            defer {
                self?.standaloneReconcileTask = nil
                if self?.standaloneReconcilePending == true {
                    self?.standaloneReconcilePending = false
                    self?.reconcileStandaloneImage()
                }
            }
            guard let self, let services = try? await accessServices.value, operation.isCurrent, input.isCurrent else { return }
            var checkedURL = grant
            do {
                let resolved = try await services.files.resolveFileGrant(grant)
                checkedURL = resolved
                let scale = self.window?.backingScaleFactor ?? 1
                let maximum = max(1, Int(ceil(max(self.canvas.bounds.width, self.canvas.bounds.height) * scale)))
                let prepared = try await services.files.withLease(.fileGrant(grant)) { lease in
                    // A held scope/lease does not prove the file is still readable. Preserve the
                    // real open/read error before ImageIO can turn it into a generic decode error.
                    let handle = try FileHandle(forReadingFrom: lease.url)
                    defer { try? handle.close() }
                    _ = try handle.read(upToCount: 1)
                    return try await pipeline.request(for: lease.url, maximumPixelSize: maximum)
                }
                guard operation.isCurrent, input.isCurrent else { return }
                let opening = switch self.session.imageLoader.phase {
                case .opening, .refining: true
                default: false
                }
                if resolved == self.fileURL, self.session.imageLoader.presented == nil, opening {
                    self.standaloneRecheckAfterOpen = true
                    return
                }
                if resolved != self.fileURL || prepared.renderKey?.revision != self.session.imageLoader.presented?.key.revision {
                    self.open(resolved, accessRequest: .fileGrant(grant), fromFolderScan: true)
                    self.watchStandaloneFile(at: resolved)
                }
            } catch {
                guard operation.isCurrent, input.isCurrent else { return }
                var error = error
                // Native access failures can also predate a move or Trash event. A missing
                // display path needs current bookmark classification before choosing recovery.
                if !FileManager.default.fileExists(atPath: checkedURL.path) {
                    do {
                        let current = try await services.files.resolveFileGrant(grant)
                        guard operation.isCurrent, input.isCurrent else { return }
                        let follows = current != checkedURL && FileManager.default.fileExists(atPath: current.path)
                        self.filesystemLogger.notice("File grant re-resolved after failed read outcome=\(follows ? "moved" : "missing", privacy: .public) file=\(grant.lastPathComponent, privacy: .private)")
                        if follows {
                            self.open(current, accessRequest: .fileGrant(grant), fromFolderScan: true)
                            self.watchStandaloneFile(at: current)
                            return
                        }
                    } catch let resolution {
                        guard operation.isCurrent, input.isCurrent else { return }
                        self.filesystemLogger.notice("File grant re-resolved after failed read outcome=failed error=\(String(describing: resolution), privacy: .private) file=\(grant.lastPathComponent, privacy: .private)")
                        error = resolution
                    }
                }
                if let accessError = error as? FileAccessError, case .fileDeleted = accessError {
                    self.clearFolderImageForNoMatches()
                } else if error is FileAccessError || AccessReadFailure.isPermissionDenied(error)
                    || !FileManager.default.fileExists(atPath: checkedURL.path) {
                    self.requestFileReconnection(grant, reason: String(describing: error))
                } else {
                    self.open(checkedURL, accessRequest: .fileGrant(grant), fromFolderScan: true)
                }
            }
        }
        return standaloneReconcileTask
    }

    /// Observes the existing watch installation and reconciliation work, including pending successors.
    func waitForStandaloneReconciliation() async {
        await standaloneWatchTask?.value
        while let task = standaloneReconcileTask {
            await task.value
            await standaloneWatchTask?.value
        }
    }

    /// Reader failure is only a hint: prove file access without decoding or retrying a readable image.
    /// The returned Task is the real operation's completion, also owned by the File Grant lifecycle.
    /// `reopenWhenReadable`: the loader failed as if access were lost (#785); a readable granted path, even the same
    /// one (a same-path replacement), is reconciled again instead of leaving the viewer failed.
    @discardableResult func reportFileGrantReadFailure(_ original: URL, input originatingInput: AccessOperation? = nil,
                                                       reopenWhenReadable: Bool = false) -> Task<Void, Never> {
        guard presentationRootID == nil, gridFolderRoot == nil,
              standaloneGrantURL == original, let fileURL,
              let input = originatingInput ?? standaloneReadInput, input.isCurrent else { return Task {} }
        let operation = accessIntent.current
        let generation = session.imageLoader.generation
        standaloneReadProbe?.cancel()
        let task = Task { [weak self, accessServices] in
            guard let self, let services = try? await accessServices.value, operation.isCurrent else { return }
            do {
                let resolved = try await services.files.withLease(.fileGrant(original)) { lease in
                    do {
                        let handle = try FileHandle(forReadingFrom: lease.url)
                        defer { try? handle.close() }
                        _ = try handle.read(upToCount: 1)
                        return lease.url
                    } catch { throw FileGrantProbeFailure(url: lease.url, underlying: error) }
                }
                guard operation.isCurrent, input.isCurrent, self.standaloneGrantURL == original,
                      self.session.imageLoader.generation == generation else { return }
                if reopenWhenReadable || resolved.standardizedFileURL.resolvingSymlinksInPath()
                    != fileURL.standardizedFileURL.resolvingSymlinksInPath() {
                    self.reconcileStandaloneImage()
                }
            } catch {
                guard operation.isCurrent, input.isCurrent, self.standaloneGrantURL == original,
                      self.session.imageLoader.generation == generation else { return }
                let read = error as? FileGrantProbeFailure
                let checkedURL = read?.url ?? fileURL
                var failure = read?.underlying ?? error
                guard !(failure is CancellationError) else { return }
                if let access = failure as? FileAccessError, case .fileDeleted = access {
                    self.clearFolderImageForNoMatches()
                    return
                }
                let missing = !FileManager.default.fileExists(atPath: checkedURL.path)
                let needsReconnection: Bool
                if let access = failure as? FileAccessError, case .needsFileReconnection = access { needsReconnection = true }
                else { needsReconnection = false }
                if missing || needsReconnection {
                    do {
                        let resolved = try await services.files.resolveFileGrant(original)
                        guard operation.isCurrent, input.isCurrent, self.standaloneGrantURL == original,
                              self.session.imageLoader.generation == generation else { return }
                        let moved = resolved.standardizedFileURL.resolvingSymlinksInPath()
                            != checkedURL.standardizedFileURL.resolvingSymlinksInPath()
                        if FileManager.default.fileExists(atPath: resolved.path), missing || moved {
                            self.reconcileStandaloneImage()
                            return
                        }
                    } catch {
                        guard operation.isCurrent, input.isCurrent, self.standaloneGrantURL == original,
                              self.session.imageLoader.generation == generation else { return }
                        failure = error
                    }
                }
                guard !(failure is CancellationError) else { return }
                if let access = failure as? FileAccessError, case .fileDeleted = access {
                    self.clearFolderImageForNoMatches()
                } else {
                    // These are actual scoped access/open/read failures (including EIO), never decoder errors.
                    self.requestFileReconnection(original, reason: String(describing: failure))
                }
            }
        }
        standaloneReadProbe = task
        return task
    }

    func requestFileReconnection(_ original: URL, reason: @autoclosure () -> String = "",
                                 caller: String = #function, line: Int = #line) {
        fileReconnectionTrace?("\(caller):\(line) reason=\(reason()) sheetAttached=\(window?.attachedSheet != nil)")
        // An existing sheet owns its answer; a later failure must not revoke that continuation.
        if window?.attachedSheet != nil { return }
        // The presentation boundary is synchronous and precedes even an already-attached sheet.
        // Closing the loader/Inspector also advances their generations before old work can return.
        let setMember = session.filePreviewSet?.current
        if setMember != nil {
            // A background folder scan can coexist with a file set; its ordinary clear
            // guard must not leave the denied image visible at this recovery boundary.
            retryIntent = nil
            retryFromFolderScan = false
            fileURL = nil
            session.closeImage()
            syncInspector()
            canvas.showFailure()
            WindowImageTitle.apply(to: window, imageURL: nil)
        } else {
            clearFolderImageForNoMatches()
        }
        inspectorHost.isHidden = true
        chromeOverlay.refresh(session: session)
        stateHost.refresh()
        accessIntent.invalidate()
        inputIntent.invalidate()
        navigationTask?.cancel()
        standaloneReadProbe?.cancel(); standaloneReadProbe = nil
        standaloneReadInput = nil
        standaloneWake = nil
        standaloneWatch?.cancel(); standaloneWatch = nil
        standaloneWatchTask?.cancel(); standaloneWatchTask = nil
        standaloneReconcileTask?.cancel()
        standaloneGrantURL = nil
        standaloneReconcilePending = false
        standaloneRecheckAfterOpen = false
        fileReconnectionContext = nil
        guard let window, window.attachedSheet == nil else { return }
        let operation = accessIntent.current
        let inputOperation = inputIntent.current
        fileReconnectionContext = (original, setMember, operation, inputOperation)
        let alert = NSAlert()
        alert.messageText = String(localized: "This File Can’t Be Opened")
        alert.informativeText = String(localized: "Choose this image again to reconnect access.")
        alert.addButton(withTitle: String(localized: "Choose File Again…"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard operation.isCurrent, inputOperation.isCurrent else { return }
            guard response == .alertFirstButtonReturn else {
                self?.completeFileReconnection(nil, original: original)
                return
            }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.directoryURL = original.deletingLastPathComponent()
            panel.beginSheetModal(for: window) { [weak self] result in
                guard operation.isCurrent, inputOperation.isCurrent else { return }
                self?.completeFileReconnection(result == .OK ? panel.url : nil, original: original)
            }
        }
    }

    /// The file panel and native tests share the accepted-selection/cancellation continuation.
    func completeFileReconnection(_ url: URL?, original: URL) {
        guard let context = fileReconnectionContext, context.original == original,
              context.access.isCurrent, context.input.isCurrent else { return }
        fileReconnectionContext = nil
        guard let url else { return }
        guard let member = context.setMember else { openInput([url]); return }
        let operation = inputIntent.begin()
        Task { [weak self] in
            guard let self else { return }
            do {
                let services = try await operation.wait { try await accessServices.value }
                let scale = window?.backingScaleFactor ?? 1
                let maximum = max(1, Int(ceil(max(canvas.bounds.width, canvas.bounds.height) * scale)))
                let admission = ViewerInputAdmission(access: services.files, pipeline: pipeline,
                    maximumPixelSize: maximum, rootCovering: { await services.files.rootCovering($0) })
                await session.recoverFilePreviewSetMember(member, with: url, operation: operation,
                    admission: admission, host: self)
            } catch { if operation.isCurrent { showAccessError(error) } }
        }
    }

    func windowWillClose(_ notification: Notification) {
        imageContextWindowClosed = true
        activeImageContextMenu?.menu.cancelTracking()
        activeImageContextMenu = nil
        session.setImageContextMenuOpen(false)
        imageContextActionGeneration = UUID()
        imageContextActionTask?.cancel(); imageContextActionTask = nil
        setReadingFolderOwner(nil)
        dismissRebindStrip(force: true)
        accessAttachmentGeneration = UUID()
        accessAttachmentTask?.cancel(); accessAttachmentTask = nil
        leaveWaitingAccess()
        if let accessObserver { accessMonitor?.state.removeObserver(accessObserver) }
        if let accessReadinessObserver { accessMonitor?.removeReadinessObserver(accessReadinessObserver) }
        accessReadinessObserver = nil
        accessObserver = nil; accessMonitor = nil
        presentationRootID = nil; scanReadContext = nil; presentationReadContext = nil
        cancelSidebarTree()
        gridShell.showFolder(nil)
        standaloneReadProbe?.cancel(); standaloneReadProbe = nil
        standaloneReadInput = nil
        standaloneWake = nil
        standaloneWatch?.cancel(); standaloneWatch = nil
        standaloneWatchTask?.cancel(); standaloneWatchTask = nil
        standaloneReconcileTask?.cancel(); standaloneGrantURL = nil
        standaloneReconcilePending = false
        standaloneRecheckAfterOpen = false
        gridView.clearPresentation()
        gridShell.folderTree.clear()
        gridShell.setSearchTerm("")
        gridShell.showSearchEmpty(false)
        gridSearch.reset()
        gridProjection = FolderGridProjection()
        viewedRefreshVersion = nil
        pendingGridCurrentItemID = nil
        gridPreviewScrollOffset = nil
        folderEntryRestore = nil
        session.completeFolderEntry()
        session.enterFolderGrid(items: [], sourceVersion: .init(0))
        inspector.select(itemID: nil, url: nil, access: nil)
        gridFolderRoot = nil
        gridFolderURL = nil
        endInput()
        // A reused window starts fresh: Cancel Reading must not bring back what was shown before the close.
        folderEntryRestore = nil
        session.completeFolderEntry()
        session.endFolderScan()
        accessIntent.invalidate()
        session.closeImage()
        fileURL = nil
        WindowImageTitle.apply(to: window, imageURL: nil)
        navigationTask?.cancel()
    }

    func refreshRecents() {
        let operation = accessIntent.current
        Task { [weak self] in
            guard let self else { return }
            do {
                let services = try await operation.wait { try await accessServices.value }
                let folders = try await operation.wait { try await services.recent.load() }
                onRecentsChanged?(folders)
                latestRecents = folders
                updateEmptyFolderState()
            } catch { if operation.isCurrent { showAccessError(error) } }
        }
    }

    func openRecent(_ folder: RecentFolder) {
        guard editAllowsImageChange(retry: { [weak self] in self?.openRecent(folder) }) else { return }
        // A folder entry records the File Preview Set before ending it, so Cancel Reading can walk it again.
        inputIntent.invalidate()
        let operation = accessIntent.begin()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        navigationTask?.cancel()
        navigationTask = Task { [self] in
            do {
                let services = try await operation.wait { try await accessServices.value }
                let currentURL = try await operation.wait { try await services.probeRootURL(folder.rootID) }
                AccessRecovery.openRecent(folder, currentURL: .success(currentURL), host: self)
            } catch {
                if operation.isCurrent { AccessRecovery.openRecent(folder, currentURL: .failure(error), host: self) }
            }
        }
    }

    func openGrantedFolder(_ folder: URL) {
        guard editAllowsImageChange(retry: { [weak self] in self?.openGrantedFolder(folder) }) else { return }
        inputIntent.invalidate()
        let operation = accessIntent.begin()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        navigationTask?.cancel()
        let lifecycle = folderOpenLifecycle("grant")
        navigationTask = Task { [self] in
            lifecycle(.started, nil)
            do {
                let services = try await operation.wait { try await accessServices.value }
                let id = try await operation.wait { try await services.grant(folder) }
                refreshRecents()
                try operation.check()
                openFolder(folder, rootID: id)
                lifecycle(.completed, nil)
            } catch {
                lifecycle(Task.isCancelled ? .rejected : .threw, Task.isCancelled ? .taskCancelled : nil)
                if operation.isCurrent { showAccessError(error) }
            }
        }
    }

    /// #600: reports one folder-open task's events to the test observer; does nothing when it is nil (production).
    private func folderOpenLifecycle(_ task: String)
        -> @MainActor (FolderOpenLifecycleEvent.Kind, FolderOpenLifecycleEvent.Reason?) -> Void {
        guard folderOpenLifecycleObserver != nil else { return { _, _ in } }
        folderOpenTaskCount += 1
        let number = folderOpenTaskCount
        return { [weak self] kind, reason in
            self?.folderOpenLifecycleObserver?(FolderOpenLifecycleEvent(task: task, number: number, kind: kind, reason: reason))
        }
    }

    private func openFolder(_ folder: URL, rootID: AccessRootID, currentItemID: ItemID? = nil) {
        // #1239: every folder entry retires a pending single-file open, also one made while another entry reads.
        session.supersedePendingInput()
        standaloneReadProbe?.cancel(); standaloneReadProbe = nil
        standaloneReadInput = nil
        standaloneWake = nil
        standaloneWatch?.cancel(); standaloneWatch = nil
        standaloneWatchTask?.cancel(); standaloneWatchTask = nil
        standaloneReconcileTask?.cancel(); standaloneGrantURL = nil
        standaloneReconcilePending = false
        standaloneRecheckAfterOpen = false
        if folderEntryRestore == nil { folderEntryRestore = makeFolderEntryRestore() }
        leaveWaitingAccess()
        presentationRootID = rootID
        scanReadContext = nil; presentationReadContext = nil
        searchProjection.cancel()
        gridSearch.reset()
        gridShell.setSearchTerm("")
        gridShell.showSearchEmpty(false)
        pendingGridCurrentItemID = currentItemID
        let operation = accessIntent.begin()
        if let window { GridWindowIdentity.enterFolder(folder, session: session, canvas: canvas, window: window) }
        else { session.enterFolderGrid(items: [], sourceVersion: .init(0)); canvas.showFailure() }
        retryIntent = nil
        retryFromFolderScan = false
        fileURL = nil
        inspector.select(itemID: nil, url: nil, access: nil)
        gridFolderRoot = rootID
        gridFolderURL = folder
        applyCurrentAccessState()
        let lifecycle = folderOpenLifecycle("scan")
        if waitingAccessPosition != nil { lifecycle(.rejected, .waitingAccess); return }
        setReadingFolderOwner(folder, awaitingStart: true)
        sidebarKnownCounts.removeAll()
        loadSidebarTree(folder, rootID: rootID, count: nil)
        gridProjection = FolderGridProjection()
        let pending = FolderSnapshot(version: .init(rootID: rootID, folder: folder, generation: 0),
            entries: [], isComplete: false)
        _ = gridProjection.apply(pending)
        gridView.display(pending, selectedItemID: nil)
        showGrid(reading: true)
        refreshRecents()
        navigationTask?.cancel()
        let current = generation
        navigationTask = Task { [self] in
            lifecycle(.entered, nil)
            var scanStarted = false
            var ended = false // one terminal lifecycle event per task (#600)
            do {
                let authority = FolderScanPresentationAuthority(access: operation, input: inputIntent.current, originatingTask: navigationTask)
                lifecycle(.started, nil)
                let services = try await operation.wait { try await accessServices.value }
                self.bindAccessMonitor(services.monitor)
                self.applyCurrentAccessState()
                try operation.check()
                let context = try await operation.wait { try await services.monitor.readContext(for: rootID) }
                self.scanReadContext = context
                self.applyCurrentAccessState()
                try operation.check()
                await self.captureRecoveryPosition(folder, rootID: rootID, services: services, context: context, operation: operation)
                try operation.check()
                if let hold = self.folderScanBeginHold {
                    await hold()
                    try operation.check()
                }
                scanStarted = true
                lifecycle(.scanBegan, nil)
                try await folderScanner(services).begin(folder: folder, rootID: rootID, canPresent: {
                    let allowed = authority.isCurrent && context.permit.isCurrent
                    if !allowed, !ended { ended = true; lifecycle(.rejected, .authorityRejected) }
                    return allowed
                }).value
                if !ended { ended = true; lifecycle(.completed, nil) }
            } catch {
                if !ended { ended = true; lifecycle(Task.isCancelled ? .rejected : .threw, Task.isCancelled ? .taskCancelled : nil) }
                if operation.isCurrent, generation == current {
                    handleFolderOpenFailure(error, folder: folder, scanStarted: scanStarted)
                }
            }
        }
    }

    /// Recovery for the current folder-open operation; callers retain the operation/generation guard.
    func handleFolderOpenFailure(_ error: any Error, folder: URL, scanStarted: Bool) {
        // Before begin there is no scan to finish the Reading State. Restore exactly as Cancel Reading
        // does before offering recovery, while preserving any terminal Lost Access presentation.
        let preScanFailure = !scanStarted
        // The failure is no choice: the restore keeps an open the user chose while the entry read (#1239).
        if preScanFailure, waitingAccessPosition == nil { session.presentAutomatically { cancelFolderEntry() } }
        if error as? FileAccessError == .corruptStore { showAccessError(error) }
        // A started scan owns its read-failure presentation. Session state may already belong to a Retry,
        // so grant recovery belongs only to failures before the scan started (#597).
        else if preScanFailure { promptForFolder(folder, currentImage: nil, direction: .next) }
    }

    private func loadSidebarTree(_ folder: URL, rootID: AccessRootID, count: Int?, failedRead: Bool = false) {
        if failedRead { sidebarFailedReadFolder = folder }
        else if sidebarFailedReadFolder != folder ||
            (session.folderScan?.failure == nil && session.folderScan?.snapshot?.isComplete == true) {
            sidebarFailedReadFolder = nil
        }
        let recoveringFailedRead = sidebarFailedReadFolder == folder
        cancelSidebarTree(preservingWatch: true)
        let generation = sidebarTreeGeneration
        if !recoveringFailedRead {
            gridShell.showFolderTree(current: GridSidebarFolder(url: folder, count: count), parent: nil, children: [])
        }
        sidebarTreeTask = Task(priority: .utility) { [weak self, accessServices] in
            var failureContext: AccessMonitor.ReadContext?
            var monitor: AccessMonitor?
            do {
                let services = try await accessServices.value
                monitor = services.monitor
                let context = try await services.monitor.readContext(for: rootID)
                failureContext = context
                try Task.checkCancellation()
                try context.permit.check()
                guard let self, self.sidebarTreeGeneration == generation,
                    self.gridFolderURL == folder else { return }
                let browser = self.sidebarBrowserOverride ?? SidebarFolderBrowser(
                    access: services.files, enumerator: SystemSidebarFolderEnumerator())
                let loader = SidebarFolderLoadSession(browser: browser)
                self.sidebarLoader = loader
                let recoveryParent = recoveringFailedRead ? try await browser.parent(in: folder, rootID: rootID) : nil
                let listingFolder = recoveryParent ?? folder
                let watch = try await services.watch.subscribe(rootID: rootID, folder: listingFolder,
                    recursive: true, onChange: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.gridFolderURL == folder,
                                self.sidebarWatchGeneration == generation || self.sidebarTreeGeneration == generation else { return }
                            self.loadSidebarTree(folder, rootID: rootID, count: nil)
                        }
                    })
                guard !Task.isCancelled, self.sidebarTreeGeneration == generation, context.permit.isCurrent else {
                    await watch.cancel()
                    return
                }
                let previous = self.sidebarWatchSubscription
                self.sidebarWatchSubscription = watch
                self.sidebarWatchGeneration = generation
                if let previous { Task { await previous.cancel() } }
                loader.start(folder: listingFolder, rootID: rootID, onRows: { [weak self] children, parentURL in
                    guard let self, self.sidebarTreeGeneration == generation,
                        self.gridFolderURL == folder, context.permit.isCurrent else { return }
                    let current = GridSidebarFolder(url: folder, count: self.sidebarKnownCounts[folder] ?? count)
                    if let recoveryParent {
                        self.gridShell.showFolderTree(current: current,
                            parent: GridSidebarFolder(url: recoveryParent, count: self.sidebarKnownCounts[recoveryParent]),
                            children: [], siblings: children.map { GridSidebarFolder(url: $0, count: self.sidebarKnownCounts[$0]) })
                    } else {
                        self.gridShell.showFolderTree(current: current,
                            parent: parentURL.map { GridSidebarFolder(url: $0, count: self.sidebarKnownCounts[$0]) },
                            children: children.map { GridSidebarFolder(url: $0) })
                    }
                }, onCount: { [weak self] child, imageCount in
                    guard let self, self.sidebarTreeGeneration == generation,
                        self.gridFolderURL == folder, context.permit.isCurrent else { return }
                    self.sidebarKnownCounts[child] = imageCount
                    self.gridShell.updateFolderCount(imageCount, for: child)
                }, onFailure: { [weak self] _ in
                    guard let self, self.sidebarTreeGeneration == generation,
                          self.gridFolderURL == folder, context.permit.isCurrent else { return }
                    Task { await services.monitor.reportReadFailure(rootID, from: context.stamp) }
                })
            } catch {
                if let failureContext, !Task.isCancelled, !(error is CancellationError) {
                    await monitor?.reportReadFailure(rootID, from: failureContext.stamp, error: error)
                }
            }
        }
    }
    private func cancelSidebarTree(preservingWatch: Bool = false) {
        sidebarTreeGeneration = UUID()
        sidebarTreeTask?.cancel()
        sidebarTreeTask = nil
        sidebarLoader?.cancel()
        sidebarLoader = nil
        if !preservingWatch {
            sidebarFailedReadFolder = nil
            if let watch = sidebarWatchSubscription { Task { await watch.cancel() } }
            sidebarWatchSubscription = nil
            sidebarWatchGeneration = nil
        }
        sidebarKnownCounts.removeAll()
    }

    func navigate(_ direction: NavigationDirection) {
        guard let file = fileURL else { return }
        if session.folderScan?.queueNavigation(direction, folder: file.deletingLastPathComponent(), input: file) == true { return }
        pagingGrantOfferID = UUID()
        let offerID = pagingGrantOfferID
        let operation = accessIntent.navigation()
        navigationTask?.cancel()
        let current = generation
        navigationTask = Task { [self] in
            do {
                let authority = FolderScanPresentationAuthority(access: operation, input: inputIntent.current, originatingTask: navigationTask)
                let services = try await operation.wait { try await accessServices.value }
                let root = try await operation.wait { await services.files.rootCovering(file) }
                try operation.check()
                guard generation == current else { return }
                if let root {
                    bindAccessMonitor(services.monitor)
                    presentationRootID = root
                    applyCurrentAccessState()
                    try operation.check()
                    let context = try await operation.wait { try await services.monitor.readContext(for: root) }
                    scanReadContext = context
                    await captureRecoveryPosition(file.deletingLastPathComponent(), rootID: root, services: services, context: context, operation: operation)
                    try operation.check()
                    try await folderScanner(services).begin(folder: file.deletingLastPathComponent(), rootID: root,
                        input: file, pending: direction, canPresent: { authority.isCurrent && context.permit.isCurrent }).value
                } else {
                    await offerPagingGrant(file, direction: direction, offerID: offerID) { operation.isCurrent && self.generation == current }
                }
            } catch {
                if operation.isCurrent, generation == current {
                    if error is FileAccessError {
                        await offerPagingGrant(file, direction: direction, offerID: offerID) { operation.isCurrent && self.generation == current }
                    } else { showAccessError(error) }
                }
            }
        }
    }

    /// ←/→ on an image whose folder is not an Access Root (#686, decision 3.4): the Capture Folder gets the capture
    /// wording, and once declined it is not offered again in this session; ←/→ then stays on the one image.
    private var pagingGrantOfferID = UUID()

    private func offerPagingGrant(_ file: URL, direction: NavigationDirection, offerID: UUID, isCurrent: () -> Bool) async {
        let folder = file.deletingLastPathComponent()
        let paging = await captureFolderGate.paging(in: folder)
        let defaultDownloadsPaging = captureFolderGate.consumeDefaultDownloadsPagingOffer(for: folder)
        guard isCurrent(), pagingGrantOfferID == offerID, case let .prompt(wording) = paging else { return }
        promptForFolder(folder, currentImage: file, direction: direction, wording: wording,
                        defaultDownloadsPaging: defaultDownloadsPaging, offerID: offerID)
    }

    private func promptForFolder(_ folder: URL, currentImage: URL?, direction: NavigationDirection, mismatch: Bool = false,
                                 wording: FolderGrantWording = .generic, defaultDownloadsPaging: Bool = false,
                                 offerID: UUID? = nil) {
        guard let window, window.attachedSheet == nil else { return }
        let current = generation
        let operation = accessIntent.current
        let selected: (URL) -> Void = { [weak self] chosen in
            guard let self, operation.isCurrent, self.generation == current,
                  offerID.map({ self.pagingGrantOfferID == $0 }) ?? true else { return }
            self.navigationTask = Task { [self] in
                do {
                    let services = try await operation.wait { try await accessServices.value }
                    let id = try await operation.wait { try await services.grant(chosen) }
                    refreshRecents()
                    guard operation.isCurrent, generation == current,
                          offerID.map({ pagingGrantOfferID == $0 }) ?? true else { return }
                    if let currentImage {
                        let authority = FolderScanPresentationAuthority(access: operation, input: inputIntent.current, originatingTask: navigationTask)
                        let contains: Bool
                        do {
                            contains = try await operation.wait { try await services.files.withLease(.root(id, file: currentImage)) { _ in true } }
                        } catch FileAccessError.outsideRoot { contains = false }
                        guard offerID.map({ pagingGrantOfferID == $0 }) ?? true else { return }
                        if contains {
                            bindAccessMonitor(services.monitor)
                            presentationRootID = id
                            applyCurrentAccessState()
                            try operation.check()
                            let context = try await operation.wait { try await services.monitor.readContext(for: id) }
                            scanReadContext = context
                            await captureRecoveryPosition(currentImage.deletingLastPathComponent(), rootID: id, services: services, context: context, operation: operation)
                            try operation.check()
                            try await folderScanner(services).begin(folder: currentImage.deletingLastPathComponent(), rootID: id,
                                input: currentImage, pending: direction, canPresent: { authority.isCurrent && context.permit.isCurrent }).value
                        } else {
                            promptForFolder(folder, currentImage: currentImage, direction: direction, mismatch: true,
                                            wording: wording, defaultDownloadsPaging: defaultDownloadsPaging, offerID: offerID)
                        }
                    } else { inputIntent.invalidate(); openFolder(chosen, rootID: id) }
                } catch { if operation.isCurrent { showAccessError(error) } }
            }
        }
        let declined: () -> Void = { [weak self] in
            guard let self, operation.isCurrent, self.generation == current,
                  offerID.map({ self.pagingGrantOfferID == $0 }) ?? true else { return }
            self.captureFolderGate.declined(folder, wording: wording, defaultDownloadsPaging: defaultDownloadsPaging)
        }
        if let folderGrantRequestOverride {
            folderGrantRequestOverride(FolderGrantPromptRequest(folder: folder, wording: wording, mismatch: mismatch,
                                                                selected: selected, declined: declined))
        } else if let folderGrantPromptOverride { folderGrantPromptOverride(folder, selected) }
        else {
            FolderGrantPrompt.request(folder: folder, window: window, mismatch: mismatch, wording: wording,
                                      selected: selected, declined: declined)
        }
    }

    private func showAccessError(_ error: Error) {
        filesystemLogger.error("Access operation outcome=failed error=\(String(describing: error), privacy: .private)")
        showAccessMessage(String(localized: "Folder Access Failed"))
    }
    private func showInputMessage(_ notice: ViewerInputNotice) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        switch notice {
        case .unsupported(let name):
            alert.messageText = String(localized: "This File Can’t Be Opened")
            alert.informativeText = String(format: String(localized: "“%@” isn’t a supported image format."), name)
        case .rejected:
            alert.messageText = String(localized: "None of These Files Can Be Opened")
            alert.informativeText = String(localized: "None of the dropped or opened files is a supported image.")
        case .multipleFolders:
            alert.messageText = String(localized: "Open One Folder at a Time")
            alert.informativeText = String(localized: "Drop or open a single folder to continue.")
        case .accessFailed:
            alert.messageText = String(localized: "This File Can’t Be Opened")
            alert.informativeText = String(localized: "Choose this image again to reconnect access.")
        }
        alert.addButton(withTitle: String(localized: "OK"))
        alert.beginSheetModal(for: window)
    }
    private func showAccessMessage(_ message: String) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.beginSheetModal(for: window)
    }
}

// Native effects only. The Session decides command availability and transitions.
extension CanvasWindowController: ViewerSessionNavigationHost {
    var inspectorVisible: Bool { session.inspectorFocus.isVisible }
    var hasImage: Bool { canvas.hasImage }
    var focusContext: FocusContext {
        if window?.firstResponder === recogniseTextAdapter.focusableNotice { return .tools }
        // #687 fix r5 (F6): 拷贝 and 关闭 are panel controls like the notice; the editor stays text input.
        if let view = window?.firstResponder as? NSView, view !== recogniseTextAdapter.panelEditor,
           recogniseTextAdapter.panelKeyViews.contains(where: { $0 === view }) { return .tools }
        let controls: [NSView] = stateHost.buttons + chromeOverlay.tools
        if let view = window?.firstResponder as? NSView,
           controls.contains(where: { view === $0 || view.isDescendant(of: $0) }) { return .tools }
        if let view = window?.firstResponder as? NSView,
           view === gridView || view.isDescendant(of: gridView) { return .canvas }
        if isGridSearchFocused { return .textInput }
        if isGridShellFocused { return .tools }
        if window?.firstResponder is NSTextInputClient { return .textInput }
        return window?.firstResponder === canvas ? .canvas : .panel
    }
    private var isGridSearchFocused: Bool {
        guard gridShell != nil, gridShell.isGridSurface, !gridShell.searchField.isHidden,
              let responder = window?.firstResponder else { return false }
        return responder === gridShell.searchField || responder === gridShell.searchField.currentEditor()
    }
    struct GridSearchEditorState {
        let selection: NSRange?
    }
    func captureGridSearchEditor() -> GridSearchEditorState? {
        guard isGridSearchFocused else { return nil }
        return GridSearchEditorState(selection: (gridShell.searchField.currentEditor() as? NSTextView)?.selectedRange)
    }
    func restoreGridSearchEditor(_ state: GridSearchEditorState) {
        gridShell.preserveRestoredSearchEditorThroughMenuDispatch()
        gridShell.focusSearch()
        if let selection = state.selection {
            (gridShell.searchField.currentEditor() as? NSTextView)?.selectedRange = selection
        }
    }
    private var isGridShellFocused: Bool {
        guard gridShell != nil, !gridShell.isHidden,
              let view = window?.firstResponder as? NSView else { return false }
        return view === gridShell || view.isDescendant(of: gridShell)
    }
    private var isInspectorFocused: Bool {
        guard inspectorHost != nil, let view = window?.firstResponder as? NSView else { return false }
        return view === inspectorHost || view.isDescendant(of: inspectorHost)
    }
    private func focusInspectorCloseButton() {
        func findClose(in view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == "inspector.close" { return view }
            return view.subviews.lazy.compactMap(findClose).first
        }
        session.updateFocus(.panel)
        inspectorHost.layoutSubtreeIfNeeded()
        if let close = findClose(in: inspectorHost) { _ = window?.makeFirstResponder(close) }
    }
    @discardableResult
    func route(_ command: CommandID, from entry: CommandEntry, commandModified: Bool = false) -> Bool {
        if command == .search, gridSearchAvailable { gridShell.focusSearch(); return true }
        if !gridView.isHidden && (command == .preview || command == .enter) {
            prepareGridPreview()
        }
        session.updateFocus(focusContext)
        session.setMenuTracking(menuTracking())
        if command == .escape, routeAnnotateEscape() { return true }
        if command == .escape, routeTextEscape() { return true }
        // Bare ←/→ arrive as menu key equivalents as well as canvas keys.
        if command == .previous || command == .next, window?.currentEvent?.type == .keyDown {
            return canvas.preservingKeyboardFocusRing { router.route(command, from: entry, to: session) }
        }
        return router.route(command, from: entry, to: session, commandModified: commandModified)
    }
    private func prepareGridPreview() {
        gridPreviewScrollOffset = gridView.contentOffset
        session.beginBrowsing(items: gridView.displayedItemIDs,
            sourceVersion: .init(gridProjection.snapshot?.version.generation ?? 0),
            scrollAnchor: gridView.firstVisibleItemID())
    }
    private func returnToFolder(of file: URL) {
        let operation = accessIntent.navigation()
        navigationTask?.cancel()
        let current = generation
        navigationTask = Task { [self] in
            do {
                let services = try await operation.wait { try await accessServices.value }
                guard let root = try await operation.wait({ await services.files.rootCovering(file) }) else { return }
                try operation.check()
                guard generation == current else { return }
                let destination = try await operation.wait {
                    try await services.files.withLease(.root(root, file: file)) { lease in
                        GridSingleImageReturnPolicy.destination(for: file,
                            root: ItemIdentityRoot(id: root, url: lease.url))
                    }
                }
                openFolder(destination.folder, rootID: root, currentItemID: destination.currentItemID)
            } catch {
                if operation.isCurrent, generation == current { showAccessError(error) }
            }
        }
    }
    func performCanvas(_ command: CommandID, from entry: CommandEntry) {
        _ = canvas.apply(command, from: entry)
    }
    func performCanvasZoom(_ command: CommandID, from entry: CommandEntry) -> Double? {
        canvas.apply(command, from: entry)
    }
    func requestOpen() { onOpenRequest?() }
    func showInspector(_ visible: Bool) {
        if visible { bindFileGrantInspectorFailure(input: inputIntent.current) }
        inspectorHost.isHidden = !visible
        layoutInspector()
        syncInspector()
        relinkRecogniseTextNotice()
        recogniseTextAdapter.relayout()
    }
    func relinkRecogniseTextNotice() {
        stateHost.linkKeyViews(to: canvas, chrome: chromeOverlay)
    }
    /// Public toggle for the grid footer's later info button.
    func toggleInspector() { _ = route(.inspector, from: .button) }
    func makeGridImageContextMenu(for id: ItemID) -> NSMenu? {
        guard !gridView.isHidden, waitingAccessPosition == nil, let rootID = gridFolderRoot else { return nil }
        let entries = gridView.displayedItemIDs.compactMap { gridView.entry(for: $0) }
        let captured = ImageContextMenu(clickedItemID: id, selection: session.selection, entries: entries)
        guard !captured.isEmpty else { return nil }
        let controller = GridImageContextMenu { [weak self] action in
            self?.performGridImageContextAction(action, captured: captured, rootID: rootID)
        }
        controller.menu.appearance = window?.effectiveAppearance
        controller.isAvailable = { [weak self] action in
            guard let self else { return false }
            let resolved = self.resolveGridImageContext(captured, rootID: rootID)
            if action == .getInfo { return resolved.contains { $0.itemID == captured.clickedItemID } }
            return !resolved.isEmpty
        }
        controller.onOpen = { [weak self] in self?.session.setImageContextMenuOpen(true) }
        controller.onClose = { [weak self] in
            guard let self else { return }
            self.session.setImageContextMenuOpen(false)
            if self.session.mode == .browsing, !self.gridView.isHidden {
                _ = self.window?.makeFirstResponder(self.gridView.collectionView)
            }
            // AppKit sends a chosen item's action after menuDidClose. Keep its weak target
            // alive until the next menu replaces it or the window closes.
        }
        controller.updateAvailability()
        activeImageContextMenu = controller
        return controller.menu
    }
    private func resolveGridImageContext(_ captured: ImageContextMenu, rootID: AccessRootID,
                                         checkDisk: Bool = false) -> [FolderEntry] {
        let readable = waitingAccessPosition == nil && gridFolderRoot == rootID &&
            accessMonitor?.state.snapshot(for: rootID)?.availability == .readable
        let entries = gridView.displayedItemIDs.compactMap { gridView.entry(for: $0) }
        return captured.resolvedEntries(in: entries, rootReadable: readable) { url in
            !checkDisk || FileManager.default.fileExists(atPath: url.path)
        }
    }
    private func performGridImageContextAction(_ action: GridImageContextMenu.Action,
                                                captured: ImageContextMenu, rootID: AccessRootID) {
        guard !resolveGridImageContext(captured, rootID: rootID).isEmpty,
              let folder = gridFolderURL else { return }
        imageContextActionGeneration = UUID()
        let generation = imageContextActionGeneration
        // #1239: Quick Look is the user's choice of another image when it is chosen, before the access step below;
        // a newer choice made during that step wins. The other actions choose no image.
        let choice = action == .quickLook ? session.supersedePendingInput() : nil
        imageContextActionTask?.cancel()
        imageContextActionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let services = try await accessServices.value
                let context = try await services.monitor.readContext(for: rootID)
                try await services.files.withLease(.root(rootID, file: folder)) { _ in
                    try Task.checkCancellation()
                    try context.permit.check()
                    try await MainActor.run {
                        guard self.imageContextActionGeneration == generation,
                              !self.imageContextWindowClosed else { return }
                        let entries = self.resolveGridImageContext(captured, rootID: rootID, checkDisk: true)
                        guard !entries.isEmpty else { return }
                        switch action {
                        case .quickLook:
                            guard choice?.isCurrent == true, self.session.mode == .browsing, !self.gridView.isHidden
                            else { return }
                            self.prepareGridPreview()
                            // The clicked item must survive the disk check above. A single
                            // target still previews the captured folder range; a multi-selection
                            // is limited to its surviving selected targets.
                            let previewIDs = captured.target.itemIDs.count > 1
                                ? entries.map(\.itemID) : captured.openingItemIDs
                            self.session.preview(captured, availableItemIDs: previewIDs)
                        case .getInfo:
                            guard entries.contains(where: { $0.itemID == captured.clickedItemID }) else { return }
                            self.session.focus(captured.clickedItemID)
                            self.gridView.setCurrentItemID(captured.clickedItemID)
                            self.syncInspector()
                            self.session.setInspectorVisible(true)
                        case .reveal: self.fileRevealer.reveal(entries.map(\.url))
                        case .copyPath: self.pathCopier.copyPaths(entries.map(\.url))
                        }
                    }
                }
            } catch { /* A revoked lease or vanished target cannot retarget another file. */ }
        }
    }
    /// Await the current menu operation when an App integration test needs to assert a silent no-op.
    func waitForGridImageContextAction() async { await imageContextActionTask?.value }
    /// The viewer surface, with the folder sidebar beside it when this preview came from the grid (#444).
    private func showViewerSurface() {
        presentation.viewerSidebarAvailable = session.canToggleViewerSidebar
        presentation.showViewer()
    }
    private func layoutInspector() {
        guard inspectorHost != nil else { return }
        if let width = window?.contentView?.bounds.width {
            let overlay = InspectorPanelLayout.overlaysContent(at: width)
            if overlay != inspectorOverlayMode {
                inspectorOverlayMode = overlay
                inspectorHost.rootView = inspectorRootView(overlay: overlay)
            }
        }
        presentation.viewerSidebarAvailable = session.canToggleViewerSidebar
        presentation.layoutInspector(visible: inspectorVisible && !inspectorHost.isHidden)
        layoutRebindStrip()
        canvas.synchronizeViewport()
    }
    private func inspectorRootView(overlay: Bool) -> MotionPolicyContent<InspectorPanel> {
        MotionPolicyContent(policy: motionPolicy) {
            InspectorPanel(model: inspector, session: session, topInset: overlay ? 12 : 0,
                close: { [weak self] in _ = self?.route(.inspector, from: .button) },
                restoreCanvasFocus: { [weak self] in
                    guard let self else { return }
                    _ = self.window?.makeFirstResponder(self.gridView.isHidden ? self.canvas : self.gridView.collectionView)
                }, updateFocus: { [weak self] focus in self?.session.updateFocus(focus) },
                allowsCloseFocus: { [weak self] in self?.isGridSearchFocused != true })
        }
    }
    private func bindFileGrantInspectorFailure(input: AccessOperation) {
        inspector.onReadFailure = { [weak self] url, access, _ in
            guard let self, case .fileGrant(let original) = access,
                  self.presentationRootID == nil, self.gridFolderRoot == nil,
                  self.fileURL?.standardizedFileURL.resolvingSymlinksInPath()
                    == url.standardizedFileURL.resolvingSymlinksInPath() else { return }
            self.reportFileGrantReadFailure(original, input: input)
        }
    }
    private func syncInspector(refresh: Bool = false) {
        // Passive window updates retain their origin; explicit new reads obtain the current input.
        if refresh { bindFileGrantInspectorFailure(input: inputIntent.current) }
        guard waitingAccessPosition == nil, session.inspectorFocus.isVisible else {
            inspector.select(itemID: nil, url: nil, access: nil); return
        }
        if !gridView.isHidden {
            guard let id = session.selection.currentItemID, let entry = gridProjection.entry(for: id),
                  let root = gridFolderRoot else {
                inspector.select(itemID: nil, url: nil, access: nil); return
            }
            let revisionKey = "\(entry.resourceIdentifier.map { "id:\($0)" } ?? "id:nil")|" +
                "\(entry.fileSize.map { "bytes:\($0)" } ?? "bytes:nil")|" +
                "\(entry.modificationDate.map { "modified:\($0.timeIntervalSinceReferenceDate)" } ?? "modified:nil")"
            inspector.select(itemID: id, url: entry.url, access: .root(root, file: entry.url),
                revision: revisionKey, refresh: refresh)
        } else if let fileURL {
            let access = retryIntent?.accessRequest ?? gridFolderRoot.map { AccessRequest.root($0, file: fileURL) } ?? .fileGrant(fileURL)
            let revision = session.imageLoader.presented?.key.revision
            let revisionKey = revision.map { "\($0.resourceIdentifier ?? "")|\($0.byteCount)|\($0.modificationDate?.timeIntervalSinceReferenceDate ?? -1)" }
            inspector.select(itemID: session.currentItemID, url: fileURL, access: access,
                revision: revisionKey, refresh: refresh)
        } else { inspector.select(itemID: nil, url: nil, access: nil) }
    }
    func applyFocus(_ focus: FocusContext) {
        if focus == .textInput, let editor = recogniseTextAdapter.panelEditor {
            _ = window?.makeFirstResponder(editor)
            return
        }
        // #444 fix round 1: Tab past the last viewer control, or Shift-Tab from the canvas, gives the visible Inspector
        // focus; its close button is its only key view.
        if focus == .textInput, gridView.isHidden, inspectorVisible { focusInspectorCloseButton(); return }
        guard focus == .canvas else { return }
        _ = window?.makeFirstResponder(gridView.isHidden ? canvas : gridView.collectionView)
    }
    func presentGridItem(_ id: ItemID) {
        guard let entry = gridProjection.entry(for: id), let rootID = gridFolderRoot,
              gridProjection.snapshot?.version.rootID == rootID else { return }
        searchProjection.cancel()
        showViewerSurface()
        inspectorHost.isHidden = !inspectorVisible
        layoutInspector()
        open(entry.url, accessRequest: .root(rootID, file: entry.url), fromFolderScan: true)
    }
    func returnToGrid() {
        guard gridFolderRoot != nil, let folder = gridProjection.snapshot?.version.folder ?? gridFolderURL else { return }
        let returnedCurrent = session.currentItemID
        let currentChanged = returnedCurrent != gridView.currentItemID
        session.setInspectorVisible(false)
        session.closeImage()
        canvas.showFailure()
        fileURL = nil
        if let snapshot = gridProjection.snapshot {
            GridWatchedSearchRefresh.restoreGrid(snapshot, session: session,
                search: gridSearch, grid: gridView, shell: gridShell)
            showGrid()
            if let offset = gridPreviewScrollOffset { gridView.restoreContentOffset(offset) }
            else if let anchor = session.scrollAnchor { gridView.scrollTo(anchor) }
            // Reveal the wrapped return item only as far as needed from the saved Grid viewport.
            if currentChanged, let returnedCurrent { gridView.reveal(returnedCurrent) }
        } else { showGrid() }
        if let window { GridWindowIdentity.showFolder(folder, in: window, realFolder: gridProjection.snapshot?.version.folder) }
    }
    func showGrid(reading: Bool = false) {
        // #1222: a viewer save HUD goes with the viewer.
        removeAnnotateResultHUD()
        if waitingAccessPosition != nil { showWaitingAccessState(); return }
        presentation.showGrid(reading: reading)
        inspectorHost.isHidden = reading || !inspectorVisible
        layoutInspector()
        if reading {
            showReadingState()
        } else {
            let current = pendingGridCurrentItemID ?? session.selection.currentItemID
            pendingGridCurrentItemID = nil
            gridView.activate(currentItemID: current)
        }
        syncInspector(refresh: !reading)
    }
    private func updateGridSearch(_ term: String) {
        guard gridSearchAvailable else { gridShell.setSearchTerm(gridSearch.term); return }
        gridSearch.setTerm(term, currentItemID: gridView.currentItemID)
        guard let snapshot = gridProjection.snapshot, snapshot.isComplete else { return }
        displaySearchedGrid(snapshot)
    }
    private func displaySearchedGrid(_ source: FolderSnapshot) {
        let term = gridSearch.term
        if term.isEmpty {
            searchProjection.cancel()
            presentSearchedGrid(source, source: source)
            return
        }
        searchProjection.schedule(source, term: term) { [weak self] filtered in
            guard let self, self.gridProjection.snapshot == source,
                  self.gridSearch.term == term else { return }
            self.presentSearchedGrid(filtered, source: source)
        }
    }
    private func presentSearchedGrid(_ filtered: FolderSnapshot, source: FolderSnapshot) {
        GridSearchReconciler.present(filtered, source: source, session: session,
            search: gridSearch, grid: gridView, shell: gridShell,
            onReconciled: { [weak self] in self?.syncInspectorAfterGridReconciliation() })
    }
    private func syncInspectorAfterGridReconciliation() { syncInspector() }
    private func applyGridSort(_ action: FolderMenuAction) {
        guard gridSearchAvailable, session.hasFolderSource,
              session.filePreviewSet == nil, session.previewSet == nil else { return }
        let selection = FolderMenuSelection(conditions: session.folderConditions,
            loopEnabled: session.folderLoopEnabled, recursiveEnabled: session.folderRecursiveEnabled)
        session.setFolderConditions(FolderMenuPolicy.applying(action, to: selection).conditions)
    }
    private func showReadingState() {
        stateHost.display(.readingFolder)
        if let cancel = stateHost.buttons.first {
            gridShell.linkKeyViews(from: cancel)
            window?.makeFirstResponder(cancel)
        }
    }
    /// 「读取失败」 (24F-A) in the grid shell's content area: failed footer, 「重试」 focused (#238).
    private func showReadFailedState() {
        guard session.folderScan?.failure != nil, waitingAccessPosition == nil else { return }
        setReadingFolderOwner(nil)
        stateHost.refresh()
        // On the reading surface only: a silent refresh failing under a shown grid keeps the grid and its footer.
        guard gridShell.isGridSurface, gridView.isHidden, let page = stateHost.readFailedView else { return }
        gridShell.setReadFailedStatus(true)
        if let folder = gridFolderURL, let rootID = gridFolderRoot, sidebarFailedReadFolder != folder {
            loadSidebarTree(folder, rootID: rootID, count: nil, failedRead: true)
        }
        gridShell.linkKeyViews(from: page.retryButton, through: page.chooseOtherButton)
        _ = window?.makeFirstResponder(page.retryButton)
    }
    private func cancelFolderEntry() {
        setReadingFolderOwner(nil)
        session.supersedePendingInput() // #1239: Cancel Reading is the user's newest choice.
        // Cancel Reading during a Retry from 「读取失败」 returns to it. The entry keeps its access authority and
        // restore point for the Retry that completes it (#238).
        if session.folderScan?.isRetryingFailedRead == true {
            session.cancelFolderReading()
            showReadFailedState()
            return
        }
        navigationTask?.cancel()
        _ = accessIntent.begin()
        pendingGridCurrentItemID = nil
        let restore = folderEntryRestore
        folderEntryRestore = nil
        guard let target = session.cancelFolderEntry() else {
            // Cancel Reading during a Retry from 「读取失败」 returns to it (#238).
            session.cancelFolderReading()
            showReadFailedState()
            return
        }
        restore?(target)
    }
    /// Native half of the restore point; the Session records the target, stops the scan and restores its own state.
    private func makeFolderEntryRestore() -> ((FolderEntryRestoreTarget) -> Void) {
        let completeGrid = gridFolderRoot != nil && gridProjection.snapshot?.isComplete == true
        let root = completeGrid ? gridFolderRoot : nil, folder = completeGrid ? gridFolderURL : nil
        let projection = completeGrid ? gridProjection : FolderGridProjection()
        let offset = gridView.contentOffset, previewOffset = completeGrid ? gridPreviewScrollOffset : nil
        let request = retryIntent?.accessRequest, fromFolder = retryFromFolderScan
        let priorSearchTerm = gridSearch.term, priorCurrent = gridView.currentItemID
        let priorPresentationRoot = presentationRootID
        let priorScanContext = scanReadContext, priorImageContext = presentationReadContext
        let priorWaitingPosition = waitingAccessPosition, priorLossCause = accessLossCause
        let priorSidebarParent = gridShell.folderTree.parent
        let priorRecoveryReference = folderRecoveryReference, priorRecoveryURLs = folderRecoveryURLs
        session.beginFolderEntry(shownImage: fileURL, hasCompleteGrid: completeGrid)
        return { [weak self] target in
            guard let self else { return }
            // The abandoned scan captured its own identity; the restored grid owns the prior one.
            folderRecoveryReference = priorRecoveryReference
            folderRecoveryURLs = priorRecoveryURLs
            gridFolderRoot = root
            gridFolderURL = folder
            presentationRootID = priorPresentationRoot
            scanReadContext = priorScanContext
            presentationReadContext = priorImageContext
            if let priorWaitingPosition {
                waitingAccessPosition = priorWaitingPosition
                accessLossCause = priorLossCause
                presentationRootID = priorWaitingPosition.rootID
                gridFolderRoot = nil; gridFolderURL = nil
                // The abandoned target already named the window; the page owns it again.
                gridProjection = FolderGridProjection()
                gridView.clearPresentation()
                cancelSidebarTree()
                // Restore page 26's lost row as well as its content, before monitor reconciliation.
                gridShell.showFolderTree(current: GridSidebarFolder(url: priorWaitingPosition.folderURL,
                    accessLossCause: priorLossCause ?? .unknown), parent: priorSidebarParent, children: [])
                WindowImageTitle.apply(to: window, imageURL: nil)
                showWaitingAccessState()
                if let snapshot = accessMonitor?.state.snapshot(for: priorWaitingPosition.rootID) {
                    if case .lost = snapshot.availability { handleAccessLoss(priorWaitingPosition.rootID, counter: snapshot.counter) }
                    else { recoverWaitingAccess(priorWaitingPosition.rootID, counter: snapshot.counter) }
                }
                return
            }
            applyCurrentAccessState()
            guard waitingAccessPosition == nil else { return }
            if let root, let folder { loadSidebarTree(folder, rootID: root, count: nil) }
            else { cancelSidebarTree() }
            gridProjection = projection
            gridPreviewScrollOffset = previewOffset
            switch target {
            case .grid:
                guard let snapshot = projection.snapshot else { return }
                gridSearch.setTerm(priorSearchTerm, currentItemID: priorCurrent)
                gridShell.setSearchTerm(priorSearchTerm)
                completeGridDisplay(snapshot, currentItemID: priorCurrent, offset: offset)
                if let window { GridWindowIdentity.showFolder(snapshot.version.folder, in: window, realFolder: snapshot.version.folder) }
            case .viewer(let file):
                // A grid preview reopens inside its restored grid; Esc still returns there.
                presentation.viewerSidebarAvailable = session.canToggleViewerSidebar
                presentation.show(target)
                inspectorHost.isHidden = !inspectorVisible
                layoutInspector()
                open(file, accessRequest: request, fromFolderScan: fromFolder || root != nil)
            case .empty:
                restoreEmptyFolderEntry()
            case .readFailed:
                if session.folderScan?.failure != nil { showReadFailedState() } else { restoreEmptyFolderEntry() }
            }
        }
    }
    private func restoreEmptyFolderEntry() {
        setReadingFolderOwner(nil)
        presentationRootID = nil; scanReadContext = nil; presentationReadContext = nil
        cancelSidebarTree()
        gridShell.showFolder(nil)
        searchProjection.cancel()
        gridFolderRoot = nil
        gridFolderURL = nil
        gridProjection = FolderGridProjection()
        gridPreviewScrollOffset = nil
        session.leaveBrowsing()
        showViewerSurface()
        canvas.showFailure()
        window?.title = "Mado"
        window?.representedURL = nil
        stateHost.refresh()
    }
    private func consumePanelKey(_ event: NSEvent) -> Bool {
        // #1222: Tab, Esc, Space and Return around the save Result HUD's one button.
        if let handled = consumeAnnotateResultHUDKey(event) { return handled }
        if let handled = consumeAnnotateKey(event) { return handled }
        // #1050 audit r1 M2: an open crop draft takes a bare Esc and Tab ahead of the Inspector's focus rules,
        // whichever of the canvas, Cancel or Accept holds focus; Tab walks only canvas, Cancel and Accept.
        if session.hasCropDraft, [48, 53].contains(event.keyCode), window?.attachedSheet == nil, !menuTracking(),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if event.keyCode == 53 { cancelCrop() } else { cropTab(reverse: event.modifierFlags.contains(.shift)) }
            return true
        }
        if waitingAccessPosition != nil, window?.attachedSheet == nil, !menuTracking(), event.keyCode == 53 { return true }
        // #114: an open Display panel gets first refusal of Esc and Tab, ahead of the Inspector and grid rules.
        if let gridShell, window?.attachedSheet == nil, !menuTracking(),
           let handled = gridShell.routeDisplayPanelKey(event, firstResponder: window?.firstResponder) { return handled }
        if event.keyCode == 34, event.modifierFlags.contains(.command),
           event.modifierFlags.intersection([.control, .option]).isEmpty,
           !menuTracking() {
            let searchEditor = captureGridSearchEditor()
            let handled = route(.inspector, from: .key)
            if handled, let searchEditor { restoreGridSearchEditor(searchEditor) }
            return handled
        }
        if !gridView.isHidden, !isGridSearchFocused, focusContext != .textInput,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if event.keyCode == 49 { return route(.preview, from: .key) }
            if event.keyCode == 36 || event.keyCode == 76 { return route(.enter, from: .key) }
        }
        if InspectorEscapePolicy.handlesEscape(inspectorVisible: inspectorVisible,
            menuTracking: menuTracking(), focus: focusContext, keyCode: event.keyCode,
            gridSearchFocused: isGridSearchFocused) {
            return route(.escape, from: .key)
        }
        // #444: the viewer's sidebar rows and divider do not handle Tab; the Session walks canvas → tools → sidebar,
        // and AppKit's own loop would be refused at the canvas while the Session focus is still on the tools.
        if event.keyCode == 48, !menuTracking(), event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let view = window?.firstResponder as? NSView, gridShell.viewerSidebarKeyViews.contains(where: { $0 === view }) {
            session.tab(reverse: event.modifierFlags.contains(.shift))
            return true
        }
        guard !menuTracking(), inspectorVisible else { return false }
        // #444 fix round 1: in the viewer the Inspector's close button leaves through the Session's ring (Tab to the
        // canvas, Shift-Tab to the last viewer control); AppKit's own loop would be refused at the canvas.
        if gridView.isHidden, isInspectorFocused, event.keyCode == 48,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            session.tab(reverse: event.modifierFlags.contains(.shift))
            return true
        }
        if !gridView.isHidden, event.keyCode == 48 {
            let reverse = event.modifierFlags.contains(.shift)
            if isInspectorFocused {
                _ = window?.makeFirstResponder(reverse ? gridShell.lastFooterKeyView : gridView.collectionView)
                return true
            }
            if focusContext == .canvas {
                if reverse { focusInspectorCloseButton() }
                else { _ = window?.makeFirstResponder(gridShell.firstFooterKeyView) }
                return true
            }
            if isGridSearchFocused || isGridShellFocused {
                let current = isGridSearchFocused ? gridShell.searchField : window?.firstResponder as? NSView
                if let current, let adjacent = gridShell.adjacentFooterKeyView(to: current, reverse: reverse) {
                    _ = window?.makeFirstResponder(adjacent)
                } else if reverse {
                    _ = window?.makeFirstResponder(gridView.collectionView)
                } else {
                    focusInspectorCloseButton()
                }
                return true
            }
        }
        if event.keyCode == 48 && session.inspectorFocus.focus == .canvas {
            session.tab(reverse: event.modifierFlags.contains(.shift))
            return true
        }
        guard focusContext != .canvas else { return false }
        if event.keyCode == 48 && (focusContext == .tools || event.modifierFlags.contains(.shift)) {
            session.tab(reverse: event.modifierFlags.contains(.shift))
            return true
        }
        return false
    }
    func windowDidUpdate(_ notification: Notification) {
        stateHost.refresh()
        if waitingAccessPosition != nil {
            stateHost.isHidden = true
            stateHost.setAccessibilityHidden(true)
        }
        if inspectorVisible { syncInspector() }
        refreshChromeForImage()
    }
    /// The file label, its position and the tools follow the loader's file once per open and once per image shown or
    /// failed, from the loader's own callbacks as well as the next window update (#1297).
    private func refreshChromeForImage() {
        guard chromeOverlay != nil else { return }
        if chromeGeneration != generation || chromeHasImage != canvas.hasImage {
            let opened = chromeGeneration != generation
            chromeGeneration = generation; chromeHasImage = canvas.hasImage
            chromeOverlay.refresh(session: session)
            relinkRecogniseTextNotice()
            if opened { session.activity() }
        }
    }
}

// Untested native effect; the Session runs it only after menu and Inspector/panel Esc (package-tested).
extension CanvasWindowController: ViewerSingleImageReturnHost {
    // #444: the 返回网格 tool asks during window setup, before the grid exists.
    var canReturnToFolder: Bool { gridView?.isHidden == true && fileURL != nil && window?.attachedSheet == nil }
    func returnSingleImageToFolder() {
        if let fileURL { returnToFolder(of: fileURL) }
    }
}

// Untested native titlebar/first-responder wiring; policy and views are package-tested.
extension CanvasWindowController: ViewerChromeHost {
    func applyChrome(toolsVisible: Bool, trafficLightsVisible: Bool) {
        chromeOverlay.setToolBackgroundOpacity(session.displayPreferences.toolBackgroundOpacity)
        chromeOverlay.setToolsVisible(toolsVisible)
        relinkRecogniseTextNotice()
        if let window {
            ChromeTitlebarPolicy.apply(to: window,
                visible: ChromeTitlebarPolicy.trafficLightsVisible(
                    isGridVisible: !gridView.isHidden, viewerVisible: trafficLightsVisible),
                fullScreen: window.styleMask.contains(.fullScreen))
        }
    }
    func focusChromeTool(reverse: Bool, entering: Bool) -> Bool {
        ViewerStateFocus.move(reverse: reverse, entering: entering, state: stateHost, chrome: chromeOverlay)
    }
    /// A viewer preview opened from the folder grid can show that grid's sidebar (#444).
    var viewerSidebarAvailable: Bool { gridFolderRoot != nil }
    func performChromeIntent(_ intent: ViewerChromeIntent) {
        // The Session flipped the viewer's own sidebar state; the grid's preference is untouched (owner decision
        // 2026-11-04), so the presentation re-reads the Session when it lays the viewer out.
        guard intent == .toggleSidebar else { return }
        layoutInspector()
        chromeOverlay.refresh(session: session)
        relinkRecogniseTextNotice()
    }
}

// The package owns generation, identity, tier and lease decisions; these are native effects.
extension CanvasWindowController: ViewerImageHost {
    func beginImageOpening() {
        WindowImageTitle.apply(to: window, imageURL: nil)
        canvas.beginOpening()
        stateHost.refresh()
        refreshChromeForImage()
    }
    func installImage(_ image: DecodedImage, fileURL: URL) {
        guard waitingAccessPosition == nil else { return }
        canvas.install(image)
        WindowImageTitle.apply(to: window, imageURL: fileURL)
        stateHost.refresh()
        refreshChromeForImage()
        if standaloneRecheckAfterOpen {
            standaloneRecheckAfterOpen = false
            reconcileStandaloneImage()
        }
    }
    func imageLoadFailed(_ error: any Error) {
        canvas.showFailure()
        WindowImageTitle.apply(to: window, imageURL: nil)
        let cancelled = session.dismissCancelledImageFailure(error)
        stateHost.refresh()
        refreshChromeForImage()
        if standaloneRecheckAfterOpen {
            standaloneRecheckAfterOpen = false
            reconcileStandaloneImage()
        }
        if cancelled { return }
        if let root = presentationRootID, let context = presentationReadContext, let monitor = accessMonitor {
            let operation = accessIntent.current, file = session.imageLoader.fileURL
            Task { @MainActor [weak self] in
                await monitor.reportReadFailure(root, from: context.stamp, error: error, file: file)
                guard operation.isCurrent, let self else { return }
                if error is FileAccessError { self.showAccessError(error) }
            }
            return
        }
        if let accessError = error as? FileAccessError,
           case .needsFileReconnection(let original) = accessError {
            // A File Grant read can fail this way while its file is being moved to the Trash (#785). With the
            // displayed path gone, the guarded read probe tells Trash (clear) from lost access (reconnect).
            if standaloneGrantURL == original, let fileURL, !FileManager.default.fileExists(atPath: fileURL.path) {
                filesystemLogger.notice("File grant read failure deferred to the read probe outcome=deferred")
                // Start the probe before the optional seam: `seam?(probe())` would skip the probe when the seam is nil.
                let probe = reportFileGrantReadFailure(original, reopenWhenReadable: true)
                fileGrantReadFailureDeferred?(probe)
                return
            }
            requestFileReconnection(original, reason: String(describing: accessError))
            return
        }
        if let original = standaloneGrantURL, let fileURL,
           !FileManager.default.fileExists(atPath: fileURL.path) {
            // A missing display path does not distinguish Trash from lost access. Resolve
            // the grant through the guarded read probe before deciding to reconnect.
            if let accessError = error as? FileAccessError, case .fileDeleted = accessError {
                clearFolderImageForNoMatches()
            } else {
                reportFileGrantReadFailure(original)
            }
            return
        }
        if let original = standaloneGrantURL {
            reportFileGrantReadFailure(original)
            return
        }
        if error is FileAccessError { showAccessError(error) }
    }
}

// Untested native recovery forwarding; the Application owns decision/host routing.
extension CanvasWindowController: AccessRecoveryHost {
    func browseRecoveredFolder(_ url: URL, rootID: AccessRootID) { openFolder(url, rootID: rootID) }
    func showAccessRecoveryError(_ error: any Error) { showAccessError(error) }
    func requestFolderReconnection(rootID: AccessRootID, lastKnownFolder: URL, displayName: String) {
        guard window?.attachedSheet == nil else { return }
        leaveWaitingAccess()
        presentationRootID = rootID
        gridFolderRoot = rootID
        gridFolderURL = lastKnownFolder
        var position = WaitingAccessPosition(rootID: rootID, folderURL: lastKnownFolder,
            currentItemID: nil, currentImageURL: nil, wasViewing: false,
            conditions: session.folderConditions, recursive: session.folderRecursiveEnabled,
            searchTerm: "", scrollOffset: .zero,
            counter: accessMonitor?.state.snapshot(for: rootID)?.counter ?? 0)
        position.automaticRecovery = false
        handleAccessLoss(rootID, counter: position.counter, initialPosition: position)
        let operation = accessIntent.current
        Task { @MainActor [weak self, accessServices] in
            guard let services = try? await accessServices.value, operation.isCurrent,
                  let self, self.waitingAccessPosition?.rootID == rootID else { return }
            self.bindAccessMonitor(services.monitor)
            await services.monitor.register(rootID)
            guard operation.isCurrent, self.waitingAccessPosition?.rootID == rootID else { return }
            // A vanished descendant only changes this window. A real scoped
            // root read must fail before other windows lose the Access Root.
            await services.monitor.reportReadFailure(rootID, from: services.monitor.state.stamp(for: rootID))
        }
    }
}

/// Untested os adapter. Lifecycle balancing is covered at the Application tracing port.
@MainActor private final class NativeFirstPreviewTrace: FirstPreviewTracing {
    private let log = OSLog(subsystem: "io.github.anzchy.mado", category: "render")
    private let logger = Logger(subsystem: "io.github.anzchy.mado", category: "render")
    private var ids: [UUID: OSSignpostID] = [:]
    func begin(_ id: UUID, fileURL: URL) {
        let signpost = OSSignpostID(log: log)
        ids[id] = signpost
        os_signpost(.begin, log: log, name: "FirstPreview", signpostID: signpost,
                    "file=%{private}s", fileURL.lastPathComponent)
    }
    func end(_ id: UUID, outcome: FirstPreviewOutcome) {
        guard let signpost = ids.removeValue(forKey: id) else { return }
        os_signpost(.end, log: log, name: "FirstPreview", signpostID: signpost,
                    "outcome=%{public}s", outcome.rawValue)
        logger.notice("FirstPreview outcome=\(outcome.rawValue, privacy: .public) open=\(id.uuidString, privacy: .private)")
    }
}

// Native input effects; classification and admission belong to the Session.
extension CanvasWindowController: ViewerInputHost {
    /// #694: `annotate` is a Capture from the thumbnail's 标注; it enters Annotate Mode once it shows.
    func openInput(_ urls: [URL], annotate: URL? = nil) {
        // #1065: the image already shown, with unsaved edits, is not opened again (that would drop them).
        if annotate == nil, urls.count == 1, editState.session?.snapshot.isDirty == true,
           urls[0].standardizedFileURL == session.imageLoader.fileURL?.standardizedFileURL { return }
        guard editAllowsImageChange(retry: { [weak self] in self?.openInput(urls, annotate: annotate) }) else { return }
        if let annotate { requestAnnotateOnShow(annotate) }
        session.supersedePendingInput() // #1239: an input is the user's newest choice; a late menu Quick Look yields.
        let operation = inputIntent.begin()
        Task { [weak self] in
            guard let self else { return }
            do {
                let services = try await operation.wait { try await accessServices.value }
                // A single folder, plain or through a symlink, is classified by its directory
                // metadata and takes the folder panel like any folder (owner, 2026-11-07).
                var input = urls
                if urls.count == 1, let folder = try await operation.wait({ await services.files.deliveredFolder(urls[0]) }) {
                    input = [folder]
                }
                let scale = window?.backingScaleFactor ?? 1
                let maximum = max(1, Int(ceil(max(canvas.bounds.width, canvas.bounds.height) * scale)))
                let hold = inputProbeHold
                let admission = ViewerInputAdmission(access: services.files, pipeline: pipeline,
                    maximumPixelSize: maximum, rootCovering: { url in
                        await hold?(url)
                        return await services.files.rootCovering(url)
                    })
                await session.openInput(input, operation: operation, admission: admission, host: self)
                if operation.isCurrent { annotateOnShowInputEnded() }
            } catch { if operation.isCurrent { showAccessError(error); annotateOnShowInputEnded() } }
            inputOpenFinished?(urls)
        }
    }
    private func endInput() { inputIntent.invalidate(); session.endFilePreviewSet() }
    func openInputImage(_ url: URL, accessRequest: AccessRequest?) {
        // #1222 fix1b: a save HUD held back for the request the leave let go on claims this load only if it is that
        // request's own open.
        annotateInputImageOpens { open(url, accessRequest: accessRequest) }
    }
    func showInputNotice(_ notice: ViewerInputNotice) { showInputMessage(notice) }
    func promptForInputFolder(_ folder: URL) { promptForFolder(folder, currentImage: nil, direction: .next) }
}

// Untested native scan effects; snapshot navigation policy is covered in MadoApplication.
extension CanvasWindowController: FolderScanHost {
    private func folderScanner(_ services: AccessServices) -> FolderScanCoordinator {
        if let scan = session.folderScan {
            configureReadFailureReporting(scan, monitor: services.monitor)
            return scan
        }
        let scan = FolderScanCoordinator(access: services.files, scanner: folderScanningOverride ?? services.browser,
            trace: NativeFolderScanTrace(), metadataReader: ImageFolderMetadataReader(), watcher: services.watch)
        scan.host = self
        configureReadFailureReporting(scan, monitor: services.monitor)
        session.folderScan = scan
        observeGridSnapshot(scan)
        return scan
    }
    private func configureReadFailureReporting(_ scan: FolderScanCoordinator, monitor: AccessMonitor) {
        // #238: one root check per failed read, before the coordinator publishes it. A lost root is page 26
        // (the monitor's loss reaches handleAccessLoss); anything else is 「读取失败」.
        scan.rootLossCheck = { [weak self] rootID, error in
            guard let self, self.presentationRootID == rootID,
                  let context = self.scanReadContext, context.permit.isCurrent else { return false }
            await monitor.reportReadFailure(rootID, from: context.stamp, error: error)
            if case .lost? = monitor.state.snapshot(for: rootID)?.availability { return true }
            return false
        }
        scan.onReadFailure = { [weak self] rootID, _ in
            guard let self, self.presentationRootID == rootID,
                  let context = self.scanReadContext, context.permit.isCurrent else { return }
            Task { await monitor.reportReadFailure(rootID, from: context.stamp) }
        }
    }
    private func observeGridSnapshot(_ scan: FolderScanCoordinator) {
        withObservationTracking {
            gridView.setMetadataSortState(scan.metadataSortState)
            chromeOverlay.setMetadataSortState(scan.metadataSortState)
            if let snapshot = scan.snapshot { applyObservedGridSnapshot(snapshot) }
            updateEmptyFolderState()
            // Sort/filter and metadata projection can change position without changing source version or image.
            chromeOverlay.refresh(session: session)
            if let source = scan.sourceSnapshot, source.isComplete,
               viewedRefreshVersion != source.version {
                viewedRefreshVersion = source.version
                if session.mode == .viewing, session.filePreviewSet == nil,
                   let current = session.previewSet?.currentItemID ?? scan.currentItemID,
                   let entry = source.navigationEntries.first(where: { $0.itemID == current }) {
                    let revision = session.imageLoader.presented?.key.revision ?? session.imageLoader.preparedKey?.revision
                    let changed = revision.map { currentRevision in
                        entry.resourceIdentifier.map { $0 != currentRevision.resourceIdentifier } == true ||
                        entry.fileSize.map { Int($0) != currentRevision.byteCount } == true ||
                        entry.modificationDate.map { $0 != currentRevision.modificationDate } == true
                    } ?? (session.imageLoader.phase == .failed)
                    if session.imageLoader.fileURL?.standardizedFileURL != entry.url.standardizedFileURL ||
                       changed {
                        open(entry.url, accessRequest: .root(source.version.rootID, file: entry.url), fromFolderScan: true)
                        chromeOverlay.refresh(session: session)
                    }
                }
            }
        } onChange: { [weak self, weak scan] in
            Task { @MainActor [weak self, weak scan] in
                guard let self, let scan, self.session.folderScan === scan else { return }
                self.observeGridSnapshot(scan)
            }
        }
    }
    func applyObservedGridSnapshot(_ snapshot: FolderSnapshot) {
        guard waitingAccessPosition == nil, scanReadContext?.permit.isCurrent != false else { return }
        // A queued callback from the previous folder must not complete a new entry while it awaits admission:
        // doing so discards Cancel Reading's restore point before the new scanner even starts (#506).
        if folderEntryRestore != nil, snapshot.version.folder.resolvingSymlinksInPath().standardizedFileURL != gridFolderURL?.resolvingSymlinksInPath().standardizedFileURL { return }
        // Cancellation restores an older source. Deliveries from the abandoned generation cannot repaint it.
        if let scan = session.folderScan, scan.snapshot != snapshot { return }
        let previous = gridProjection.snapshot
        let movedFolder = previous?.version.rootID == snapshot.version.rootID &&
            previous?.version.folder != snapshot.version.folder
        let previousSelection = gridProjection.selectedItemID
        let previousAnchor = gridProjection.scrollAnchor
        // A restored source equals the projection already shown; repainting it would cover a restored viewer.
        if gridFolderRoot == snapshot.version.rootID,
           snapshot != gridProjection.snapshot, gridProjection.apply(snapshot), snapshot.isComplete {
            if movedFolder {
                if let previousSelection { gridProjection.select(previousSelection) }
                gridProjection.setScrollAnchor(previousAnchor)
            }
            if gridFolderURL != snapshot.version.folder {
                // The first scan canonicalizes its folder identity. Keep the name
                // the user selected when that spelling still names this directory.
                let presentationFolder = gridFolderURL.flatMap { selected in
                    selected.resolvingSymlinksInPath().standardizedFileURL.pathComponents ==
                        snapshot.version.folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents ? selected : nil
                } ?? snapshot.version.folder
                gridFolderURL = snapshot.version.folder
                followRecoveryPosition(to: snapshot.version.folder, rootID: snapshot.version.rootID)
                loadSidebarTree(snapshot.version.folder, rootID: snapshot.version.rootID, count: nil)
                if session.mode == .browsing, let window {
                    GridWindowIdentity.showFolder(presentationFolder, in: window, realFolder: snapshot.version.folder)
                }
            }
            else if previous?.version != snapshot.version {
                loadSidebarTree(snapshot.version.folder, rootID: snapshot.version.rootID, count: nil)
            }
            let anchor = gridView.firstVisibleItemID() ?? gridProjection.scrollAnchor
            gridProjection.setScrollAnchor(anchor)
            // A watched refresh only reconciles: an open Preview Set shrinks in place and the grid stays as shown.
            let entering = folderEntryRestore != nil
            let offset = gridView.contentOffset
            if entering {
                completeGridDisplay(snapshot, currentItemID: pendingGridCurrentItemID, offset: nil)
                folderEntryRestore = nil
                session.completeFolderEntry()
            } else if !gridView.isHidden {
                // Re-filter synchronously without moving keyboard focus out of the search field.
                GridWatchedSearchRefresh.apply(snapshot, session: session, search: gridSearch,
                    scheduler: searchProjection, grid: gridView, shell: gridShell, gridVisible: true,
                    onReconciled: { [weak self] in self?.syncInspectorAfterGridReconciliation() })
                gridView.restoreContentOffset(offset)
            } else {
                GridWatchedSearchRefresh.apply(snapshot, session: session, search: gridSearch,
                    scheduler: searchProjection, grid: gridView, shell: gridShell, gridVisible: false,
                    onReconciled: { [weak self] in self?.syncInspectorAfterGridReconciliation() })
            }
        }
    }
    func openFolderImage(_ url: URL, rootID: AccessRootID) {
        guard waitingAccessPosition == nil, scanReadContext?.permit.isCurrent != false else { return }
        if gridFolderRoot == rootID && session.mode == .browsing { return }
        if !session.allowsFolderScanPresentation { return }
        // A scan-owned move must not revoke the authority that admits its later batches.
        open(url, accessRequest: .root(rootID, file: url), fromFolderScan: true)
    }
    func clearFolderImageForNoMatches() {
        if session.folderScan != nil && !session.allowsFolderScanPresentation { return }
        retryIntent = nil
        retryFromFolderScan = false
        fileURL = nil
        session.closeImage()
        syncInspector()
        canvas.showFailure()
        WindowImageTitle.apply(to: window, imageURL: nil)
    }
    func rememberFolder(_ folder: URL, rootID: AccessRootID) async throws {
        let operation = accessIntent.current
        let authority = FolderScanPresentationAuthority(access: operation, input: inputIntent.current, originatingTask: navigationTask)
        let services = try await operation.wait { try await accessServices.value }
        guard authority.isCurrent else { throw CancellationError() }
        try await operation.wait {
            let root = await services.files.rootURL(rootID)
            guard authority.isCurrent else { throw CancellationError() }
            // Completed snapshots already canonicalized the directory under the
            // coordinator's existing lease; remembering must not acquire another.
            let remembered: URL
            if let source = session.folderScan?.sourceSnapshot, source.isComplete, source.version.rootID == rootID {
                remembered = source.version.folder
            } else { remembered = folder }
            try await services.recent.add(RecentFolder(rootID: rootID, url: remembered, displayName: remembered.lastPathComponent, recordedRoot: root))
        }
        guard authority.isCurrent else { throw CancellationError() }
        refreshRecents()
    }
    /// Page 22 (ADR-014) replaces the empty-folder alert once a complete scan finds no images.
    private func updateEmptyFolderState() {
        gridShell.setEmptyFolderState(session.isEmptyFolder, recents: latestRecents, now: Date())
        loadViewerEmptyFolderChildren()
    }
    /// Owner decision C (#137): a viewer folder session never loaded the sidebar tree, so page 22 on the viewer
    /// lists the empty folder's children itself.
    private func loadViewerEmptyFolderChildren() {
        guard session.isEmptyFolder, gridFolderRoot == nil,
              let version = session.folderScan?.sourceSnapshot?.version else { viewerEmptyFolderChildren = nil; return }
        guard viewerEmptyFolderChildren != version.folder else { return }
        viewerEmptyFolderChildren = version.folder
        Task { [weak self, accessServices] in
            guard let services = try? await accessServices.value, let self else { return }
            let browser = self.sidebarBrowserOverride ?? SidebarFolderBrowser(
                access: services.files, enumerator: SystemSidebarFolderEnumerator())
            guard let children = try? await browser.children(in: version.folder, rootID: version.rootID),
                  self.gridFolderRoot == nil, self.viewerEmptyFolderChildren == version.folder else { return }
            self.gridShell.showFolderTree(current: GridSidebarFolder(url: version.folder), parent: nil,
                                          children: children.map { GridSidebarFolder(url: $0) })
        }
    }
    func folderScanDidComplete(count: Int) {
        // A previous scan can finish while a new entry is awaiting admission. Its terminal
        // callback does not own the incoming folder's already-visible Reading State.
        if !awaitingFolderReadStart { setReadingFolderOwner(nil) }
        chromeOverlay.refresh(session: session)
        // A completed read leaves nothing of 「读取失败」's footer behind (#238).
        gridShell.setReadFailedStatus(false)
    }
    func folderScanDidStart() {
        if session.folderScan?.isReadingFolder == true, waitingAccessPosition == nil,
           let folder = readingFolderOwner ?? gridFolderURL ?? session.folderScan?.sourceSnapshot?.version.folder {
            // Entry retains its accepted folder; a same-folder rescan or Retry rebinds it.
            setReadingFolderOwner(folder)
        }
        standaloneReadProbe?.cancel(); standaloneReadProbe = nil
        standaloneReadInput = nil
        standaloneWake = nil
        standaloneWatch?.cancel(); standaloneWatch = nil
        standaloneWatchTask?.cancel(); standaloneWatchTask = nil
        standaloneReconcileTask?.cancel(); standaloneGrantURL = nil
        standaloneReconcilePending = false
        standaloneRecheckAfterOpen = false
        chromeOverlay.refresh(session: session)
        // An Include Subfolders rescan from the grid; the Session already recorded what Cancel Reading returns to.
        guard presentation.showReadingOverGrid(session.folderScan?.isReadingFolder == true) else {
            // Retry from the failed-read page reads again on the shell's reading surface; page 26 is not a read.
            if waitingAccessPosition == nil { presentation.resumeReadingFooter(session.folderScan?.isReadingFolder == true) }
            // Retry from 「读取失败」: the Reading State takes the focus 「重试」 held.
            if waitingAccessPosition == nil, session.folderScan?.isReadingFolder == true, gridShell.isGridSurface, gridView.isHidden {
                showReadingState()
            }
            return
        }
        // #1239: a scan starting is no choice, also for the user's entry (whose restore point the folder's own snapshot
        // may have cleared before the scan began): recording it again keeps an open the user chose meanwhile. The
        // entry retired older work when it was chosen (`openFolder`).
        if folderEntryRestore == nil { session.presentAutomatically { folderEntryRestore = makeFolderEntryRestore() } }
        showReadingState()
    }
    func folderScanDidEnd() {
        // Replacing the previous coordinator generation also sends an end callback before
        // the incoming read starts. Preserve that pending owner until start or cancellation.
        if !awaitingFolderReadStart { setReadingFolderOwner(nil) }
        chromeOverlay.refresh(session: session)
        // A failed read ends on 「读取失败」, not the grid; its root was already checked (#238).
        if session.folderScan?.failure != nil { showReadFailedState() }
        guard let scan = session.folderScan, scan.failure != nil, scan.sourceSnapshot?.isComplete == true,
              let source = scan.sourceSnapshot else { return }
        let folder = gridFolderURL ?? source.version.folder
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        requestFolderReconnection(rootID: source.version.rootID, lastKnownFolder: folder,
                                  displayName: folder.lastPathComponent)
    }

    /// Untested native os adapter; structured lifecycle is covered at the Application trace port.
    @MainActor private final class NativeFolderScanTrace: FolderScanTracing {
        private let log = OSLog(subsystem: "io.github.anzchy.mado", category: "filesystem")
        private let logger = Logger(subsystem: "io.github.anzchy.mado", category: "filesystem")
        private var ids: [UInt64: OSSignpostID] = [:]
        func begin(generation: UInt64, folderURL: URL) {
            let id = OSSignpostID(log: log)
            ids[generation] = id
            os_signpost(.begin, log: log, name: "FolderScan", signpostID: id,
                "generation=%{public}llu folder=%{private}s", generation, folderURL.path)
            logger.notice("FolderScan begin generation=\(generation, privacy: .public) folder=\(folderURL.path, privacy: .private)")
        }
        func firstBatch(count: Int, generation: UInt64) {
            os_signpost(.event, log: log, name: "scan_first_batch", "count=%{public}ld generation=%{public}llu", count, generation)
            logger.notice("scan_first_batch count=\(count, privacy: .public) generation=\(generation, privacy: .public)")
        }
        func complete(count: Int, generation: UInt64) {
            os_signpost(.event, log: log, name: "scan_complete", "count=%{public}ld generation=%{public}llu", count, generation)
            logger.notice("scan_complete count=\(count, privacy: .public) generation=\(generation, privacy: .public)")
        }
        func failure(_ error: any Error, generation: UInt64) {
            logger.error("FolderScan failure generation=\(generation, privacy: .public) error=\(String(describing: error), privacy: .private)")
        }
        func end(outcome: FolderScanOutcome, generation: UInt64) {
            guard let id = ids.removeValue(forKey: generation) else { return }
            os_signpost(.end, log: log, name: "FolderScan", signpostID: id,
                "outcome=%{public}s generation=%{public}llu", outcome.rawValue, generation)
            logger.notice("FolderScan outcome=\(outcome.rawValue, privacy: .public) generation=\(generation, privacy: .public)")
        }
    }
}

/// #444: the viewer pod menus pop up above their tool, so they never cover the bottom pods (page 14 opens upward).
/// Untested native effect; the package tests the menus through a recording presenter.
@MainActor final class PopUpChromeMenuPresenter: ChromeMenuPresenting {
    func present(_ menu: NSMenu, from view: NSView) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + menu.size.height + 6), in: view)
    }
}

// #687 fix r5 (F6): the OCR panel's Tab reaches the Inspector the way the viewer's own ring does.
extension CanvasWindowController {
    var recogniseTextInspectorFocused: Bool { isInspectorFocused }
    /// #687 fix r5b (F10): the shown Inspector column in content coordinates, which the OCR notice and panel keep
    /// left of; nil when it is hidden or the grid is up.
    var recogniseTextInspectorColumn: NSRect? {
        guard gridView.isHidden, inspectorVisible, let inspectorHost, !inspectorHost.isHidden else { return nil }
        return inspectorHost.frame
    }
    func focusInspectorFromRecogniseText() -> Bool {
        guard gridView.isHidden, inspectorVisible else { return false }
        focusInspectorCloseButton()
        return true
    }
}
