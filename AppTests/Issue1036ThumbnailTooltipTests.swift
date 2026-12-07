import AppKit
import Testing
import MadoApplication

private actor Issue1036Clipboard: CaptureClipboardPort {
    func writePNG(_ png: Data) -> Bool { true }
}

private actor Issue1036Trash: CaptureTrashPort {
    func moveToTrash(_ url: URL) throws {}
}

private actor Issue1036Files: CaptureFilePort {
    func writeNewPNG(_ data: Data, named: String) throws -> URL { URL(fileURLWithPath: "/tmp/issue1036/" + named) }
}

private struct Issue1036Screen: CaptureScreenPort {
    func captureCurrentDisplayPNG() async throws -> Data { Data() }
    func capturePNG(request: CaptureRequest) async throws -> Data { Data() }
}

@MainActor private final class Issue1036Scheduler {
    final class Item: CaptureBarTooltipTimer {
        let delay: Double
        let fire: @MainActor () -> Void
        var cancelled = false
        init(_ delay: Double, _ fire: @escaping @MainActor () -> Void) { self.delay = delay; self.fire = fire }
        func cancel() { cancelled = true }
    }
    var items: [Item] = []
    var schedule: CaptureBarTooltipScheduler {
        { [unowned self] delay, fire in
            let item = Item(delay, fire)
            items.append(item)
            return item
        }
    }
    func run() {
        let pending = items.filter { !$0.cancelled }
        items.removeAll()
        for item in pending { item.fire() }
    }
    func runCancelled() {
        let pending = items
        items.removeAll()
        for item in pending { item.fire() }
    }
}

@MainActor private final class Issue1036Presenter: CaptureBarTooltipPresenting {
    var visible: (CaptureBarTooltip.Content, CGPoint)?
    var shows = 0
    func size(for content: CaptureBarTooltip.Content) -> CGSize { CGSize(width: 120, height: 22) }
    func show(_ content: CaptureBarTooltip.Content, at origin: CGPoint) {
        visible = (content, origin)
        shows += 1
    }
    func hide() { visible = nil }
}

@MainActor private final class Issue1036Rig {
    let scheduler = Issue1036Scheduler()
    let presenter = Issue1036Presenter()
    let clock = Date(timeIntervalSinceReferenceDate: 10_000)
    let dragProbe = Issue1036DragProbe()
    var controller: CaptureThumbnailController!
    var root: CaptureThumbnailView!

    init() {
        let state = CaptureThumbnailState(png: Data(), savedURL: nil, clipboard: .copied,
                                          folderDisplay: "Downloads")
        let model = CaptureThumbnailModel(state: state,
                                          session: CaptureSession(screen: Issue1036Screen(), files: Issue1036Files()),
                                          clipboard: Issue1036Clipboard(), trash: Issue1036Trash())
        controller = CaptureThumbnailController(model: model, visibleFrame: NSRect(x: 0, y: 0, width: 1280, height: 800),
                                                now: { [clock] in clock }, localize: { $0 }, startsTimer: false,
                                                decodeImage: { _ in nil }, tooltipPresenter: presenter,
                                                tooltipScheduler: scheduler.schedule,
                                                tooltipVisibleFrames: { [NSRect(x: 0, y: 0, width: 1280, height: 800)] },
                                                beginDrag: { [dragProbe, presenter] _, _, _ in
                                                    dragProbe.starts += 1
                                                    dragProbe.sawTooltip = presenter.visible?.0
                                                })
        root = controller.view as! CaptureThumbnailView
        controller.show()
    }

    func child(_ id: String) -> NSView {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(root).first { $0.accessibilityIdentifier() == id }!
    }

    func point(_ id: String) -> NSPoint {
        let child = child(id)
        return child.convert(NSPoint(x: child.bounds.midX, y: child.bounds.midY), to: root)
    }

    func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
        if type == .mouseEntered || type == .mouseExited {
            return NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                         windowNumber: controller.panel.windowNumber, context: nil, eventNumber: 0,
                                         trackingNumber: 0, userData: nil)!
        }
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                  windowNumber: controller.panel.windowNumber, context: nil, eventNumber: 0,
                                  clickCount: 1, pressure: 1)!
    }

    func enter(_ id: String) { root.mouseEntered(with: event(.mouseEntered, point(id))) }
    func move(_ id: String) { root.mouseMoved(with: event(.mouseMoved, point(id))) }
}

