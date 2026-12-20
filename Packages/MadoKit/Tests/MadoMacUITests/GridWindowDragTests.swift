import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

/// Records the window drags, zooms and minimizes a press asks for; it never runs them.
@MainActor private final class DragRecordingWindow: NSWindow {
    private(set) var drags: [NSPoint] = []
    private(set) var actions: [String] = []
    /// Reports `.fullScreen` in the style mask without entering full screen (an off-screen window cannot).
    var reportsFullScreen = false
    override var styleMask: NSWindow.StyleMask {
        get { reportsFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
    }
    override func performDrag(with event: NSEvent) { drags.append(event.locationInWindow) }
    override func performZoom(_ sender: Any?) { actions.append("zoom") }
    override func zoom(_ sender: Any?) { actions.append("zoom") }
    override func performMiniaturize(_ sender: Any?) { actions.append("minimize") }
    override func miniaturize(_ sender: Any?) { actions.append("minimize") }
}

/// #1168 (FOLDER-01): the album (folder grid) window keeps the viewer's 28 pt top drag strip.
/// Builds the window the way `CanvasWindowController` does: content subviews in the App's order, then the
/// state host, inspector and chrome raised above the grid shell, then the grid shown through the presentation.
@MainActor private struct GridDragWindow {
    let window: DragRecordingWindow
    let content: ViewerDropView
    let canvas: CanvasView
    let strip: ChromeDragStrip
    let shell: GridShellView
    let grid: GridBrowserView
    let state: ViewerStateHost
    let chrome: ViewerChromeOverlay
    let presentation: GridViewerPresentation

    init(width: CGFloat = 960, height: CGFloat = 640, items: Int = 0) {
        _ = NSApplication.shared
        let session = ViewerSession()
        window = DragRecordingWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.title = "Album"
        content = ViewerDropView(frame: window.contentView!.bounds, acceptsDrop: { true }, onDrop: { _ in })
        content.wantsLayer = true
        canvas = CanvasView(frame: content.bounds, session: session)
        canvas.autoresizingMask = [.width, .height]
        content.addSubview(canvas)
        state = ViewerStateHost(frame: content.bounds, session: session)
        state.autoresizingMask = [.width, .height]
        content.addSubview(state)
        strip = ChromeDragStrip(frame: NSRect(x: 0, y: content.bounds.height - 28, width: content.bounds.width, height: 28))
        strip.autoresizingMask = [.width, .minYMargin]
        content.addSubview(strip)
        let inspector = NSView(frame: InspectorPanelLayout.frame(in: content.bounds, grid: false))
        inspector.isHidden = true
        content.addSubview(inspector)
        chrome = ViewerChromeOverlay(frame: content.bounds, session: session, hidesOnHome: true)
        chrome.autoresizingMask = [.width, .height]
        content.addSubview(chrome)
        shell = GridShellView(frame: NSRect(x: 0, y: 0, width: content.bounds.width, height: content.bounds.height - 28),
                              preferencesStore: InMemoryDisplayPreferencesStore())
        shell.autoresizingMask = [.width, .height]
        shell.isHidden = true
        shell.session = session
        content.addSubview(shell)
        grid = GridBrowserView(frame: NSRect(origin: .zero, size: shell.mainFrame.size))
        grid.autoresizingMask = [.width, .height]
        grid.isHidden = true
        shell.mainContent.addSubview(grid)
        content.addSubview(state, positioned: .above, relativeTo: shell)
        content.addSubview(inspector, positioned: .above, relativeTo: state)
        content.addSubview(chrome, positioned: .above, relativeTo: inspector)
        presentation = GridViewerPresentation(canvas: canvas, chrome: chrome, state: state, grid: grid,
                                              inspector: inspector, shell: shell)
        window.contentView = content
        presentation.showViewer()
        presentation.showGrid(reading: false)
        if items > 0 {
            let folder = URL(fileURLWithPath: "/tmp/i1168-album")
            let rootID = AccessRootID(rawValue: UUID())
            let root = ItemIdentityRoot(id: rootID, url: folder)
            let snapshot = FolderSnapshot(version: .init(rootID: rootID, folder: folder, generation: 1),
                entries: (0..<items).map { FolderEntry(url: folder.appendingPathComponent("\($0).jpg"), root: root) },
                isComplete: true)
            presentation.showCompletedGrid(snapshot, selection: BrowserSelection(), currentItemID: nil, offset: nil)
            GridWindowIdentity.showFolder(folder, in: window)
        }
        presentation.layoutInspector(visible: false)
        window.layoutIfNeeded()
    }

