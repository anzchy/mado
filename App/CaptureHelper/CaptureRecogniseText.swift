import AppKit
import MadoApplication
import MadoInfrastructure

// #687 slice C: 截图并识别文字 in the Capture helper. The region's image stays in memory, #687b's notice and panel show
// at the captured display's bottom-right corner (page 38 `capture-thumbnail.html`: `.corner` / `.panel` right 20,
// bottom 20), and no thumbnail or file is made.

/// The helper's host window for the notice and panel. Never main, and key only while the editable panel shows, so
/// the frontmost app keeps its focus while the notice is up.
final class CaptureRecogniseTextPanel: NSPanel {
    /// The editable panel is showing; read each time AppKit asks, so a replaced or closed panel gives up key at once.
    var showsEditablePanel: () -> Bool = { false }
    override var canBecomeKey: Bool { showsEditablePanel() }
    override var canBecomeMain: Bool { false }
    /// The notice opens on click only. AppKit hands a window's first key view the focus when it comes on screen; a
    /// focused notice holds off its own 5 s dismissal, which here would never run. Issue 839: a mouse-down is the
    /// exception. `sendEvent` first makes the clicked view first responder and drops the click when that is refused,
    /// so the notice must accept focus for its own click, which then opens the panel.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if responder is RecogniseTextNoticeView, !deliveringMouseDown { return false }
        return super.makeFirstResponder(responder)
    }
    private var deliveringMouseDown = false
    /// A nested left mouse-down (a tracking loop calling `sendEvent`) restores the outer delivery's state on return.
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown else { super.sendEvent(event); return }
        let outer = deliveringMouseDown
        deliveringMouseDown = true
        defer { deliveringMouseDown = outer }
        super.sendEvent(event)
    }

    /// The Edit command a key equivalent stands for: the helper is an accessory app with no Edit menu, so the panel
    /// maps them itself (#687c fix r1 M1). A key that types no ASCII letter (Russian, Greek, Hebrew) counts by its
    /// position, as a localized Edit menu does (fix r2 N1).
    static func editAction(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let typed = event.charactersIgnoringModifiers?.lowercased()
        let key = typed.flatMap { $0.allSatisfy(\.isASCII) ? $0 : nil } ?? latinKey(event)
        let action: String? = switch (key, modifiers) {
        case ("a", [.command]): "selectAll:"
        case ("c", [.command]): "copy:"
        case ("x", [.command]): "cut:"
        case ("v", [.command]): "paste:"
        case ("z", [.command]): "undo:"
        case ("z", [.command, .shift]): "redo:"
        default: nil
        }
        return action.map(NSSelectorFromString)
    }

    /// The ANSI letter at the key's position, for the five Edit keys only.
    private static func latinKey(_ event: NSEvent) -> String? {
        switch event.keyCode {
        case 0: "a"
        case 8: "c"
        case 7: "x"
        case 9: "v"
        case 6: "z"
        default: nil
        }
    }

    /// Sends the Edit action up the responder chain from the first responder, as an Edit menu item would: only to a
    /// responder that implements it and validates it now, so ⌘Z with nothing to undo is not consumed.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let action = Self.editAction(for: event) else { return super.performKeyEquivalent(with: event) }
        var responder = firstResponder
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        guard let target = responder else { return super.performKeyEquivalent(with: event) }
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        if let validating = target as? any NSUserInterfaceValidations, !validating.validateUserInterfaceItem(item) {
            return super.performKeyEquivalent(with: event)
        }
        return target.tryToPerform(action, with: item)
    }
}

enum CaptureRecogniseTextLayout {
    /// The window around a surface: the overlay keeps it 20 pt from the window's trailing and bottom edges, so the
    /// window's own trailing and bottom edges are the visible frame's.
    static func windowFrame(surface: NSSize, visibleFrame: NSRect) -> NSRect {
        NSRect(x: visibleFrame.maxX - surface.width - 40, y: visibleFrame.minY,
               width: surface.width + 40, height: surface.height + 40)
    }
}