@MainActor private final class Issue1036DragProbe {
    var starts = 0
    var sawTooltip: CaptureBarTooltip.Content?
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036ThumbnailShowsExistingNamesAfterDelay() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    rig.enter("capture.thumbnail.thumb")
    #expect(rig.presenter.visible == nil)
    #expect(rig.scheduler.items.map(\.delay) == [CaptureBarTooltip.showDelay])
    rig.scheduler.run()
    #expect(rig.presenter.visible?.0 == CaptureBarTooltip.Content(name: "Drag to another app", shortcut: nil))
    let thumb = rig.child("capture.thumbnail.thumb")
    let thumbRect = rig.controller.panel.convertToScreen(thumb.convert(thumb.bounds, to: nil))
    #expect(rig.presenter.visible?.1 == CaptureBarTooltip.origin(size: CGSize(width: 120, height: 22),
                                                                 control: thumbRect,
                                                                 visibleFrames: [NSRect(x: 0, y: 0, width: 1280, height: 800)]))
    rig.move("capture.thumbnail.close")
    #expect(rig.presenter.visible == nil)
    rig.scheduler.run()
    #expect(rig.presenter.visible?.0 == CaptureBarTooltip.Content(name: "Close Thumbnail", shortcut: nil))
    #expect(rig.child("capture.thumbnail.close").toolTip == "Close Thumbnail")
    #expect(thumb.toolTip == "Drag to another app")
    #expect(rig.child("capture.thumbnail.close").accessibilityLabel() == "Close Thumbnail")
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036ThumbnailTooltipHidesOnExitPressMoveAndDismiss() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    rig.enter("capture.thumbnail.thumb")
    rig.scheduler.run()
    #expect(rig.presenter.visible != nil)
    rig.root.mouseExited(with: rig.event(.mouseExited, NSPoint(x: -10, y: -10)))
    #expect(rig.presenter.visible == nil)
    rig.enter("capture.thumbnail.thumb")
    rig.root.mouseDown(with: rig.event(.leftMouseDown, rig.point("capture.thumbnail.thumb")))
    rig.scheduler.runCancelled()
    #expect(rig.presenter.visible == nil)
    rig.enter("capture.thumbnail.close")
    rig.scheduler.run()
    #expect(rig.presenter.visible != nil)
    NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: rig.controller.panel)
    #expect(rig.presenter.visible == nil)
    rig.enter("capture.thumbnail.thumb")
    rig.scheduler.run()
    #expect(rig.presenter.visible != nil)
    rig.controller.close()
    #expect(rig.presenter.visible == nil)
    #expect(!rig.controller.isOpen)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036ThumbnailTooltipIsGoneBeforeDragStarts() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    let point = rig.point("capture.thumbnail.thumb")
    rig.root.mouseDown(with: rig.event(.leftMouseDown, point))
    rig.enter("capture.thumbnail.thumb")
    rig.scheduler.run()
    #expect(rig.presenter.visible != nil)
    rig.root.mouseDragged(with: rig.event(.leftMouseDragged, point))
    #expect(rig.dragProbe.starts == 1)
    #expect(rig.dragProbe.sawTooltip == nil)
    #expect(rig.presenter.visible == nil)
    #expect(rig.root.dragOperationMask == .copy)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036Fix1ActionButtonPressHidesShownAndPendingTooltip() {
    for shown in [false, true] {
        let rig = Issue1036Rig()
        defer { rig.controller.close() }
        rig.enter("capture.thumbnail.thumb")
        if shown {
            rig.scheduler.run()
            #expect(rig.presenter.visible != nil)
        } else {
            #expect(rig.scheduler.items.count == 1)
        }
        let button = rig.root.actionButtons[0]
        button.target = nil
        button.action = nil
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: rig.root)
        NSApp.postEvent(rig.event(.leftMouseUp, point), atStart: true)
        button.mouseDown(with: rig.event(.leftMouseDown, point))
        rig.scheduler.runCancelled()
        #expect(rig.presenter.visible == nil, "shown=\(shown)")
        #expect(rig.presenter.shows == (shown ? 1 : 0), "shown=\(shown)")
        #expect(rig.controller.isOpen)
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036Fix1CloseButtonPressHidesWithoutInvokingClose() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    rig.enter("capture.thumbnail.close")
    rig.scheduler.run()
    #expect(rig.presenter.visible?.0.name == "Close Thumbnail")
    let close = rig.child("capture.thumbnail.close") as! NSButton
    close.target = nil
    close.action = nil
    NSApp.postEvent(rig.event(.leftMouseUp, rig.point("capture.thumbnail.close")), atStart: true)
    close.mouseDown(with: rig.event(.leftMouseDown, rig.point("capture.thumbnail.close")))
    #expect(rig.presenter.visible == nil)
    #expect(rig.controller.isOpen)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036Fix1RightClickHidesImageAndButtonTooltips() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    rig.enter("capture.thumbnail.thumb")
    rig.scheduler.run()
    #expect(rig.presenter.visible != nil)
    rig.root.rightMouseDown(with: rig.event(.rightMouseDown, rig.point("capture.thumbnail.thumb")))
    #expect(rig.presenter.visible == nil)

    rig.enter("capture.thumbnail.close")
    rig.scheduler.run()
    #expect(rig.presenter.visible != nil)
    let close = rig.child("capture.thumbnail.close") as! NSButton
    close.target = nil
    close.action = nil
    NSApp.postEvent(rig.event(.rightMouseUp, rig.point("capture.thumbnail.close")), atStart: true)
    close.rightMouseDown(with: rig.event(.rightMouseDown, rig.point("capture.thumbnail.close")))
    #expect(rig.presenter.visible == nil)
    #expect(rig.controller.isOpen)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036Fix1ButtonRightPressHidesBeforeParentCanHandleIt() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    rig.enter("capture.thumbnail.close")
    rig.scheduler.run()
    #expect(rig.presenter.visible?.0.name == "Close Thumbnail")
    let close = rig.child("capture.thumbnail.close") as! NSButton
    let event = rig.event(.rightMouseDown, rig.point("capture.thumbnail.close"))
    close.removeFromSuperview()  // Isolate the button callback; the parent right-click handler must not mask it.
    close.rightMouseDown(with: event)
    #expect(rig.presenter.visible == nil)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036Fix1ViewRemovalCancelsPendingAndShownTooltips() {
    for shown in [false, true] {
        let rig = Issue1036Rig()
        rig.enter("capture.thumbnail.thumb")
        if shown { rig.scheduler.run() }
        #expect(shown ? rig.presenter.visible != nil : rig.scheduler.items.count == 1)
        rig.controller.panel.contentView = NSView()
        rig.scheduler.runCancelled()
        #expect(rig.presenter.visible == nil, "shown=\(shown)")
        #expect(rig.presenter.shows == (shown ? 1 : 0), "shown=\(shown)")
        rig.controller.close()
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036Fix1BothWindowMoveEventsCancelTooltips() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    rig.enter("capture.thumbnail.thumb")
    #expect(rig.scheduler.items.count == 1)
    NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: rig.controller.panel)
    rig.scheduler.runCancelled()
    #expect(rig.presenter.visible == nil)
    #expect(rig.presenter.shows == 0)
    rig.root.mouseExited(with: rig.event(.mouseExited, NSPoint(x: -10, y: -10)))
    rig.enter("capture.thumbnail.thumb")
    rig.scheduler.run()
    #expect(rig.presenter.visible != nil)
    NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: rig.controller.panel)
    #expect(rig.presenter.visible == nil)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036Fix1TrackingAreaDeliversMovementWhileInactive() {
    let rig = Issue1036Rig()
    defer { rig.controller.close() }
    let area = rig.root.trackingAreas.first { $0.rect.contains(rig.point("capture.thumbnail.thumb")) }
    #expect(area != nil)
    #expect(area?.options.contains(.activeAlways) == true)
    #expect(area?.options.contains(.mouseEnteredAndExited) == true)
    #expect(area?.options.contains(.mouseMoved) == true)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036ThumbnailAutoCloseCancelsPendingTooltip() {
    var now = Date(timeIntervalSinceReferenceDate: 10_000)
    let scheduler = Issue1036Scheduler()
    let presenter = Issue1036Presenter()
    let state = CaptureThumbnailState(png: Data(), savedURL: nil, clipboard: .copied, folderDisplay: "Downloads")
    let model = CaptureThumbnailModel(state: state,
                                      session: CaptureSession(screen: Issue1036Screen(), files: Issue1036Files()),
                                      clipboard: Issue1036Clipboard(), trash: Issue1036Trash())
    let controller = CaptureThumbnailController(model: model, visibleFrame: NSRect(x: 0, y: 0, width: 1280, height: 800),
                                                now: { now }, localize: { $0 }, startsTimer: false,
                                                decodeImage: { _ in nil }, tooltipPresenter: presenter,
                                                tooltipScheduler: scheduler.schedule)
    controller.show()
    let root = controller.view as! CaptureThumbnailView
    let thumb = root.subviews.first { $0.accessibilityIdentifier() == "capture.thumbnail.thumb" }!
    let point = thumb.convert(NSPoint(x: thumb.bounds.midX, y: thumb.bounds.midY), to: root)
    let moved = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                  windowNumber: controller.panel.windowNumber, context: nil, eventNumber: 0,
                                  clickCount: 0, pressure: 0)!
    root.mouseMoved(with: moved)
    #expect(scheduler.items.count == 1)
    now += 5
    controller.tick()
    scheduler.runCancelled()
    #expect(!controller.isOpen)
    #expect(presenter.visible == nil)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1036TooltipPanelCannotTakeFocus() {
    let panel = CaptureBarTooltipPanel()
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(!panel.canBecomeKey)
    #expect(!panel.canBecomeMain)
    #expect(panel.ignoresMouseEvents)
}