    /// The view a mouse-down at `point` (window coordinates) reaches: the window's frame view hit test.
    func hit(_ point: NSPoint) -> NSView? { content.superview?.hitTest(point) }
    /// Presses `point` the way the window delivers it to the hit view. No event is posted: a queued event stops the
    /// test runner's main run loop, and no view on these paths tracks the mouse after its press.
    func press(_ point: NSPoint, clicks: Int = 1) {
        hit(point)?.mouseDown(with: Self.down(point, window: window, clicks: clicks))
    }
    static func down(_ point: NSPoint, window: NSWindow, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    /// Whether a visible view under `point` (window coordinates) keeps the title band at `point` out of the window
    /// server's drag. AppKit asks each view under the title bar for `_opaqueRectForWindowMoveWhenInTitlebar`; it has
    /// no public form (#1168 diagnosis, 2026-12-20: the viewer's canvas answers its bounds, the grid's views zero).
    /// The caller resolves `selector` with `#require`, so an AppKit without it fails one test instead of crashing.
    func titleBandBlocksServerDrag(at point: NSPoint, selector: Selector) -> Bool {
        typealias Rect = @convention(c) (AnyObject, Selector) -> NSRect
        func blocks(_ view: NSView) -> Bool {
            guard !view.isHidden, view.convert(view.bounds, to: nil).contains(point) else { return false }
            let imp = unsafeBitCast(class_getMethodImplementation(type(of: view), selector), to: Rect.self)
            if view.convert(imp(view, selector), to: nil).contains(point) { return true }
            return view.subviews.contains(where: blocks)
        }
        return blocks(content)
    }
    func close() { window.close() }
}

/// Runs `body` with title-bar defaults set in the process's argument domain, which `UserDefaults` reads before the
/// user's global domain, so the host's own setting never decides the expectation. The strip reads the setting as a
/// string, so a non-string value reads exactly as a missing key does.
@MainActor private func withTitlebarDefaults(_ settings: [String: Any], _ body: () throws -> Void) rethrows {
    let defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
    let saved = defaults.volatileDomain(forName: domain)
    defaults.setVolatileDomain(saved.merging(settings) { $1 }, forName: domain)
    defer { defaults.setVolatileDomain(saved, forName: domain) }
    try body()
}

private let sizes: [(CGFloat, CGFloat)] = [(960, 640), (480, 360), (1440, 900)]
/// Plain strip points clear of the traffic lights, the folder proxy icon and the title.
@MainActor private func stripPoints(_ fixture: GridDragWindow) -> [NSPoint] {
    let bounds = fixture.content.bounds
    return [NSPoint(x: bounds.width * 0.5, y: bounds.maxY - 14), NSPoint(x: bounds.width - 40, y: bounds.maxY - 14)]
}

/// One at a time: the fixtures share the app and its key window.
@MainActor @Suite(.serialized) struct Issue1168GridWindowDragTests {
    /// The cause: under the title bar, the viewer's canvas keeps the strip out of the window server's drag, so AppKit
    /// moves the window from a strip press in-app; the grid hides the canvas, the band falls to the server-side drag,
    /// and on device that did not move the window. The strip itself keeps the band out, in the grid and the viewer.
    @Test(.timeLimit(.minutes(2))) func issue1168GridStripStaysOutOfServerDrag() throws {
        let name = "_opaqueRectForWindowMoveWhenInTitlebar"
        let selector = try #require(NSView.instancesRespond(to: NSSelectorFromString(name)) ? NSSelectorFromString(name)
                                                                                         : nil, "AppKit answers \(name)")
        // One size per mode: the band's rule does not depend on the window size (the press test covers sizes).
        for grid in [true, false] {
            let fixture = GridDragWindow(items: grid ? 40 : 0)
            defer { fixture.close() }
            if !grid { fixture.presentation.showViewer() }
            for lights in [true, false] {
                ChromeTitlebarPolicy.apply(to: fixture.window, visible: lights, fullScreen: false)
                for point in stripPoints(fixture) {
                    #expect(fixture.titleBandBlocksServerDrag(at: point, selector: selector),
                            "\(grid ? "grid" : "viewer") lights=\(lights) \(point)")
                }
            }
        }
    }

