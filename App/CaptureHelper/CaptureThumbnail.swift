import AppKit
import os
import MadoApplication
import MadoInfrastructure
import MadoMacUI

/// Page 38 `capture-thumbnail.html` variant A: .corner right/bottom 20, gap 6; .thumb 240 wide, border 3
/// `--color-panel`, radius 8; image area aspect-fit.
enum CaptureThumbnailLayout {
    static let margin: CGFloat = 20
    static let width: CGFloat = 240
    static let border: CGFloat = 3
    static let radius: CGFloat = 8
    static let gap: CGFloat = 6
    static let imageWidth = width - 2 * border
    /// A very tall Capture is drawn aspect-fit inside a square image area; a very wide one keeps a usable height.
    static let maxImageHeight = imageWidth
    static let minImageHeight: CGFloat = 24
    static let statusHeight: CGFloat = 21
    /// Room around the corner for the shadow.
    static let shadowInset: CGFloat = 16

    static func imageHeight(forPixelWidth width: Int, pixelHeight height: Int) -> CGFloat {
        guard width > 0, height > 0 else { return maxImageHeight }
        let fitted = (imageWidth * CGFloat(height) / CGFloat(width)).rounded()
        return min(maxImageHeight, max(minImageHeight, fitted))
    }

    /// The action overlay grid (design .overlay): 3 per row inside 6 pt padding, 40 pt rows, 4 pt row gap.
    static let actionColumns = 3
    static let actionPadding: CGFloat = 6
    static let actionRowGap: CGFloat = 4
    static let actionRowHeight: CGFloat = 40
    static let closeTopInset: CGFloat = 4
    static let closeSize: CGFloat = 20

    /// The image area's height: the fitted image height, raised so every action row fits whole inside the thumb.
    /// A wide, short Capture keeps its fitted size and is letterboxed in the taller area.
    static func areaHeight(imageHeight: CGFloat, actionCount: Int) -> CGFloat {
        let rows = (actionCount + actionColumns - 1) / actionColumns
        guard rows > 0 else { return imageHeight }
        let grid = CGFloat(rows) * actionRowHeight + CGFloat(rows - 1) * actionRowGap + 2 * actionPadding
        // Keep the top action row below the close control, including the 6 pt grid inset.
        let closeClearance = grid + closeTopInset + closeSize - border
        return max(imageHeight, closeClearance)
    }

    static func cornerFrame(visibleFrame: NSRect, imageHeight: CGFloat) -> NSRect {
        let height = imageHeight + 2 * border + gap + statusHeight
        return NSRect(x: visibleFrame.maxX - margin - width, y: visibleFrame.minY + margin, width: width, height: height)
    }
}

/// The thumbnail sits on the display that was captured. The display is fixed before the Capture starts; the
/// pointer is never read after it (#684 fix r1).
enum CaptureThumbnailPlacement {
    typealias Screen = (id: UInt32, frame: NSRect, visible: NSRect)

    /// The display a bar full-screen Capture takes: the one whose frame holds the pointer, menu bar and Dock strips
    /// included (the rule `ScreenCaptureKitScreen.captureCurrentDisplayPNG` uses), else the main display.
    static func displayID(containing pointer: NSPoint, screens: [Screen]) -> UInt32? {
        (screens.first { $0.frame.contains(pointer) } ?? screens.first)?.id
    }

    /// A region or full-screen Capture names its display; a window Capture uses the display whose selection
    /// overlay was clicked.
    static func displayID(for target: CaptureRequest.Target, selectedDisplay: UInt32?) -> UInt32? {
        switch target {
        case let .region(_, id, _, _): id
        case let .fullScreen(id): id
        case .window: selectedDisplay
        }
    }

    static func visibleFrame(displayID: UInt32?, screens: [Screen]) -> NSRect {
        (screens.first { $0.id == displayID } ?? screens.first)?.visible ?? .zero
    }

    @MainActor static func screens() -> [Screen] {
        NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                .map { (id: $0.uint32Value, frame: screen.frame, visible: screen.visibleFrame) }
        }
    }
}

/// One Capture from the helper and where its thumbnail goes. Without a request, the display under the pointer
/// when the Capture starts becomes an explicit full-screen request, so the image and the thumbnail share it.
enum CaptureThumbnailFlow {
    /// `request` is a region or window Capture's request, built when the read runs (nil: full screen).
    @MainActor static func capture(request: (@MainActor () -> CaptureRequest)?, selectedDisplay: UInt32?,
                                   session: CaptureSession,
                                   policy: CaptureOutputPolicy, clipboard: any CaptureClipboardPort,
                                   pointer: () -> NSPoint, screens: () -> [CaptureThumbnailPlacement.Screen],
                                   fullScreenRequest: (UInt32) -> CaptureRequest) async throws
        -> (state: CaptureThumbnailState, visibleFrame: NSRect) {
        let resolved: CaptureRequest
        let displayID: UInt32?
        if let request {
            resolved = request()
            displayID = CaptureThumbnailPlacement.displayID(for: resolved.target, selectedDisplay: selectedDisplay)
        } else {
            guard let id = CaptureThumbnailPlacement.displayID(containing: pointer(), screens: screens())
            else { throw ScreenCaptureKitScreen.Failure.displayUnavailable }
            resolved = fullScreenRequest(id)
            displayID = id
        }
        let state = try await session.capture(request: resolved, policy: policy, clipboard: clipboard)
        return (state, CaptureThumbnailPlacement.visibleFrame(displayID: displayID, screens: screens()))
    }
}