/// The notice's wording; the viewer's strings (#687b), injectable so pinned tests can use the zh-Hans catalogue.
struct CaptureRecogniseTextStrings {
    var copied: (Int) -> String
    var noText: String
    var failed: String
    var clipboardMayHaveChanged: String
    var engine: (TextRecognitionEngine) -> String
    var reason: (CloudFallbackReason?) -> String? = RecogniseTextEngineLabel.reason
    var notCopied: (Int) -> String = { String(localized: "Recognised \(Int64($0)) characters · Not copied") }
    var working: String = String(localized: "Recognising text…")
    var cancel: String = String(localized: "Cancel")

    static var localized: CaptureRecogniseTextStrings {
        CaptureRecogniseTextStrings(
            copied: { String(localized: "Copied \(Int64($0)) characters") },
            noText: String(localized: "No text found"),
            failed: String(localized: "Unable to recognise text"),
            clipboardMayHaveChanged: String(localized: "Couldn't copy the text · The clipboard may have changed"),
            engine: RecogniseTextEngineLabel.engineName)
    }
}

/// At most one recognition at a time: a new `present` replaces the run, its notice and its panel.
@MainActor final class CaptureRecogniseTextPresenter {
    typealias Recognise = @Sendable (Data) async throws -> TextRecognitionResult
    /// On-device Vision only: the helper cannot read Mado's Cloud settings or keychain (Capture-side Cloud is #689).
    static let onDevice: Recognise = { data in
        try await TextRecognitionService(onDevice: OnDeviceTextRecognitionProvider.recoveringInFreshProcess()).recognise(data, intent: .explicit)
    }

    let panel: CaptureRecogniseTextPanel
    let overlay: RecogniseTextOverlay
    /// Created in `init`, so a Capture's exclusion list holds it before the first recognition.
    var windows: [NSWindow] { [panel] }

    private let recognise: Recognise
    /// Configured by the helper for Capture Bar runs; fixtures keep the injected on-device recogniser.
    var cloudRecognise: (@Sendable (Data, TimeInterval) async throws -> TextRecognitionResult)?
    var cloudRecogniseWithProgress: (@Sendable (Data, TimeInterval, @escaping @Sendable (Bool) async -> Void)
        async throws -> TextRecognitionResult)?
    var continuousTime: () -> TimeInterval = CaptureContinuousClock.seconds
    private let pasteboard: any TextPasteboardWriting
    var clipboardChangeCount: Int { pasteboard.changeCount }
    private let strings: CaptureRecogniseTextStrings
    private let scheduleConfirmationReset: (@escaping @MainActor () -> Void) -> Void
    private let scheduleWorking: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private let announce: (String) -> Void
    private var model: RecogniseTextModel?
    private var run = UUID()
    /// Bumped by `dismiss()`; a `recognise` whose ticket holds an older value is stale.
    private var generation: UInt64 = 0
    private var announcedRun: UUID?
    private var visibleFrame: NSRect = .zero
    /// #879: the panel's 按表格重新识别 hands the run's original image and its display's visible frame to the helper's
    /// table request; nil offers no such button.
    var recogniseTable: ((Data, NSRect) -> Void)?
    /// The image of the run on screen, kept only while its result can still open the panel.
    private(set) var tableImage: Data?
    private var workingView: CaptureWorkingNoticeView?
    private var pendingState: CaptureTextRunState?