    /// A strip press starts the window drag itself, in the grid and the viewer, at every size, lights shown or hidden.
    @Test(.timeLimit(.minutes(2))) func issue1168GridTopStripPressStartsWindowDrag() {
        for (width, height) in sizes {
            for lights in [true, false] {
                for grid in [true, false] {
                    let fixture = GridDragWindow(width: width, height: height, items: grid ? 40 : 0)
                    defer { fixture.close() }
                    if !grid { fixture.presentation.showViewer() }
                    ChromeTitlebarPolicy.apply(to: fixture.window, visible: lights, fullScreen: false)
                    #expect(fixture.grid.isHidden != grid && fixture.shell.isHidden != grid)
                    for point in stripPoints(fixture) {
                        let label = "\(grid ? "grid" : "viewer") \(width)x\(height) lights=\(lights) \(point)"
                        guard let hit = fixture.hit(point) else { Issue.record("no hit \(label)"); continue }
                        let inStrip = hit === fixture.strip || hit.isDescendant(of: fixture.strip)
                        #expect(inStrip, "strip is hit \(label)")
                        // An inactive window moves from its first press, as a title bar does.
                        let firstMouse = hit.acceptsFirstMouse(for: GridDragWindow.down(point, window: fixture.window))
                        #expect(firstMouse, "first press \(label)")
                        let before = fixture.window.drags.count
                        fixture.press(point)
                        let drags = fixture.window.drags.count - before, last = fixture.window.drags.last
                        let actions = fixture.window.actions
                        #expect(drags == 1, "press starts one window drag \(label)")
                        #expect(last == point, "drag starts at the press \(label)")
                        #expect(actions.isEmpty, "a single press neither zooms nor minimizes \(label)")
                    }
                }
            }
        }
    }

    /// A double-click on the strip does what the system's title-bar double-click setting says, as the title bar does
    /// (Desktop & Dock › Double-click a window's title bar to). Every value is set in the argument domain, so the host's
    /// own setting never decides the expectation. On macOS 26.4 AppKit registers `Maximize` when the key is missing and ignores the legacy
    /// `AppleMiniaturizeOnDoubleClick` (#1168 fix round 1 probe of `+[NSWindow _shouldZoomOnDoubleClick]`).
    @Test(.timeLimit(.minutes(2))) func issue1168StripDoubleClickFollowsTitlebarSetting() {
        let key = "AppleActionOnDoubleClick"
        let cases: [(String, [String: Any], [String])] = [
            ("Maximize", [key: "Maximize"], ["zoom"]),
            ("Minimize", [key: "Minimize"], ["minimize"]),
            ("None", [key: "None"], []),
            ("missing key (no string value)", [key: 0], ["zoom"]),
            ("unknown value", [key: "Tile"], ["zoom"]),
            ("legacy minimize only", [key: 0, "AppleMiniaturizeOnDoubleClick": true], ["zoom"]),
        ]
        for (name, settings, expected) in cases {
            let fixture = GridDragWindow(items: 40)
            defer { fixture.close() }
            ChromeTitlebarPolicy.apply(to: fixture.window, visible: true, fullScreen: false)
            let point = stripPoints(fixture)[0], frame = fixture.window.frame
            withTitlebarDefaults(settings) {
                fixture.press(point, clicks: 1)
                fixture.press(point, clicks: 2)
            }
            let actions = fixture.window.actions, drags = fixture.window.drags.count
            #expect(actions == expected, "\(name)")
            #expect(drags == 1, "\(name): only the first press drags")
            #expect(fixture.window.frame == frame, "\(name): the window is not filled")
        }
    }