enum CaptureThumbnailText {
    static func status(_ status: CaptureThumbnailStatus, localize: (String) -> String) -> String {
        switch status {
        case let .saved(folder, clipboard):
            let key: String
            switch clipboard {
            case .copied: key = "Saved to %@ · Copied"
            case .notCopied: key = "Saved to %@"
            case .copyFailed: key = "Saved to %@ · Couldn't copy"
            }
            return String(format: localize(key), folder)
        case let .notSaved(clipboard, saveFailed):
            switch (clipboard, saveFailed) {
            case (.copied, false): return localize("Only on the clipboard · Not saved")
            case (.notCopied, false): return localize("Not saved · Not copied")
            case (.copyFailed, false): return localize("Not saved · Couldn't copy")
            case (.copied, true): return localize("Couldn't save · Copied")
            case (.notCopied, true): return localize("Couldn't save · Not copied")
            case (.copyFailed, true): return localize("Couldn't save · Couldn't copy")
            }
        }
    }

    static func title(_ action: CaptureThumbnailAction) -> String {
        switch action {
        case .save: "Save"
        case .copy: "Copy"
        case .annotate: "Annotate"
        case .openInMado: "Open in Mado"
        case .recogniseTable: "Recognise Table"
        case .moveToTrash: "Move to Trash"
        }
    }

    static func symbol(_ action: CaptureThumbnailAction) -> String {
        switch action {
        case .save: "square.and.arrow.down"
        case .copy: "doc.on.doc"
        case .annotate: "pencil"
        // capture-thumbnail.html:126: the box with an arrow out of its corner.
        case .openInMado: "arrow.up.forward.app"
        case .recogniseTable: "tablecells"
        case .moveToTrash: "trash"
        }
    }
}

/// Drag-out: the file once the Capture is saved, the PNG data before (#684 AC-4). The source only offers
/// `.copy`, so a drop never moves the original.
enum CaptureThumbnailDrag {
    static func writer(for payload: CaptureDragPayload) -> NSPasteboardWriting {
        switch payload {
        case let .file(url):
            return url as NSURL
        case let .png(png):
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            return item
        }
    }
}

struct PasteboardCaptureClipboard: CaptureClipboardPort {
    let name: NSPasteboard.Name
    init(name: NSPasteboard.Name = .general) { self.name = name }

    func writePNG(_ png: Data) async -> Bool {
        await MainActor.run {
            let pasteboard = NSPasteboard(name: name)
            pasteboard.clearContents()
            return pasteboard.setData(png, forType: .png)
        }
    }
}

/// Delete is always Move to Trash; Mado never deletes a Capture permanently (#684 AC-3).
struct FileManagerCaptureTrash: CaptureTrashPort {
    let trash: @Sendable (URL) throws -> Void
    init(trash: @escaping @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) { self.trash = trash }

    func moveToTrash(_ url: URL) async throws { try trash(url) }
}

/// Opens a Capture in the Mado that embeds this helper (#686). Mado is the app enclosing the helper's
/// `Contents/Library/LoginItems` bundle, never looked up by bundle id (which could pick another installed copy).
/// Opening the file through Launch Services gives Mado a File Grant for it; Mado needs no new entitlement.
/// The time a launch mark is written at, which is also its identity (#1273 fix1 F2): strictly increasing within the
/// helper, the one process that writes the mark, so two requests never share one.
enum CaptureLaunchStamp {
    private static let last = OSAllocatedUnfairLock(initialState: Date.distantPast)
    static func next(now: Date = Date()) -> Date {
        last.withLock { last in
            last = now > last ? now : last.addingTimeInterval(0.000_001)
            return last
        }
    }
}

struct CaptureMadoLauncher: CaptureOpenPort, Sendable {
    enum Failure: Error, Equatable { case madoNotFound, launchMarkUnavailable }
    let mado: URL?
    private let openFile: @Sendable (URL, URL) async throws -> Void
    private let openApp: @Sendable (URL) async throws -> Void
    /// Launches Mado without bringing it forward for a Capture hand-off.
    private let openInBackground: @Sendable (URL) async throws -> Void
    private let openTextInBackground: @Sendable (URL) async throws -> Void
    private let launchMark: (any CaptureBackgroundLaunchMarkPort)?
    /// Whether this Mado is running now.
    private let isRunning: @Sendable (URL) -> Bool
    private let log: @Sendable (String) -> Void