    init(recognise: @escaping Recognise = CaptureRecogniseTextPresenter.onDevice,
         pasteboard: any TextPasteboardWriting = NativeTextPasteboard(.general),
         strings: CaptureRecogniseTextStrings = .localized,
         scheduleDismiss: ((TimeInterval, @escaping @MainActor () -> Void) -> Void)? = nil,
         scheduleWorking: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, action in
             Task { @MainActor in try? await Task.sleep(for: .seconds(delay)); action() }
         },
         scheduleConfirmationReset: ((@escaping @MainActor () -> Void) -> Void)? = nil,
         announce: ((String) -> Void)? = nil) {
        self.recognise = recognise
        self.pasteboard = pasteboard
        self.strings = strings
        self.scheduleConfirmationReset = scheduleConfirmationReset ?? Self.resetAfterTwoSeconds
        self.scheduleWorking = scheduleWorking
        self.announce = announce ?? { message in
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        panel = CaptureRecogniseTextPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                                          backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        // The Capture Thumbnail's behaviour (CaptureThumbnailController).
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        if #available(macOS 26, *) { panel.collectionBehavior.insert(.canJoinAllApplications) }
        overlay = scheduleDismiss.map { RecogniseTextOverlay(frame: .zero, scheduleDismiss: $0) } ?? RecogniseTextOverlay(frame: .zero)
        panel.contentView = overlay
        overlay.onDismiss = { [weak self] in self?.model?.dismissNotice() }
        panel.showsEditablePanel = { [weak overlay] in overlay?.panelView != nil }
    }

    private static func resetAfterTwoSeconds(_ action: @escaping @MainActor () -> Void) {
        Task { @MainActor in try? await Task.sleep(for: .seconds(2)); action() }
    }

    /// Recognises `png` and copies its text; the notice goes to `visibleFrame`'s bottom-right corner.
    @discardableResult func present(png: Data, visibleFrame: NSRect, useCloud: Bool = true,
                                    selectedAt: TimeInterval? = nil, clipboardCount: Int? = nil,
                                    initialState: CaptureTextRunState? = nil) -> Task<Void, Never> {
        let selectedAt = selectedAt ?? continuousTime()
        run = UUID()
        let thisRun = run
        model?.close()
        hide()
        pendingState = nil
        self.visibleFrame = visibleFrame
        tableImage = recogniseTable == nil ? nil : png
        let progress: @Sendable (Bool) async -> Void = { [weak self] asking in
            await MainActor.run {
                guard let self, self.run == thisRun else { return }
                self.model?.setAsking(asking)
            }
        }
        let selectedRecognise: Recognise = if useCloud, let cloudRecogniseWithProgress {
            { png in try await cloudRecogniseWithProgress(png, selectedAt, progress) }
        } else if useCloud, let cloudRecognise {
            { png in try await cloudRecognise(png, selectedAt) }
        } else { recognise }
        let model = RecogniseTextModel(recognise: selectedRecognise, pasteboard: pasteboard,
            isCurrent: { [weak self] identity in self?.run == identity },
            onChange: { [weak self] in self?.render(thisRun) },
            captureSelectedAt: selectedAt, captureInitialState: initialState,
            captureClipboardCount: clipboardCount ?? pasteboard.changeCount,
            continuousTime: continuousTime, scheduleWorking: scheduleWorking,
            scheduleConfirmationReset: scheduleConfirmationReset)
        self.model = model
        return model.start(png, identity: thisRun)
    }

    /// One 截图并识别文字 operation, taken when its selection completes.
    struct Ticket: Equatable {
        fileprivate let generation: UInt64
        fileprivate let selectedAt: TimeInterval
        fileprivate let clipboardCount: Int
    }

    /// A ticket for the operation whose selection just completed; take it before any `Task` starts.
    func ticket(visibleFrame: NSRect? = nil, clipboardCount: Int? = nil) -> Ticket {
        let selectedAt = continuousTime()
        let count = clipboardCount ?? pasteboard.changeCount
        let ticket = Ticket(generation: generation, selectedAt: selectedAt, clipboardCount: count)
        pendingState = CaptureTextRunState(selectedAt: selectedAt, clipboardChangeCount: count)
        if let visibleFrame {
            self.visibleFrame = visibleFrame
            scheduleWorking(0.5) { [weak self] in
                guard let self, self.generation == ticket.generation else { return }
                self.pendingState?.elapsed(at: self.continuousTime())
                if self.pendingState?.showsWorking == true { self.showWorking() }
            }
        }
        return ticket
    }

    /// 截图并识别文字's read, then `present`, unless a Capture, another selection or quitting called `dismiss()` after
    /// `ticket` was taken: before the read starts (#687c fix r2 F1b), the read never runs; while it runs (fix r1 F1),
    /// its result is dropped (nothing shown, nothing copied), and so is its failure.
    /// Returns the recognition task when it presented.
    func recognise(ticket: Ticket, read: @MainActor () async throws -> (png: Data, visibleFrame: NSRect),
                   willPresent: @MainActor () -> Void = {}, useCloud: Bool = true) async throws -> Task<Void, Never>? {
        guard ticket.generation == generation else { return nil }
        let png: Data, frame: NSRect
        do {
            (png, frame) = try await read()
        } catch {
            guard ticket.generation == generation else { return nil }
            pendingState = nil
            hide()
            throw error
        }
        guard ticket.generation == generation else { return nil }
        willPresent()
        let initialState = pendingState
        return present(png: png, visibleFrame: frame, useCloud: useCloud,
                       selectedAt: ticket.selectedAt, clipboardCount: ticket.clipboardCount,
                       initialState: initialState)
    }

    /// Ends the run (a late result never copies), makes any pending `recognise` read stale, and takes the notice or
    /// panel away.
    func dismiss() {
        generation &+= 1
        pendingState?.supersede()
        pendingState = nil
        run = UUID()
        tableImage = nil
        model?.close()
        model = nil
        hide()
    }

    private func render(_ thisRun: UUID) {
        guard thisRun == run, let model else { return }
        if model.isWorking {
            showWorking()
            return
        }
        workingView?.removeFromSuperview()
        workingView = nil
        if let text = model.panelText, let engine = model.engine {
            if overlay.panelView == nil {
                // #879: 按表格重新识别 sends this run's own image; the text and the clipboard stay as they are.
                let table: (() -> Void)? = tableImage == nil || recogniseTable == nil ? nil : { [weak self] in
                    guard let self, let png = self.tableImage else { return }
                    self.recogniseTable?(png, self.visibleFrame)
                }
                overlay.showPanel(text: text, engine: strings.engine(engine), reason: strings.reason(model.fallbackReason),
                    onEdit: { [weak self] in self?.model?.edit($0) },
                    onCopy: { [weak self] in
                        self?.model?.copyEditedText()
                        if let self, let editor = self.overlay.panelView?.textView { _ = self.panel.makeFirstResponder(editor) }
                    },
                    onClose: { [weak self] in self?.model?.closePanel() },
                    onRecogniseTable: table)
                // #1268 M2: the window fits the panel's measured height (a fallback reason adds a row), so the overlay
                // never has to shrink the editor to fit.
                if let view = overlay.panelView {
                    place(surface: NSSize(width: view.frame.width, height: view.verticalLayout(at: view.frame.width).height))
                }
                panel.makeKeyAndOrderFront(nil)
                if let editor = overlay.panelView?.textView { _ = panel.makeFirstResponder(editor) }
            }
            overlay.panelView?.showCopiedConfirmation(model.copiedConfirmation)
            return
        }
        guard let notice = model.notice else {
            // The result can no longer open the panel (closed, timed out): its image goes too (#879).
            if !model.isRunning { tableImage = nil }
            hide()
            return
        }
        switch notice {
        case .copied, .notCopied: break
        default: tableImage = nil
        }
        guard overlay.noticeView == nil else { return }
        switch notice {
        case .copied(let count, let engine):
            overlay.showNotice(message: strings.copied(count), engine: strings.engine(engine),
                               reason: strings.reason(model.fallbackReason), kind: .success,
                               onOpen: { [weak self] in self?.model?.openPanel() })
        case .notCopied(let count, let engine):
            overlay.showNotice(message: strings.notCopied(count), engine: strings.engine(engine),
                               reason: strings.reason(model.fallbackReason), kind: .success,
                               onOpen: { [weak self] in self?.model?.openPanel() })
        case .noText:
            overlay.showNotice(message: strings.noText, engine: nil, kind: .warning, onOpen: nil)
        case .failed:
            overlay.showNotice(message: strings.failed, engine: nil, kind: .warning, onOpen: nil)
        case .clipboardMayHaveChanged:
            overlay.showNotice(message: strings.clipboardMayHaveChanged, engine: nil, kind: .warning, onOpen: nil)
        }
        guard let view = overlay.noticeView else { return }
        // The helper panel is never key while the notice shows, so its first click must reach the notice.
        view.acceptsFirstClick = true
        place(surface: view.intrinsicContentSize)
        panel.orderFrontRegardless()
        if announcedRun != run, let label = view.accessibilityLabel() {
            announcedRun = run
            announce(label)
        }
    }

    /// Frames the window around `surface` at the corner, then lays the surface out 20 pt in.
    private func place(surface: NSSize) {
        panel.setFrame(CaptureRecogniseTextLayout.windowFrame(surface: surface, visibleFrame: visibleFrame), display: false)
        overlay.frame = NSRect(origin: .zero, size: panel.frame.size)
        overlay.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        for surface in [overlay.noticeView as NSView?, overlay.panelView].compactMap({ $0 }) {
            surface.needsLayout = true
            surface.layoutSubtreeIfNeeded()
        }
    }

    private func hide() {
        workingView?.removeFromSuperview()
        workingView = nil
        if overlay.noticeView != nil || overlay.panelView != nil { overlay.clear() }
        _ = panel.makeFirstResponder(nil)
        panel.orderOut(nil)
    }

    private func showWorking() {
        guard workingView == nil else { return }
        overlay.clear()
        let view = CaptureWorkingNoticeView(message: strings.working, cancel: strings.cancel) { [weak self] in
            guard let self else { return }
            self.tableImage = nil
            if let model = self.model { model.cancelCapture() }
            else {
                self.generation &+= 1
                self.pendingState?.cancel()
                self.pendingState = nil
                self.hide()
            }
        }
        workingView = view
        overlay.addSubview(view)
        place(surface: view.intrinsicContentSize)
        let size = view.intrinsicContentSize
        view.frame = NSRect(x: overlay.bounds.maxX - size.width - 20, y: 20,
                            width: size.width, height: size.height)
        panel.orderFrontRegardless()
    }
}