    /// `Fill` fills the screen's visible frame, not zoom's standard frame. On a window that already fills it, a
    /// double-click leaves it filled, as AppKit's own title-bar fill does (#1168 fix round 1 probe, macOS 26.4).
    @Test(.timeLimit(.minutes(2))) func issue1168StripDoubleClickFillsVisibleFrame() throws {
        let fixture = GridDragWindow(items: 40)
        defer { fixture.close() }
        let main = try #require(NSScreen.main, "a screen to fill")
        let start = NSRect(x: main.visibleFrame.minX + 40, y: main.visibleFrame.minY + 40, width: 700, height: 500)
        fixture.window.setFrame(start, display: false)
        let screen = try #require(fixture.window.screen)
        ChromeTitlebarPolicy.apply(to: fixture.window, visible: true, fullScreen: false)
        withTitlebarDefaults(["AppleActionOnDoubleClick": "Fill"]) { fixture.press(stripPoints(fixture)[0], clicks: 2) }
        #expect(fixture.window.frame == screen.visibleFrame, "Fill fills the visible frame")
        #expect(fixture.window.actions.isEmpty, "Fill is not zoom")
        withTitlebarDefaults(["AppleActionOnDoubleClick": "Fill"]) { fixture.press(stripPoints(fixture)[0], clicks: 2) }
        #expect(fixture.window.frame == screen.visibleFrame, "a filled window stays filled")
        #expect(fixture.window.actions.isEmpty)
        #expect(fixture.window.drags.isEmpty)
    }

    /// In full screen the strip is image area, not a title bar: a press or a double-click there does nothing
    /// window-level, in the grid and the viewer.
    @Test(.timeLimit(.minutes(2))) func issue1168StripIgnoresPressesInFullScreen() {
        for grid in [true, false] {
            let fixture = GridDragWindow(items: grid ? 40 : 0)
            defer { fixture.close() }
            if !grid { fixture.presentation.showViewer() }
            ChromeTitlebarPolicy.apply(to: fixture.window, visible: true, fullScreen: true)
            fixture.window.reportsFullScreen = true
            let point = stripPoints(fixture)[0], frame = fixture.window.frame
            fixture.press(point, clicks: 1)
            fixture.press(point, clicks: 2)
            let drags = fixture.window.drags, actions = fixture.window.actions
            #expect(drags.isEmpty, "\(grid ? "grid" : "viewer"): no window drag in full screen")
            #expect(actions.isEmpty, "\(grid ? "grid" : "viewer"): no zoom or minimize in full screen")
            #expect(fixture.window.frame == frame)
        }
    }