    init(helperBundle: URL = Bundle.main.bundleURL,
         openFile: @escaping @Sendable (URL, URL) async throws -> Void = { file, app in
             _ = try await NSWorkspace.shared.open([file], withApplicationAt: app,
                                                   configuration: CaptureMadoLauncher.configuration())
         },
         openApp: @escaping @Sendable (URL) async throws -> Void = { app in
             _ = try await NSWorkspace.shared.openApplication(at: app, configuration: CaptureMadoLauncher.configuration())
         },
         openInBackground: @escaping @Sendable (URL) async throws -> Void = { app in
             try await CaptureMadoLauncher.systemBackgroundOpen(app)
         },
         openTextInBackground: @escaping @Sendable (URL) async throws -> Void = { app in
             try await CaptureMadoLauncher.systemBackgroundOpen(app)
         },
         textLaunchMark: (any CaptureBackgroundLaunchMarkPort)? = FileCaptureBackgroundLaunchMark.shared(
            container: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CaptureBarIdentity.appGroupID)),
         isRunning: @escaping @Sendable (URL) -> Bool = { app in
             NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.standardizedFileURL == app.standardizedFileURL }
         },
         log: @escaping @Sendable (String) -> Void = CaptureMadoLauncher.systemLog) {
        mado = CaptureMadoLocation.madoApp(containingHelper: helperBundle)
        self.openFile = openFile
        self.openApp = openApp
        self.openInBackground = openInBackground
        self.openTextInBackground = openTextInBackground
        self.launchMark = textLaunchMark
        self.isRunning = isRunning
        self.log = log
    }

    /// Mado comes to the front.
    static func configuration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        return configuration
    }

    /// A Capture hand-off's launch: the one-shot App Group mark tells Mado to hold its viewer.
    static func backgroundConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return configuration
    }

    private static func systemBackgroundOpen(_ app: URL) async throws {
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: backgroundConfiguration())
    }

    /// Gets Mado to take a table request the helper has written and announced. A Mado that is not running is
    /// launched in the background with the one-shot mark: no viewer, no activation until it has a sheet to show
    /// (#878 fix1 WI-3; an `image` request from the thumbnail or the text panel can be the first contact, #879 fix1
    /// WI-2). A running Mado has the notification alone, for either kind: its sheets go on its non-activating host
    /// panel, so a cancelled dialog leaves the user where they were, never with the viewer in front (#967); Mado
    /// itself comes forward only when a result panel appears (#967 fix1). Both kinds are now handled alike: `kind`
    /// stays in the signature because the sender's `wake` passes it, and it names the request in the tests.
    func deliverTableRequest(_ kind: CaptureTableRequest.Kind) async throws {
        try await logged("table") {
            guard let mado else { throw Failure.madoNotFound }
            if !isRunning(mado) { try await launchInBackground(mado, requiresMark: false, open: openInBackground) }
        }
    }

    func deliverTextRequest() async throws {
        try await logged("text") {
            guard let mado else { throw Failure.madoNotFound }
            if !isRunning(mado) { try await launchInBackground(mado, requiresMark: true, open: openTextInBackground) }
        }
    }

    /// A failed open clears only the mark it wrote (#1273 fix1 F2): another request may have written its own since.
    private func launchInBackground(_ mado: URL, requiresMark: Bool,
                                    open: @Sendable (URL) async throws -> Void) async throws {
        let stamp = CaptureLaunchStamp.next()
        let marked = launchMark?.write(now: stamp) == true
        guard marked || !requiresMark else { throw Failure.launchMarkUnavailable }
        do { try await open(mado) }
        catch { if marked { launchMark?.clear(writtenAt: stamp) }; throw error }
    }

    func openInMado(_ url: URL) async throws {
        try await logged("file") {
            guard let mado else { throw Failure.madoNotFound }
            try await openFile(url, mado)
        }
    }

    /// The bar's 打开 Mado: launches Mado, or brings the running one to the front as its own reopen does.
    func bringMadoForward() async throws {
        try await logged("app") {
            guard let mado else { throw Failure.madoNotFound }
            try await openApp(mado)
        }
    }

    /// A failed open is logged with its kind only (#686 fix r1): `madoNotFound`, or the error's domain and code.
    /// Never the file name or a user path, so the line can be public.
    private func logged(_ action: String, _ body: () async throws -> Void) async throws {
        do { try await body() } catch {
            let kind: String
            if case Failure.madoNotFound = error { kind = "madoNotFound" } else {
                let error = error as NSError
                kind = "\(error.domain)#\(error.code)"
            }
            log("Open in Mado outcome=failed action=\(action) error=\(kind)")
            throw error
        }
    }

    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")
    static let systemLog: @Sendable (String) -> Void = { line in logger.error("\(line, privacy: .public)") }
}