/// One 截图并识别文字 Capture: the session's image and the visible frame of the display a thumbnail would use.
enum CaptureRecogniseTextFlow {
    @MainActor static func capture(request: @MainActor () -> CaptureRequest, selectedDisplay: UInt32?,
                                   session: CaptureSession, screens: () -> [CaptureThumbnailPlacement.Screen])
        async throws -> (png: Data, visibleFrame: NSRect) {
        let resolved = request()
        let png = try await session.captureForRecognition(request: resolved)
        let displayID = CaptureThumbnailPlacement.displayID(for: resolved.target, selectedDisplay: selectedDisplay)
        return (png, CaptureThumbnailPlacement.visibleFrame(displayID: displayID, screens: screens()))
    }
}

/// What a selection overlay is for: a Capture, 截图并识别文字, or 截图并识别表格 (#878).
enum CaptureSelectionPurpose: Equatable { case capture, recogniseText, recogniseTable }

/// What the helper does for each global shortcut.
enum CaptureHelperCommand: Equatable {
    /// `requestTable`: 截图并识别表格 asks Mado to check setup before any selection (#878).
    case selectRegion(CaptureSelectionPurpose), selectWindow, captureFullScreen, toggleBar, requestTable

    static func command(for action: CaptureShortcutAction) -> CaptureHelperCommand {
        switch action {
        case .region: .selectRegion(.capture)
        case .window: .selectWindow
        case .fullScreen: .captureFullScreen
        case .recognizeText: .selectRegion(.recogniseText)
        case .toggleBar: .toggleBar
        case .recognizeTable: .requestTable
        }
    }
}

/// A finished selection: captured or recognised by its purpose; cancelled (no target) does nothing.
enum CaptureSelectionOutcome: Equatable {
    case capture, recognise, recogniseTable, none

    static func route(purpose: CaptureSelectionPurpose, target: CaptureRequest.Target?) -> CaptureSelectionOutcome {
        guard target != nil else { return .none }
        switch purpose {
        case .capture: return .capture
        case .recogniseText: return .recognise
        case .recogniseTable: return .recogniseTable
        }
    }
}
