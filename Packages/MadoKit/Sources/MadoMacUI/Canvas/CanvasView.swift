import AppKit
import MadoCore
import MadoApplication
import Observation
import os

/// Shared with detached renderer work so a request replaced while waiting for the executor never allocates a bitmap.
private final class RecipeRenderValidity: Sendable {
    private let current = OSAllocatedUnfairLock(initialState: true)
    func invalidate() { current.withLock { $0 = false } }
    var isCurrent: Bool { current.withLock { $0 } }
}

/// Pixels actually installed for one committed recipe, with the decoder's full upright source size.
/// Viewport changes do not change this content identity.
public struct ViewerRecognitionInput: Sendable {
    public let image: CGImage
    public let recipe: EditRecipe
    public let sourcePixelSize: CGSize
    public let decodedPixelSize: CGSize
    fileprivate let recipeVersion: UInt64
    fileprivate let sessionEpoch: UInt64
}

/// Reusable renderer and input adapter. Geometry is pure; zoom intent belongs to the Session.
@MainActor
open class CanvasView: NSView {
    public let session: ViewerSession
    /// Explicit opens mint a generation; revision retries reuse it. No file access occurs here.
    public var openingGeneration: (() -> UUID)?
    private var previousOpeningGeneration: UUID?
    private var transform = CanvasTransform(backingScale: 1)
    private var image: NSImage?
    private var decodedFrame: CGImage?
    /// Recipe whose pixels were successfully installed; nil for a decoded fallback after render failure.
    private var displayedRecipe: EditRecipe?
    private var recognitionRecipeVersion: UInt64 = 0
    /// P5-03 (#1048): the last decoded image as delivered, before the EditRecipe; nil while opening or failed.
    private var delivered: DecodedImage?
    /// P5-03 (#1048): the shown image's ImageIO type, which decides whether it can be edited; nil while none is shown.
    public private(set) var formatIdentifier: String?
    /// P5-03 (#1048): the recipe transform the canvas shows through; the export's (tests replace it).
    public var renderRecipe: @Sendable (CGImage, EditRecipe) throws -> CGImage = EditRecipeRenderer.render
    /// P5-03 (#1048 fix1): where `renderRecipe` runs; off the main actor. Tests replace it to order completions.
    public var recipeRenderExecutor: @Sendable (@escaping @Sendable () throws -> CGImage) async throws -> CGImage = { work in
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }
    /// P5-03 (#1048 fix1): told when a recipe cannot be drawn; the canvas then shows the image as decoded.
    public var recipeRenderFailed: (any Error) -> Void = { error in
        Logger(subsystem: "io.github.anzchy.mado", category: "render")
            .error("EditRecipe render failed: \(String(describing: error), privacy: .public)")
    }
    /// Returns after the active render and any newest pending render have drained.
    public func waitForRecipeRenders() async {
        while let render = recipeRender { await render.value }
    }
    /// Bumped by every present, opening and failure: only the render started by the newest one is installed.
    private var recipeRenderToken: UInt64 = 0
    private struct PendingRecipe {
        let token: UInt64
        let result: DecodedImage
        let recipe: EditRecipe
    }
    /// Capacity is per Canvas: one executor call, plus the newest input waiting for that call to return.
    private var recipeRender: Task<Void, Never>?
    private var recipeRenderValidity: RecipeRenderValidity?
    private var pendingRecipe: PendingRecipe?
    private var backdropGeneration: UInt64 = 0
    private var cropOverlayGeneration: UUID?
    private var cropOverlayActivation: UUID?
    private var cropOverlaySourceSize: CGSize?
    private struct CropDragState {
        let operation: ViewerCropOverlay.Drag
        let start: CGPoint
        let initial: CropRect
    }
    private var cropDrag: CropDragState?
    /// The transform and zoom mode from before a draft opened; a draft that ends without Accept puts both back.
    private var cropTransformBeforeDraft: CanvasTransform?
    private var cropZoomModeBeforeDraft: ViewerZoomMode = .fit
    private var cropViewportBeforeDraft = CGSize.zero
    private var cropBackingScaleBeforeDraft = 1.0
    private var cropBottomReserved = false
    public var onCropChange: (() -> Void)?
    private var sourceSize = CGSize.zero
    private var message: String?
    private var dragPoint: CGPoint?
    private var previousViewport = CGSize.zero
    private var showsKeyboardFocusRing = false
    private var canvasSetTextCursor = false
    private var preserveKeyboardFocusRingForOpening = false
    public var onResolutionNeeded: ((Int) -> Void)?
    /// #690: points kept free on the right for the Annotate strip; the fit uses the area to its left.
    /// Growing it (⌘E) always refits, whatever the zoom, so the strip never covers the image (fix r1); shrinking it
    /// (leaving) refits only in fit mode, so a zoom chosen inside the mode stays.
    public var trailingReserve: CGFloat = 0 {
        didSet {
            guard trailingReserve != oldValue, sourceSize.width > 0,
                  trailingReserve > oldValue || session.zoomMode == .fit else { return }
            if session.zoomMode != .fit { session.beginCanvasImage() }
            fit()
            needsDisplay = true
            requestDetail()
            publishBackdrop()
        }
    }
    public var onBackdropChange: ((CanvasBackdropFrame) -> Void)?
    public var backdropFrame: CanvasBackdropFrame {
        let theme: DesignTheme = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        let components = DesignColor.canvasBackground.components(theme)
        let background = NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: components[3])
        return CanvasBackdropFrame(image: decodedFrame, sourceSize: sourceSize, transform: transform,
            canvasSize: bounds.size, background: background, generation: backdropGeneration)
    }

    /// A pending or failed nonidentity render cannot authorize recognition from older or raw fallback pixels.
    public var currentRecognitionInput: ViewerRecognitionInput? {
        guard let image = decodedFrame, let delivered, displayedRecipe == session.editRecipe,
              recipeRender == nil, pendingRecipe == nil, !session.isAnnotating, !session.hasCropDraft,
              (session.editRecipe.isIdentity || session.imageLoader.presented != nil) else { return nil }
        if let shown = session.imageLoader.presented?.key {
            if let item = delivered.itemID, item != shown.itemID { return nil }
            if let revision = delivered.revision, revision != shown.revision { return nil }
        }
        return ViewerRecognitionInput(image: image, recipe: session.editRecipe,
            sourcePixelSize: delivered.sourcePixelSize,
            decodedPixelSize: CGSize(width: delivered.image.width, height: delivered.image.height),
            recipeVersion: recognitionRecipeVersion, sessionEpoch: session.recognitionInputEpoch)
    }

    public func recognitionInputIsCurrent(_ input: ViewerRecognitionInput) -> Bool {
        guard let current = currentRecognitionInput else { return false }
        return current.recipeVersion == input.recipeVersion && current.sessionEpoch == input.sessionEpoch
            && current.recipe == input.recipe
    }

    /// True when `beginInternalCrop` would open a box now: the current frame of an editable still image is on screen,
    /// no recipe render is out and no draft is open. The viewer's Crop… command is greyed otherwise.
    public var canBeginInternalCrop: Bool {
        cropFrameIsCurrent && session.mode == .viewing && !session.hasCropDraft
            && EditRecipe.isEditable(formatIdentifier: formatIdentifier)
    }

    /// The undo action name of an accepted crop: the plain "Crop", so a title AppKit builds from it reads "Undo Crop"
    /// (#1050 fix 2); the viewer's own Undo and Redo items use the catalog's "Undo Crop" / "Redo Crop" for it.
    public static var cropUndoActionName: String { String(localized: "Crop") }

    /// Internal B1 seam; the eventual viewer command owns exposure and focus routing.
    @discardableResult public func beginInternalCrop(reserveBottom: Bool = false) throws -> Bool {
        guard cropFrameIsCurrent, session.mode == .viewing, let delivered,
              EditRecipe.isEditable(formatIdentifier: formatIdentifier),
              session.beginCrop(sourceWidth: Int(delivered.sourcePixelSize.width),
                                sourceHeight: Int(delivered.sourcePixelSize.height)) else { return false }
        cropOverlayGeneration = session.imageLoader.generation
        cropOverlayActivation = UUID()
        cropOverlaySourceSize = delivered.sourcePixelSize
        cropBottomReserved = reserveBottom
        if reserveBottom {
            cropTransformBeforeDraft = transform
            cropZoomModeBeforeDraft = session.zoomMode
            cropViewportBeforeDraft = bounds.size
            cropBackingScaleBeforeDraft = currentBackingScale
            fit()
            session.beginCanvasImage()
        }
        dragPoint = nil
        // The box owns Return, Esc and arrows even if an internal caller opened it
        // while a chrome tool or the Inspector held keyboard focus.
        session.updateFocus(.canvas)
        window?.makeFirstResponder(self)
        observeCropLifetime()
        updateCropAccessibility()
        needsDisplay = true
        publishBackdrop()
        onCropChange?()
        return true
    }
    @discardableResult public func selectInternalCrop(from start: CGPoint, to end: CGPoint) throws -> Bool {
        guard cropOverlayIsCurrent, let delivered else { return false }
        let full = delivered.sourcePixelSize
        let size = session.editRecipe.joinedSize(sourceWidth: Int(full.width), sourceHeight: Int(full.height))
        let rect = ViewerCropOverlay.rectangle(from: start, to: end, frame: backdropFrame,
            existing: session.editRecipe.crop, orientedSize: CGSize(width: size.width, height: size.height))
        let selected = session.setPendingCrop(fromX: rect.x, fromY: rect.y,
            toX: rect.x + rect.width, toY: rect.y + rect.height)
        if selected { updateCropAccessibility(); needsDisplay = true; onCropChange?() }
        return selected
    }
    public func internalCropRect() throws -> CGRect? {
        guard let rect = internalCropSelection else { return nil }
        return ViewerCropOverlay.projected(rect, frame: backdropFrame, existing: session.editRecipe.crop)
    }
    public var internalCropPixelSize: CGSize? {
        internalCropSelection.map { CGSize(width: $0.width, height: $0.height) }
    }
    public var internalCropCanAccept: Bool { internalCropSelection != nil }
    private var internalCropSelection: CropRect? {
        guard cropOverlayIsCurrent, let delivered else { return nil }
        if let pending = session.pendingCrop { return pending }
        let full = delivered.sourcePixelSize
        let size = session.editRecipe.joinedSize(sourceWidth: Int(full.width), sourceHeight: Int(full.height))
        return ViewerCropOverlay.fullSelection(frame: backdropFrame, existing: session.editRecipe.crop,
            orientedSize: CGSize(width: size.width, height: size.height))
    }
    private func updateCropAccessibility() {
        if let size = internalCropPixelSize {
            setAccessibilityValue("\(Int(size.width)) × \(Int(size.height))")
        } else {
            setAccessibilityValue(nil)
        }
    }
    public func cancelInternalCrop() throws { retireCropOverlay() }
    @discardableResult public func confirmInternalCrop(undoManager: UndoManager?) throws -> Bool {
        guard cropOverlayIsCurrent else { return false }
        guard let selected = internalCropSelection else { return false }
        let original = session.editRecipe.crop
        if session.pendingCrop == nil || selected == original ||
            (original == nil && selected.x == 0 && selected.y == 0 &&
             selected.width == Int(backdropFrame.sourceSize.width) &&
             selected.height == Int(backdropFrame.sourceSize.height)) {
            retireCropOverlay()
            return false
        }
        let confirmed = session.confirmCrop(undoManager: undoManager, actionName: Self.cropUndoActionName)
        retireCropOverlay(accepted: confirmed)
        if confirmed {
            session.beginCanvasImage()
            refreshEditRecipe()
            fit()
            publishBackdrop()
        }
        return confirmed
    }

    private var cropFrameIsCurrent: Bool {
        delivered != nil && decodedFrame != nil && sourceSize.width > 0 && sourceSize.height > 0 &&
            recipeRender == nil && pendingRecipe == nil && !session.isAnnotating &&
            session.imageLoader.presented != nil && displayedRecipe == session.editRecipe
    }

    private var cropOverlayIsCurrent: Bool {
        cropFrameIsCurrent && session.hasCropDraft && session.mode == .viewing &&
            cropOverlayGeneration == session.imageLoader.generation &&
            cropOverlaySourceSize == delivered?.sourcePixelSize
    }

    private func observeCropLifetime() {
        guard let activation = cropOverlayActivation else { return }
        withObservationTracking {
            _ = session.isAnnotating
            _ = session.mode
            _ = session.imageLoader.generation
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.cropOverlayActivation == activation else { return }
                self.retireCropOverlay()
            }
        }
    }

    private func retireCropOverlay(accepted: Bool = false) {
        let previous = cropTransformBeforeDraft
        // Only the image the draft opened on gets its view back; a new image opens on its own terms.
        let sameImage = cropOverlayGeneration == session.imageLoader.generation && sourceSize.width > 0
            && cropOverlaySourceSize != nil && cropOverlaySourceSize == delivered?.sourcePixelSize
        cropTransformBeforeDraft = nil
        cropBottomReserved = false
        cropOverlayGeneration = nil
        cropOverlayActivation = nil
        cropOverlaySourceSize = nil
        cropDrag = nil
        session.cancelCrop()
        if !accepted, sameImage, var previous {
            // Cancel changes nothing: the zoom mode and position from before, moved by any resize during the draft
            // as the same resize would have moved them.
            session.restoreCanvasZoom(cropZoomModeBeforeDraft)
            if bounds.size != cropViewportBeforeDraft || currentBackingScale != cropBackingScaleBeforeDraft {
                previous.viewportChanged(source: sourceSize, from: cropViewportBeforeDraft, to: bounds.size,
                    backingScale: currentBackingScale, mode: cropZoomModeBeforeDraft,
                    trailingReserve: Double(trailingReserve))
            }
            transform = previous
            publishBackdrop()
        }
        updateCropAccessibility()
        needsDisplay = true
        onCropChange?()
    }

    private var currentBackingScale: Double { Double(window?.backingScaleFactor ?? 1) }

    private func publishBackdrop() {
        backdropGeneration &+= 1
        onBackdropChange?(backdropFrame)
    }

    public init(frame frameRect: NSRect, session: ViewerSession) {
        self.session = session
        super.init(frame: frameRect)
        previousViewport = frameRect.size
        clipsToBounds = true
        focusRingType = .none
        setAccessibilityIdentifier("viewer.canvas")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(String(localized: "canvas.image", defaultValue: "Image"))
    }

    required public init?(coder: NSCoder) { nil }

    deinit {
        recipeRenderValidity?.invalidate()
        recipeRender?.cancel()
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { retireCropOverlay() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func hideKeyboardFocusRing() {
        let wasVisible = showsKeyboardFocusRing
        showsKeyboardFocusRing = false
        focusRingType = .none
        if wasVisible { needsDisplay = true }
    }

    public var isShowingKeyboardFocusRing: Bool { showsKeyboardFocusRing }

    private func showKeyboardFocusRing() {
        showsKeyboardFocusRing = true
        focusRingType = .none
        needsDisplay = true
    }

    /// A visible ring survives only the openings `body` starts; later openings hide it.
    public func preservingKeyboardFocusRing<Result>(_ body: () -> Result) -> Result {
        let preserving = preserveKeyboardFocusRingForOpening
        preserveKeyboardFocusRingForOpening = showsKeyboardFocusRing
        defer { preserveKeyboardFocusRingForOpening = preserving }
        return body()
    }

    public func beginOpening() {
        retireCropOverlay()
        if !preserveKeyboardFocusRingForOpening { hideKeyboardFocusRing() }
        image = nil
        decodedFrame = nil
        displayedRecipe = nil
        delivered = nil
        formatIdentifier = nil
        recipeRenderToken &+= 1
        invalidateRecipeRender()
        dragPoint = nil
        let generation = openingGeneration?() ?? UUID()
        if generation != previousOpeningGeneration {
            sourceSize = .zero
            session.beginCanvasImage()
        }
        previousOpeningGeneration = generation
        message = nil
        needsDisplay = true
        publishBackdrop()
    }

    public func showFailure() {
        retireCropOverlay()
        dragPoint = nil
        image = nil
        decodedFrame = nil
        displayedRecipe = nil
        delivered = nil
        formatIdentifier = nil
        recipeRenderToken &+= 1
        invalidateRecipeRender()
        sourceSize = .zero
        message = nil
        needsDisplay = true
        publishBackdrop()
    }

    public func install(_ result: DecodedImage) {
        delivered = result
        formatIdentifier = result.formatIdentifier
        present(result)
    }

    /// P5-03 (#1048): shows the delivered image again after the Session's EditRecipe changed.
    public func refreshEditRecipe() {
        recognitionRecipeVersion &+= 1
        guard let delivered else { return }
        present(delivered)
    }

    /// Shows `result` through the Session's EditRecipe, with the same transform an export uses. Annotate Mode works on
    /// the image as decoded (EDIT-07 is separate), so the recipe is not applied while it is active.
    /// #1048 fix1: a recipe other than the identity is drawn off the main actor; until it returns, the image shown
    /// before stays. Only the newest present's render is installed: a newer recipe, image, opening or failure wins.
    private func present(_ result: DecodedImage) {
        recipeRenderToken &+= 1
        let token = recipeRenderToken
        invalidateRecipeRender()
        let recipe = session.isAnnotating ? EditRecipe.identity : session.editRecipe
        guard !recipe.isIdentity else {
            displayedRecipe = recipe
            show(result.image, size: result.sourcePixelSize)
            return
        }
        let input = PendingRecipe(token: token, result: result, recipe: recipe)
        if recipeRender == nil { startRecipeRender(input) } else { pendingRecipe = input }
    }

    private func invalidateRecipeRender() {
        pendingRecipe = nil
        recipeRenderValidity?.invalidate()
        recipeRender?.cancel()
    }

    private func startRecipeRender(_ input: PendingRecipe) {
        guard input.token == recipeRenderToken else { return }
        let render = renderRecipe, execute = recipeRenderExecutor
        let source = input.result.image
        let recipe = try? Self.previewRecipe(input.recipe, decoded: input.result)
        let validity = RecipeRenderValidity()
        recipeRenderValidity = validity
        recipeRender = Task { [weak self] in
            let outcome: Result<CGImage, any Error>
            do {
                outcome = .success(try await execute {
                    guard validity.isCurrent else { throw CancellationError() }
                    guard let recipe else { throw AnnotationFlattener.Failure.contextUnavailable }
                    return try render(source, recipe)
                })
            } catch { outcome = .failure(error) }
            guard let self else { return }
            self.finishRecipeRender(input, outcome: outcome)
        }
    }

    /// The session keeps crop edges in full-source oriented pixels; ImageIO may supply a smaller upright bitmap.
    /// Cover every touched preview pixel, including fractional edges, without changing the export recipe.
    private static func previewRecipe(_ recipe: EditRecipe, decoded: DecodedImage) throws -> EditRecipe {
        guard recipe.crop != nil || !recipe.cutouts.isEmpty else { return recipe }
        let turned = !recipe.orientation.quarterTurns.isMultiple(of: 2)
        let full = decoded.sourcePixelSize
        let fullWidth = turned ? full.height : full.width
        let fullHeight = turned ? full.width : full.height
        let previewWidth = turned ? decoded.image.height : decoded.image.width
        let previewHeight = turned ? decoded.image.width : decoded.image.height
        guard fullWidth > 0, fullHeight > 0 else { throw AnnotationFlattener.Failure.contextUnavailable }

        func edges(_ origin: Int, _ length: Int, full: CGFloat, preview: Int) -> (Int, Int) {
            let scale = CGFloat(preview) / full
            let near = min(max(0, Int((CGFloat(origin) * scale).rounded(.down))), preview - 1)
            let far = min(preview, max(near + 1, Int((CGFloat(origin + length) * scale).rounded(.up))))
            return (near, far)
        }
        var mapped = EditRecipe(orientation: recipe.orientation)
        let scaleY = CGFloat(previewHeight) / fullHeight
        let rounded = recipe.cutouts.map { band in
            (band, Int((CGFloat(band.top) * scaleY).rounded(.down)),
             Int((CGFloat(band.bottom) * scaleY).rounded(.up)))
        }
        let cropRows = recipe.cropSourceRows ?? 0..<Int(fullHeight)
        let sourceHeight = Int(fullHeight)
        var keptShare = [Int](repeating: 0, count: previewHeight)
        let fullRuns = recipe.cutoutRuns()
        func countKeptRows(from start: Int, to end: Int) {
            guard start < end else { return }
            // Work in units of 1 / (fullHeight * previewHeight) source rows.
            // Intersect each kept run with each preview pixel; no full-size row scan.
            let keptStart = start * previewHeight
            let keptEnd = end * previewHeight
            for row in 0..<previewHeight {
                let pixelStart = row * sourceHeight
                let pixelEnd = (row + 1) * sourceHeight
                keptShare[row] += max(0, min(keptEnd, pixelEnd) - max(keptStart, pixelStart))
            }
        }
        var nextKeptRow = cropRows.lowerBound
        for run in fullRuns {
            countKeptRows(from: nextKeptRow, to: min(run.top, cropRows.upperBound))
            nextKeptRow = max(nextKeptRow, run.bottom)
            if nextKeptRow >= cropRows.upperBound { break }
        }
        countKeptRows(from: nextKeptRow, to: cropRows.upperBound)
        let available = (0..<previewHeight).contains { row in
            keptShare[row] > 0 && !rounded.contains(where: { $0.1 <= row && row < $0.2 })
        }
        let retainedRow = available ? nil : keptShare.indices.max { lhs, rhs in
            keptShare[lhs] == keptShare[rhs] ? lhs > rhs : keptShare[lhs] < keptShare[rhs]
        }
        for (band, roundedTop, roundedBottom) in rounded {
            var pieces: [(top: Int, bottom: Int, id: UUID)] = []
            if let retainedRow, roundedTop <= retainedRow && retainedRow < roundedBottom {
                // A reduced pixel can blend removed content. Preserve the best represented kept row on screen.
                if roundedTop < retainedRow {
                    pieces.append((roundedTop, retainedRow, band.id))
                }
                if retainedRow + 1 < roundedBottom {
                    pieces.append((retainedRow + 1, roundedBottom,
                                   pieces.isEmpty ? band.id : UUID()))
                }
            } else {
                pieces.append((roundedTop, roundedBottom, band.id))
            }
            for piece in pieces {
                guard piece.top < piece.bottom else { continue }
                _ = try mapped.addCutout(top: piece.top, bottom: piece.bottom,
                                          sourceWidth: decoded.image.width, sourceHeight: decoded.image.height,
                                          id: piece.id)
            }
        }
        if let crop = recipe.crop {
            let (left, right) = edges(crop.x, crop.width, full: fullWidth, preview: previewWidth)
            let previewRuns = mapped.cutoutRuns()
            func keptBefore(_ boundary: Int) -> Int {
                boundary - previewRuns.reduce(0) { $0 + max(0, min(boundary, $1.bottom) - $1.top) }
            }
            // Every set Crop captures its source anchors, even when later bands hide an edge.
            let sourceRows = recipe.cropSourceRows!
            let sourceTop = sourceRows.lowerBound
            let sourceBottom = sourceRows.upperBound
            let previewTop = Int((CGFloat(sourceTop) * scaleY).rounded(.down))
            let previewBottom = Int((CGFloat(sourceBottom) * scaleY).rounded(.up))
            let top = keptBefore(previewTop), bottom = keptBefore(previewBottom)
            guard bottom > top else { throw AnnotationFlattener.Failure.contextUnavailable }
            let joinedHeight = mapped.joinedSize(sourceWidth: decoded.image.width,
                                                 sourceHeight: decoded.image.height).height
            mapped.crop = CropRect(fromX: left, fromY: top, toX: right, toY: bottom,
                                   imageWidth: previewWidth, imageHeight: joinedHeight)
        }
        return mapped
    }

    private func finishRecipeRender(_ input: PendingRecipe, outcome: Result<CGImage, any Error>) {
        recipeRender = nil
        recipeRenderValidity = nil
        if input.token == recipeRenderToken {
            switch outcome {
            case .success(let shown):
                let size = input.result.sourcePixelSize
                let joined = input.recipe.joinedSize(sourceWidth: Int(size.width), sourceHeight: Int(size.height))
                let logicalSize = input.recipe.crop.map { CGSize(width: $0.width, height: $0.height) }
                    ?? CGSize(width: joined.width, height: joined.height)
                displayedRecipe = input.recipe
                show(shown, size: logicalSize)
            case .failure(let error):
                // A current recipe that cannot be drawn shows the decoded image at its own size.
                retireCropOverlay()
                displayedRecipe = nil
                recipeRenderFailed(error)
                show(input.result.image, size: input.result.sourcePixelSize)
            }
        }
        if recipeRender == nil, let pending = pendingRecipe {
            pendingRecipe = nil
            startRecipeRender(pending)
        } else if input.token != recipeRenderToken, recipeRender == nil {
            // #1050 audit r3 M4: a cancelled render that ends last leaves the frame on screen current again; a text
            // pass that gave up while it was out is scheduled again from this backdrop.
            publishBackdrop()
        }
    }

    private func show(_ shown: CGImage, size: CGSize) {
        let changedSize = sourceSize != size
        sourceSize = size
        image = NSImage(cgImage: shown, size: NSSize(width: shown.width, height: shown.height))
        decodedFrame = shown
        message = nil
        if changedSize {
            session.beginCanvasImage()
            fit()
        }
        requestDetail()
        previousViewport = bounds.size
        needsDisplay = true
        publishBackdrop()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        publishBackdrop()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        synchronizeViewport()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        synchronizeViewport()
    }

    /// Also used by the App's full-screen handoff; all viewport changes use the same rule.
    public func synchronizeViewport() {
        defer { previousViewport = bounds.size }
        guard sourceSize.width > 0 else { return }
        // A resize during a draft refits the image above the bar; the draft's zoom mode is Fit again.
        if cropBottomReserved { fit(); session.beginCanvasImage() }
        else {
            transform.viewportChanged(source: sourceSize, from: previousViewport, to: bounds.size,
                backingScale: currentBackingScale, mode: session.zoomMode,
                trailingReserve: Double(trailingReserve))
        }
        needsDisplay = true
        requestDetail()
        publishBackdrop()
    }

    public var onCommand: ((CommandID) -> Bool)?
    public var pointerIsOverPanel: (() -> Bool)?
    public var onCanvasFocus: (() -> Void)?
    public var onTab: ((Bool) -> Void)?
    /// Return true only when a press begins in selectable image text.
    public var onTextPress: ((CGPoint) -> Bool)?
    public var onTextDrag: ((CGPoint) -> Void)?
    public var onTextRelease: (() -> Void)?
    public var onTextPointer: ((CGPoint) -> Bool)?
    public var onTextEscape: (() -> Bool)?
    private var textDragActive = false
    private var textTrackingArea: NSTrackingArea?
    public var hasImage: Bool { image != nil }

    public override func becomeFirstResponder() -> Bool {
        let event = window?.currentEvent ?? NSApplication.shared.currentEvent
        // Any key press that moves focus here shows the ring, except Return, Space and keypad Enter,
        // which open an image.
        if let event, event.type == .keyDown, ![36, 49, 76].contains(event.keyCode) {
            showKeyboardFocusRing()
        } else {
            hideKeyboardFocusRing()
        }
        needsDisplay = true
        return true
    }
    public override func resignFirstResponder() -> Bool {
        hideKeyboardFocusRing()
        needsDisplay = true
        return true
    }
    public override var focusRingMaskBounds: NSRect { .zero }
    public override func drawFocusRingMask() {}

    public override func mouseDown(with event: NSEvent) {
        // AppKit can forward a background view's unhandled press to this canvas.
        if let content = window?.contentView, let parent = content.superview,
           content.hitTest(parent.convert(event.locationInWindow, from: nil)) !== self {
            dragPoint = nil
            return
        }
        hideKeyboardFocusRing()
        onCanvasFocus?()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if session.hasCropDraft {
            if cropOverlayIsCurrent, let rect = try? internalCropRect(), let initial = internalCropSelection,
               let operation = ViewerCropOverlay.hit(at: point, selection: rect,
                    image: ViewerCropOverlay.imageRect(frame: backdropFrame)) {
                cropDrag = CropDragState(operation: operation, start: point, initial: initial)
            }
            dragPoint = nil
            return
        }
        textDragActive = onTextPress?(point) == true
        if textDragActive { dragPoint = nil; return }
        let end = transform.imageToView(CGPoint(x: sourceSize.width, y: sourceSize.height))
        let rectangle = CGRect(origin: transform.origin,
            size: CGSize(width: end.x - transform.origin.x, height: end.y - transform.origin.y))
        dragPoint = image != nil && rectangle.contains(point) ? point : nil
    }

    public override func mouseDragged(with event: NSEvent) {
        if cropOverlayIsCurrent, let cropDrag, let delivered {
            let full = delivered.sourcePixelSize
            let size = session.editRecipe.joinedSize(sourceWidth: Int(full.width), sourceHeight: Int(full.height))
            let point = convert(event.locationInWindow, from: nil)
            let rect = ViewerCropOverlay.dragged(cropDrag.initial, operation: cropDrag.operation,
                from: cropDrag.start, to: point, frame: backdropFrame, existing: session.editRecipe.crop,
                orientedSize: CGSize(width: size.width, height: size.height))
            if session.setPendingCrop(fromX: rect.x, fromY: rect.y,
                                      toX: rect.x + rect.width, toY: rect.y + rect.height) {
                updateCropAccessibility()
                needsDisplay = true
                onCropChange?()
            }
            return
        }
        if session.hasCropDraft { return }
        if textDragActive { onTextDrag?(convert(event.locationInWindow, from: nil)); return }
        guard let previous = dragPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        transform.pan(by: CGPoint(x: point.x - previous.x, y: point.y - previous.y),
            source: sourceSize, viewport: bounds.size, snap: session.zoomMode == .actualPixels)
        dragPoint = point
        needsDisplay = true
        publishBackdrop()
    }

    public override func mouseUp(with event: NSEvent) {
        if cropDrag != nil {
            cropDrag = nil
            needsDisplay = true
            return
        }
        if session.hasCropDraft { return }
        if textDragActive { onTextRelease?() }
        textDragActive = false
        dragPoint = nil
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let textTrackingArea { removeTrackingArea(textTrackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseMoved, .cursorUpdate], owner: self)
        addTrackingArea(area)
        textTrackingArea = area
    }

    public override func cursorUpdate(with event: NSEvent) {
        if session.hasCropDraft {
            canvasSetTextCursor = false
            NSCursor.arrow.set()
            return
        }
        if let content = window?.contentView {
            if content.hitTest(event.locationInWindow) !== self {
                if canvasSetTextCursor { NSCursor.arrow.set(); canvasSetTextCursor = false }
                return
            }
        }
        let point = convert(event.locationInWindow, from: nil)
        canvasSetTextCursor = onTextPointer?(point) == true
        (canvasSetTextCursor ? NSCursor.iBeam : NSCursor.arrow).set()
    }

    public override func mouseMoved(with event: NSEvent) { cursorUpdate(with: event) }

    public override func keyDown(with event: NSEvent) {
        if session.hasCropDraft {
            if event.keyCode == 53 { retireCropOverlay(); return }
            // Tab walks canvas, Cancel and Accept (the viewer's own Tab site is `key:viewer-tab` below).
            if event.keyCode == 48 { let reverse = event.modifierFlags.contains(.shift); onTab?(reverse); return }
            guard cropOverlayIsCurrent else { return }
            if event.keyCode == 36 || event.keyCode == 76 {
                // Return and Enter accept only without ⌘, ⌃ or ⌥ (#1050 audit r3 L3).
                if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                    _ = try? confirmInternalCrop(undoManager: window?.undoManager)
                }
                return
            }
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               let selected = internalCropSelection {
                let step = event.modifierFlags.contains(.shift) ? 10 : 1
                let delta: (Int, Int)? = switch event.keyCode {
                case 123: (-step, 0)
                case 124: (step, 0)
                case 125: (0, step)
                case 126: (0, -step)
                default: nil
                }
                if let delta, let delivered {
                    let full = delivered.sourcePixelSize
                    let size = session.editRecipe.joinedSize(sourceWidth: Int(full.width), sourceHeight: Int(full.height))
                    let moved = ViewerCropOverlay.nudged(selected, dx: delta.0, dy: delta.1,
                        frame: backdropFrame, existing: session.editRecipe.crop,
                        orientedSize: CGSize(width: size.width, height: size.height))
                    _ = session.setPendingCrop(fromX: moved.x, fromY: moved.y,
                                               toX: moved.x + moved.width, toY: moved.y + moved.height)
                    updateCropAccessibility()
                    needsDisplay = true
                    onCropChange?()
                }
            }
            return
        }
        if event.keyCode == 53, onTextEscape?() == true { return }
        if event.keyCode == 48 { onTab?(event.modifierFlags.contains(.shift)); return }
        if event.modifierFlags.intersection([.control, .option]).isEmpty,
           let key = event.charactersIgnoringModifiers,
           let id = CommandID.matching(key: key, command: event.modifierFlags.contains(.command)) {
            let handled = id == .previous || id == .next
                ? preservingKeyboardFocusRing { onCommand?(id) == true } : onCommand?(id) == true
            if handled { return }
        }
        super.keyDown(with: event)
    }

    public func apply(_ command: CommandID, from entry: CommandEntry) -> Double? {
        guard image != nil else { return nil }
        switch command {
        case .fit: fit()
        case .actualPixels:
            transform.actualPixels(about: centre)
            transform.bound(source: sourceSize, viewport: bounds.size, snap: true)
        case .zoomIn: transform.zoom(to: transform.zoom * 1.25, about: commandAnchor(from: entry), source: sourceSize, viewport: bounds.size)
        case .zoomOut: transform.zoom(to: transform.zoom / 1.25, about: commandAnchor(from: entry), source: sourceSize, viewport: bounds.size)
        default: return nil
        }
        needsDisplay = true
        requestDetail()
        publishBackdrop()
        return transform.zoom
    }

    private func fit() {
        let viewport = CGSize(width: bounds.width,
                              height: max(1, bounds.height - (cropBottomReserved ? 64 : 0)))
        transform = .fitted(source: sourceSize, viewport: viewport,
                            backingScale: Double(window?.backingScaleFactor ?? 1), trailingReserve: Double(trailingReserve))
    }

    /// Gesture values are testable independently of AppKit's non-constructible magnify event.
    public func magnify(by magnification: Double, at point: CGPoint) {
        guard image != nil else { return }
        transform.zoom(to: transform.zoom * exp(magnification), about: point,
                       source: sourceSize, viewport: bounds.size)
        session.reportCanvasZoom(transform.zoom)
        needsDisplay = true
        requestDetail()
        publishBackdrop()
    }

    private var centre: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    private func commandAnchor(from entry: CommandEntry) -> CGPoint {
        let pointer = window.flatMap { window -> CGPoint? in
            guard window.isVisible else { return nil }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return bounds.contains(point) ? point : nil
        }
        return CommandZoomAnchor.resolve(entry: entry, pointer: pointer,
            pointerOverPanel: pointerIsOverPanel?() ?? false, centre: centre)
    }

    private func requestDetail() {
        guard image != nil, let delivered, sourceSize.width > 0 else { return }
        let backing = window?.backingScaleFactor ?? 1
        let viewport = CGSize(width: max(1, bounds.width - 32) * backing,
                              height: max(1, bounds.height - 32) * backing)
        // The decoder sizes the complete source bitmap, even though geometry now measures the cropped output.
        let original = delivered.sourcePixelSize
        let turned = !session.isAnnotating && !session.editRecipe.orientation.quarterTurns.isMultiple(of: 2)
        let full = turned ? CGSize(width: original.height, height: original.width) : original
        let decodeViewport = CGSize(width: viewport.width * full.width / sourceSize.width,
                                    height: viewport.height * full.height / sourceSize.height)
        onResolutionNeeded?(CanvasDecodePolicy.maximumPixelSize(source: full, viewport: decodeViewport,
                                                                zoom: transform.zoom))
    }

    public override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            DesignColor.canvasBackground.nsColor.setFill()
            bounds.fill()
        }
        if let image {
            let origin = transform.imageToView(.zero)
            let end = transform.imageToView(CGPoint(x: sourceSize.width, y: sourceSize.height))
            let rectangle = NSRect(x: origin.x, y: origin.y, width: end.x - origin.x, height: end.y - origin.y)
            image.draw(in: rectangle, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none])
        }
        if let selected = try? internalCropRect() {
            ViewerCropOverlay.draw(selection: selected,
                image: ViewerCropOverlay.imageRect(frame: backdropFrame), dragging: cropDrag != nil)
        }
        if showsKeyboardFocusRing, window?.firstResponder === self {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                DesignColor.focusRing.nsColor.setStroke()
                let ring = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
                ring.lineWidth = 2
                ring.stroke()
            }
        }
    }
}