/// Never key and never main: the frontmost app keeps its focus while the thumbnail is up.
final class CaptureThumbnailPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ThumbnailButton: NSButton {
    var pressed: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        pressed?()
        super.mouseDown(with: event)
    }
    override func rightMouseDown(with event: NSEvent) {
        pressed?()
        super.rightMouseDown(with: event)
    }
}

typealias CaptureThumbnailDragStarter = @MainActor (CaptureThumbnailView, [NSDraggingItem], NSEvent) -> Void

@MainActor final class CaptureThumbnailView: NSView, NSDraggingSource {
    static let defaultDragStarter: CaptureThumbnailDragStarter = { view, items, event in
        view.beginDraggingSession(with: items, event: event, source: view)
    }
    var beginDrag: CaptureThumbnailDragStarter = defaultDragStarter
    var onHover: (Bool) -> Void = { _ in }
    var onAction: (CaptureThumbnailAction) -> Void = { _ in }
    var onClose: () -> Void = {}
    var payload: () -> CaptureDragPayload = { .png(Data()) }

    private let shadowHost = NSView()
    private let thumb = NSView()
    private let image = NSView()
    private let overlay = NSView()
    private let closeButton = ThumbnailButton(title: "", target: nil, action: nil)
    private let status = NSVisualEffectView()
    private let statusText = NSTextField(labelWithString: "")
    private var buttons: [ThumbnailButton] = []
    private var shownActions: [CaptureThumbnailAction]?
    private var shownButtonBounds: NSRect?
    private var shownImage: CGImage?
    private var trackingArea: NSTrackingArea?
    private var mouseDownEvent: NSEvent?
    private let localize: (String) -> String
    private var hovered = false
    private let tooltip: CaptureBarTooltipController
    private var hoveredTooltipID: String?

    var dragOperationMask: NSDragOperation { .copy }
    var actionButtons: [NSButton] { buttons }