    /// The strip's drag never reaches the grid's own controls: each receives its press, and no control moves the window.
    @Test(.timeLimit(.minutes(2))) func issue1168GridControlsNeverMoveWindow() throws {
        let fixture = GridDragWindow(items: 40)
        defer { fixture.close() }
        ChromeTitlebarPolicy.apply(to: fixture.window, visible: true, fullScreen: false)
        fixture.content.superview?.layoutSubtreeIfNeeded()
        let collection = fixture.grid.collectionView
        collection.layoutSubtreeIfNeeded()
        let item = try #require(collection.item(at: IndexPath(item: 0, section: 0)))
        let shell = fixture.shell
        let controls: [(String, NSView)] = [
            ("search", shell.searchField), ("sidebar toggle", shell.toggleButton), ("sort", shell.sortButton),
            ("info", shell.infoButton), ("display", shell.displayButton), ("favorites", shell.favoritesButton),
            ("recents", shell.recentsButton)]
        for (name, view) in controls where !view.isHiddenOrHasHiddenAncestor {
            let centre = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            let hit = try #require(fixture.hit(centre), "\(name) is hit")
            #expect(hit === view || hit.isDescendant(of: view), "\(name) receives its press, not \(type(of: hit))")
            #expect(!hit.mouseDownCanMoveWindow, "\(name) never moves the window")
        }
        // A thumbnail's surface hands its press to the collection view, which selects and drags items out.
        let thumbnail = item.view.convert(NSPoint(x: item.view.bounds.midX, y: item.view.bounds.midY), to: nil)
        let hit = try #require(fixture.hit(thumbnail))
        #expect(hit === collection || hit.isDescendant(of: collection), "thumbnail press stays in the grid")
        #expect(!(hit === fixture.strip || hit.isDescendant(of: fixture.strip)))
    }

    /// A strip press keeps the search field's focus in the grid and the canvas's in the viewer. The press goes through
    /// `NSWindow.sendEvent`, which moves focus to the view a press reaches when that view accepts first responder; a
    /// view that accepts and then refuses leaves the window itself focused. The window is ordered in, still off every
    /// screen: a window that was never ordered in drops mouse-downs in `sendEvent`.
    @Test(.timeLimit(.minutes(2))) func issue1168StripPressKeepsFocus() throws {
        for grid in [true, false] {
            let fixture = GridDragWindow(items: grid ? 40 : 0)
            defer { fixture.close() }
            if !grid { fixture.presentation.showViewer() }
            fixture.window.orderFrontRegardless()
            let focus: NSView = grid ? fixture.shell.searchField : fixture.canvas
            for lights in [true, false] {
                ChromeTitlebarPolicy.apply(to: fixture.window, visible: lights, fullScreen: false)
                let label = "\(grid ? "grid search field" : "viewer canvas") lights=\(lights)"
                try #require(fixture.window.makeFirstResponder(focus), "\(label) takes focus")
                let before = try #require(fixture.window.firstResponder)
                #expect(before !== fixture.window, "\(label) is focused, not the window")
                for point in stripPoints(fixture) {
                    let drags = fixture.window.drags.count
                    fixture.window.sendEvent(GridDragWindow.down(point, window: fixture.window))
                    #expect(fixture.window.drags.count == drags + 1, "\(label) \(point): the press reached the strip")
                    #expect(fixture.window.firstResponder === before, "\(label) \(point): focus kept")
                }
            }
        }
    }

    /// The title-band blocker is invisible to the user: it takes no focus, no Tab stop and no VoiceOver stop, and a
    /// press that reaches it anyway still drags the window through the strip. The strip is code-built only.
    @Test(.timeLimit(.minutes(2))) func issue1168BlockerNeverTakesFocusAndForwardsPresses() throws {
        let fixture = GridDragWindow(items: 40)
        defer { fixture.close() }
        let blocker = try #require(fixture.strip.subviews.first, "the strip carries its title-band blocker")
        let takesFocus = blocker.becomeFirstResponder(), keyView = blocker.canBecomeKeyView
        let element = blocker.isAccessibilityElement(), moves = blocker.mouseDownCanMoveWindow
        #expect(!takesFocus && !keyView && !element && !moves)
        let point = stripPoints(fixture)[0]
        blocker.mouseDown(with: GridDragWindow.down(point, window: fixture.window))
        let drags = fixture.window.drags
        #expect(drags == [point], "a forwarded press drags the window once")
        let archive = NSKeyedArchiver(requiringSecureCoding: false)
        let decoded = ChromeDragStrip(coder: archive)
        #expect(decoded == nil)
    }
}