    init(localize: @escaping (String) -> String,
         tooltipPresenter: CaptureBarTooltipPresenting? = nil,
         tooltipScheduler: @escaping CaptureBarTooltipScheduler = CaptureBarTooltipController.defaultScheduler,
         tooltipVisibleFrames: @escaping @MainActor () -> [CGRect] = CaptureBarTooltipController.defaultVisibleFrames) {
        self.localize = localize
        tooltip = CaptureBarTooltipController(presenter: tooltipPresenter ?? CaptureBarTooltipPanel(),
                                              scheduler: tooltipScheduler, visibleFrames: tooltipVisibleFrames)
        super.init(frame: .zero)
        tooltip.content = { [weak self] id in self?.tooltipContent(id) }
        tooltip.anchor = { [weak self] id in self?.tooltipAnchor(id) }
        // Keep the tooltip on the thumbnail panel's display when a control straddles displays.
        tooltip.bar = { [weak self] in self?.window?.frame }
        wantsLayer = true
        shadowHost.wantsLayer = true
        shadowHost.layer?.cornerRadius = CaptureThumbnailLayout.radius
        shadowHost.layer?.shadowOpacity = 1
        shadowHost.layer?.shadowRadius = 12
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -8)
        addSubview(shadowHost)
        thumb.wantsLayer = true
        thumb.layer?.borderWidth = CaptureThumbnailLayout.border
        thumb.layer?.cornerRadius = CaptureThumbnailLayout.radius
        thumb.layer?.masksToBounds = true
        thumb.setAccessibilityIdentifier("capture.thumbnail.thumb")
        thumb.setAccessibilityElement(true)
        thumb.setAccessibilityRole(.image)
        addSubview(thumb)
        image.wantsLayer = true
        image.layer?.contentsGravity = .resizeAspect
        thumb.addSubview(image)
        overlay.wantsLayer = true
        // Design 38 .overlay: a fixed black 55 % scrim over the image (no token).
        overlay.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        overlay.isHidden = true
        overlay.setAccessibilityIdentifier("capture.thumbnail.overlay")
        thumb.addSubview(overlay)
        closeButton.isBordered = false
        closeButton.wantsLayer = true
        closeButton.layer?.cornerRadius = 10
        closeButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        closeButton.contentTintColor = .white
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        closeButton.pressed = { [weak self] in self?.hideTooltip() }
        closeButton.toolTip = localize("Close Thumbnail")
        closeButton.setAccessibilityLabel(localize("Close Thumbnail"))
        closeButton.setAccessibilityIdentifier("capture.thumbnail.close")
        closeButton.isHidden = true
        thumb.addSubview(closeButton)
        status.material = .popover
        status.blendingMode = .behindWindow
        status.state = .active
        status.wantsLayer = true
        status.layer?.cornerRadius = DesignMetrics.radii["inner"]!
        status.layer?.masksToBounds = true
        status.setAccessibilityIdentifier("capture.thumbnail.status")
        statusText.font = DesignMetrics.font("uiSmall")
        statusText.textColor = DesignColor.textPrimary.nsColor
        statusText.setAccessibilityIdentifier("capture.thumbnail.status.text")
        status.addSubview(statusText)
        addSubview(status)
        applyColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hideTooltip()
        for name in Self.windowMoves {
            NotificationCenter.default.removeObserver(self, name: name, object: window)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        for name in Self.windowMoves {
            NotificationCenter.default.addObserver(self, selector: #selector(windowMoves(_:)), name: name, object: window)
        }
    }

    private static let windowMoves = [NSWindow.willMoveNotification, NSWindow.didMoveNotification]

    @objc private func windowMoves(_ notification: Notification) { hideTooltip() }

    func hideTooltip() { tooltip.hide() }

    private func tooltipContent(_ id: String) -> CaptureBarTooltip.Content? {
        switch id {
        case "capture.thumbnail.close": closeButton.toolTip.map { .init(name: $0, shortcut: nil) }
        case "capture.thumbnail.thumb": thumb.toolTip.map { .init(name: $0, shortcut: nil) }
        default: nil
        }
    }

    private func tooltipAnchor(_ id: String) -> CGRect? {
        guard let window else { return nil }
        let control: NSView
        switch id {
        case "capture.thumbnail.close": control = closeButton
        case "capture.thumbnail.thumb": control = thumb
        default: return nil
        }
        return window.convertToScreen(control.convert(control.bounds, to: nil))
    }

    private func tooltipID(at point: NSPoint) -> String? {
        guard thumb.convert(thumb.bounds, to: self).contains(point) else { return nil }
        if closeButton.convert(closeButton.bounds, to: self).contains(point) { return "capture.thumbnail.close" }
        return "capture.thumbnail.thumb"
    }

    private func updateTooltip(at point: NSPoint) {
        let id = tooltipID(at: point)
        guard id != hoveredTooltipID else { return }
        if let hoveredTooltipID { tooltip.exited(hoveredTooltipID) }
        hoveredTooltipID = id
        if let id { tooltip.entered(id) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let panel = DesignColor.popoverBackground.nsColor.cgColor
            thumb.layer?.borderColor = panel
            thumb.layer?.backgroundColor = panel
            shadowHost.layer?.backgroundColor = panel
            shadowHost.layer?.shadowColor = NSColor.black.withAlphaComponent(0.16).cgColor
            buttons.first { $0.identifier?.rawValue == CaptureThumbnailAction.save.rawValue }?
                .layer?.backgroundColor = DesignColor.primaryFill.nsColor.cgColor
        }
    }

    /// Lays out the corner (thumbnail above the status line) inside `bounds`, inset for the shadow.
    /// The image and the action buttons are replaced only when they change.
    func render(image cgImage: CGImage?, imageHeight: CGFloat, actions: [CaptureThumbnailAction], statusLine: String,
                accessibilityName: String) {
        let inset = CaptureThumbnailLayout.shadowInset
        let thumbHeight = imageHeight + 2 * CaptureThumbnailLayout.border
        let statusY = inset
        statusText.stringValue = statusLine
        statusText.sizeToFit()
        let statusWidth = min(CaptureThumbnailLayout.width, statusText.frame.width.rounded(.up) + 16)
        status.frame = NSRect(x: inset + CaptureThumbnailLayout.width - statusWidth, y: statusY,
                              width: statusWidth, height: CaptureThumbnailLayout.statusHeight)
        statusText.frame = NSRect(x: 8, y: (CaptureThumbnailLayout.statusHeight - statusText.frame.height) / 2,
                                  width: statusWidth - 16, height: statusText.frame.height)
        let thumbFrame = NSRect(x: inset, y: statusY + CaptureThumbnailLayout.statusHeight + CaptureThumbnailLayout.gap,
                                width: CaptureThumbnailLayout.width, height: thumbHeight)
        thumb.frame = thumbFrame
        shadowHost.frame = thumbFrame
        thumb.setAccessibilityLabel(accessibilityName)
        thumb.toolTip = localize("Drag to another app")
        let border = CaptureThumbnailLayout.border
        image.frame = NSRect(x: border, y: border, width: CaptureThumbnailLayout.imageWidth, height: imageHeight)
        if cgImage !== shownImage {
            image.layer?.contents = cgImage
            shownImage = cgImage
        }
        overlay.frame = thumb.bounds
        closeButton.frame = NSRect(x: 4, y: thumbHeight - CaptureThumbnailLayout.closeTopInset
                                     - CaptureThumbnailLayout.closeSize,
                                   width: CaptureThumbnailLayout.closeSize, height: CaptureThumbnailLayout.closeSize)
        if actions != shownActions || thumb.bounds != shownButtonBounds {
            layoutButtons(actions, in: thumb.bounds)
            shownActions = actions
            shownButtonBounds = thumb.bounds
        }
        installTrackingArea(thumbFrame.union(status.frame))
        applyColors()
        setHovered(hovered)
    }

    private func layoutButtons(_ actions: [CaptureThumbnailAction], in bounds: NSRect) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = actions.map { action in
            let button = ThumbnailButton(title: localize(CaptureThumbnailText.title(action)), target: self,
                                         action: #selector(performAction(_:)))
            button.pressed = { [weak self] in self?.hideTooltip() }
            button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            button.setAccessibilityIdentifier("capture.thumbnail.action.\(action.rawValue)")
            button.isBordered = false
            button.font = DesignMetrics.font("uiSmall")
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: DesignMetrics.font("uiSmall"), .foregroundColor: NSColor.white])
            button.image = NSImage(systemSymbolName: CaptureThumbnailText.symbol(action), accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
            button.imagePosition = .imageAbove
            button.contentTintColor = .white
            button.wantsLayer = true
            button.layer?.cornerRadius = DesignMetrics.radii["control"]!
            overlay.addSubview(button)
            return button
        }
        // SF Symbols at the same 16 pt configuration have different image canvases (pencil 15 high, copy 22).
        // Draw each at its natural size in one measured canvas so AppKit gives every title the same baseline.
        let iconCanvas = buttons.compactMap { $0.image?.size }.reduce(NSSize.zero) { size, image in
            NSSize(width: max(size.width, image.width), height: max(size.height, image.height))
        }
        for button in buttons {
            guard let symbol = button.image else { continue }
            let aligned = NSImage(size: iconCanvas, flipped: false) { rect in
                symbol.draw(in: NSRect(x: (rect.width - symbol.size.width) / 2,
                                       y: (rect.height - symbol.size.height) / 2,
                                       width: symbol.size.width, height: symbol.size.height))
                return true
            }
            aligned.isTemplate = true
            button.image = aligned
        }
        let columns = CaptureThumbnailLayout.actionColumns, padding = CaptureThumbnailLayout.actionPadding
        let rowGap = CaptureThumbnailLayout.actionRowGap, rowHeight = CaptureThumbnailLayout.actionRowHeight
        let rows = (buttons.count + columns - 1) / columns
        let total = CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * rowGap
        let closeBottom = bounds.height - CaptureThumbnailLayout.closeTopInset - CaptureThumbnailLayout.closeSize
        let top = min((bounds.height + total) / 2, closeBottom - padding)
        let available = Int((bounds.width - 2 * padding).rounded(.down))
        for row in 0..<rows {
            let rowButtons = Array(buttons[(row * columns)..<min(buttons.count, (row + 1) * columns)])
            // NSButton's own title/icon inset remains in the measurement. The extra 1% text room is for font
            // rasterization drift; each row gives its remaining space to its buttons in whole device points.
            let minimum = rowButtons.map { button in
                let text = (button.title as NSString).size(withAttributes: [.font: button.font!]).width
                let inset = max(0, button.intrinsicContentSize.width - text)
                return Int(ceil(max(button.intrinsicContentSize.width, text * 1.01 + inset)))
            }
            let spare = max(0, available - minimum.reduce(0, +))
            let each = spare / rowButtons.count, remainder = spare % rowButtons.count
            var x = Int(padding)
            let y = top - CGFloat(row + 1) * rowHeight - CGFloat(row) * rowGap
            for (column, button) in rowButtons.enumerated() {
                let width = minimum[column] + each + (column < remainder ? 1 : 0)
                button.frame = NSRect(x: CGFloat(x), y: y, width: CGFloat(width), height: rowHeight)
                x += width
            }
        }
    }

    private func installTrackingArea(_ rect: NSRect) {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    func setHovered(_ hovered: Bool) {
        self.hovered = hovered
        overlay.isHidden = !hovered
        closeButton.isHidden = !hovered
        if !hovered {
            hideTooltip()
            hoveredTooltipID = nil
        }
    }

    override func mouseEntered(with event: NSEvent) {
        onHover(true)
        updateTooltip(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseMoved(with event: NSEvent) {
        updateTooltip(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) {
        hideTooltip()
        hoveredTooltipID = nil
        onHover(false)
    }

    override func mouseDown(with event: NSEvent) {
        hideTooltip()
        mouseDownEvent = event
    }

    override func rightMouseDown(with event: NSEvent) {
        hideTooltip()
        super.rightMouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        hideTooltip()
        guard let start = mouseDownEvent else { return }
        mouseDownEvent = nil
        let item = NSDraggingItem(pasteboardWriter: CaptureThumbnailDrag.writer(for: payload()))
        let snapshot = NSImage(size: thumb.bounds.size)
        if let contents = image.layer?.contents { snapshot.addRepresentation(NSBitmapImageRep(cgImage: contents as! CGImage)) }
        item.setDraggingFrame(thumb.frame, contents: snapshot)
        beginDrag(self, [item], start)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession,
                                     sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    @objc private func performAction(_ sender: NSButton) {
        hideTooltip()
        guard let raw = sender.identifier?.rawValue, let action = CaptureThumbnailAction(rawValue: raw) else { return }
        onAction(action)
    }

    @objc private func close(_ sender: NSButton) {
        hideTooltip()
        onClose()
    }
}

@MainActor final class CaptureThumbnailController {
    let model: CaptureThumbnailModel
    let panel: CaptureThumbnailPanel
    let view: NSView
    private(set) var lifetime: CaptureThumbnailLifetime
    private(set) var isOpen = false
    private(set) var cornerFrame: NSRect = .zero
    var onClose: (() -> Void)?
    private let thumbnailView: CaptureThumbnailView
    private let visibleFrame: NSRect
    private let now: () -> Date
    private let localize: (String) -> String
    private let startsTimer: Bool
    /// Decoded once; a timer tick never decodes or re-renders (#684 fix r1).
    private let image: CGImage?
    private let opener: any CaptureOpenPort
    /// #694: where 标注 leaves its one-shot record for Mado.
    private let handoff: any CaptureAnnotateHandoffPort
    /// #879: 识别表格 hands the Capture's image and its display's visible frame to the helper's table request.
    /// #977: with them goes the app the user was in when this Capture started.
    private let recogniseTable: (Data, NSRect, CaptureTableRequest.FrontApp?) -> Void
    /// The app in front when this Capture started (#977), noted by the helper; nil when none could be named.
    private let frontApp: CaptureTableRequest.FrontApp?
    private var timer: Timer?
    /// The status line after an action that failed without changing the Capture's own status.
    private var failureLine: String?
    /// Admits a save, open or table request as user work a quit waits for (#1290 fix1); nil from it refuses the action.
    private let admit: (@MainActor () -> CaptureAdmission?)?

    init(model: CaptureThumbnailModel, visibleFrame: NSRect, now: @escaping () -> Date = Date.init,
         localize: @escaping (String) -> String = { String(localized: String.LocalizationValue($0)) },
         startsTimer: Bool = true, decodeImage: @escaping (Data) -> CGImage? = CaptureThumbnailController.decode,
         opener: any CaptureOpenPort = CaptureMadoLauncher(),
         handoff: any CaptureAnnotateHandoffPort = CaptureAnnotateHandoffStores.shared(),
         frontApp: CaptureTableRequest.FrontApp? = nil,
         tooltipPresenter: CaptureBarTooltipPresenting? = nil,
         tooltipScheduler: @escaping CaptureBarTooltipScheduler = CaptureBarTooltipController.defaultScheduler,
         tooltipVisibleFrames: @escaping @MainActor () -> [CGRect] = CaptureBarTooltipController.defaultVisibleFrames,
         beginDrag: @escaping CaptureThumbnailDragStarter = CaptureThumbnailView.defaultDragStarter,
         recogniseTable: @escaping (Data, NSRect, CaptureTableRequest.FrontApp?) -> Void = { _, _, _ in },
         admit: (@MainActor () -> CaptureAdmission?)? = nil) {
        self.admit = admit
        image = decodeImage(model.state.png)
        self.frontApp = frontApp
        self.opener = opener
        self.handoff = handoff
        self.recogniseTable = recogniseTable
        self.model = model
        self.visibleFrame = visibleFrame
        self.now = now
        self.localize = localize
        self.startsTimer = startsTimer
        lifetime = CaptureThumbnailLifetime(shownAt: now())
        panel = CaptureThumbnailPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                                      backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        if #available(macOS 26, *) { panel.collectionBehavior.insert(.canJoinAllApplications) }
        thumbnailView = CaptureThumbnailView(localize: localize, tooltipPresenter: tooltipPresenter,
                                             tooltipScheduler: tooltipScheduler, tooltipVisibleFrames: tooltipVisibleFrames)
        thumbnailView.beginDrag = beginDrag
        view = thumbnailView
        panel.contentView = thumbnailView
        thumbnailView.onHover = { [weak self] inside in inside ? self?.pointerEntered() : self?.pointerExited() }
        thumbnailView.onAction = { [weak self] action in self?.perform(action) }
        thumbnailView.onClose = { [weak self] in self?.close() }
        thumbnailView.payload = { [weak self] in self?.dragPayload ?? .png(Data()) }
    }

    var dragPayload: CaptureDragPayload { model.state.dragPayload }

    func show() {
        lifetime = CaptureThumbnailLifetime(shownAt: now())
        isOpen = true
        render()
        panel.orderFrontRegardless()
        if startsTimer {
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
    }

    /// Only checks the lifetime; the thumbnail is re-rendered on show and after an action, never per tick.
    /// A pending 标注 or 在 Mado 中打开 is never cut short: the thumbnail closes once its open returns (#694 AC-4).
    func tick() {
        guard isOpen, !model.isOpeningInMado, lifetime.isExpired(at: now()) else { return }
        close()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        thumbnailView.hideTooltip()
        timer?.invalidate()
        timer = nil
        panel.orderOut(nil)
        model.close()
        onClose?()
    }

    func pointerEntered() {
        lifetime.pointerEntered()
        thumbnailView.setHovered(true)
    }

    func pointerExited() {
        lifetime.pointerExited(at: now())
        thumbnailView.setHovered(false)
    }

    /// Every action is user work a quit waits for (#1290 fix1): admitted before its first await, refused once quitting.
    private func perform(_ action: CaptureThumbnailAction) {
        let admission = admit?()
        if admit != nil, admission == nil { return }
        Task { @MainActor in
            defer { admission?.end() }
            failureLine = nil
            switch action {
            case .copy: await model.copy()
            case .save: try? await model.save()
            case .annotate, .openInMado:
                do {
                    if action == .annotate { try await model.annotateInMado(opener, handoff: handoff) }
                    else { try await model.openInMado(opener) }
                }
                // A failed save already shows in the status line (decision 3.5); only a failed open needs its own.
                catch { if model.state.savedURL != nil { failureLine = localize("Couldn't open in Mado") } }
            case .recogniseTable:
                // The Capture's own image goes to Mado as a table request (#878's hand-off), with no new selection;
                // the clipboard, the file and this thumbnail stay as they are.
                recogniseTable(model.state.png, visibleFrame, frontApp)
            case .moveToTrash:
                do { try await model.moveToTrash() }
                catch { failureLine = localize("Couldn't move to the Trash") }
            }
            if model.isClosed { close() } else { render() }
        }
    }

    nonisolated static func decode(_ png: Data) -> CGImage? {
        NSImage(data: png)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private func render() {
        let state = model.state
        let fitted = CaptureThumbnailLayout.imageHeight(forPixelWidth: image?.width ?? 0, pixelHeight: image?.height ?? 0)
        let imageHeight = CaptureThumbnailLayout.areaHeight(imageHeight: fitted, actionCount: state.actions.count)
        cornerFrame = CaptureThumbnailLayout.cornerFrame(visibleFrame: visibleFrame, imageHeight: imageHeight)
        let inset = CaptureThumbnailLayout.shadowInset
        panel.setFrame(cornerFrame.insetBy(dx: -inset, dy: -inset), display: false)
        thumbnailView.frame = NSRect(origin: .zero, size: panel.frame.size)
        let line = failureLine ?? CaptureThumbnailText.status(state.status, localize: localize)
        let name = String(format: localize("Capture Thumbnail %@"), state.savedURL?.lastPathComponent ?? "")
        thumbnailView.render(image: image, imageHeight: imageHeight, actions: state.actions, statusLine: line,
                             accessibilityName: name)
    }
}

/// At most one Capture Thumbnail: a new Capture replaces the one on screen.
@MainActor final class CaptureThumbnailPresenter {
    private var current: CaptureThumbnailController?

    var windows: [NSWindow] { current.map { [$0.panel] } ?? [] }

    func present(_ controller: CaptureThumbnailController) {
        current?.close()
        current = controller
        controller.onClose = { [weak self, weak controller] in
            if let self, self.current === controller { self.current = nil }
        }
        controller.show()
    }

    func dismiss() { current?.close() }
}

/// Every helper window a Capture must keep out of its image: the bar, its status panel, the thumbnail and `others`
/// (the recognised-text panel, #687), which like the thumbnail are left out whenever ScreenCaptureKit lists them.
enum CaptureHelperWindows {
    @MainActor static func request(target: CaptureRequest.Target, bar: NSWindow?, status: NSWindow?,
                                   thumbnails: CaptureThumbnailPresenter, overlays: [NSWindow],
                                   others: [NSWindow] = []) -> CaptureRequest {
        CaptureRequestFromWindows.make(target: target, bars: [bar, status].compactMap { $0 },
                                       thumbnails: thumbnails.windows + others, overlays: overlays)
    }

    /// The request for a selection that finished now, built when its read runs (#685 fix r6): a Capture queued behind
    /// another must also leave out the thumbnail the earlier one presented while it waited, as a full-screen read does.
    @MainActor static func resolver(target: CaptureRequest.Target, bar: NSWindow?, status: NSWindow?,
                                    thumbnails: CaptureThumbnailPresenter, overlays: [NSWindow],
                                    others: @escaping @MainActor () -> [NSWindow] = { [] })
        -> @MainActor () -> CaptureRequest {
        { request(target: target, bar: bar, status: status, thumbnails: thumbnails, overlays: overlays, others: others()) }
    }
}
