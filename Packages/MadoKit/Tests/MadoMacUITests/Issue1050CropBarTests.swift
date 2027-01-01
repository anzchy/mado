import AppKit
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

@MainActor private func cropBarEvent(_ code: UInt16, shift: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: 0,
        context: nil, characters: code == 48 ? "\t" : code == 53 ? "\u{1b}" : code == 0 ? "a" : "\r",
        charactersIgnoringModifiers: code == 48 ? "\t" : code == 53 ? "\u{1b}" : code == 0 ? "a" : "\r",
        isARepeat: false, keyCode: code))
}

@Suite(.serialized) struct Issue1050CropBarTests {
    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1050CropBarNativeLayoutActionsAndKeyboard() throws {
        _ = NSApplication.shared
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 360))
        let bar = ViewerCropBar(frame: root.bounds)
        root.addSubview(bar)
        bar.pixelSize = CGSize(width: 12000, height: 12000)
        bar.layoutSubtreeIfNeeded()
        let glass = try #require(bar.subviews.first { $0 is NSVisualEffectView })
        let cancel = try #require(bar.cancelKeyView as? NSButton)
        let accept = try #require(bar.acceptKeyView as? NSButton)
        #expect(glass.frame.minY == 14 && glass.layer?.cornerRadius == 10)
        #expect(cancel.frame.height == 28 && accept.frame.height == 28)
        #expect(cancel.frame.maxX + 6 == accept.frame.minX)
        #expect(cancel.acceptsFirstResponder && accept.acceptsFirstResponder)
        #expect(bar.hitTest(NSPoint(x: 0, y: 0)) == nil)
        #expect(bar.hitTest(NSPoint(x: glass.frame.midX, y: glass.frame.midY)) != nil)
        #expect(bar.cancelKeyView === cancel && bar.acceptKeyView === accept)
        var cancels = 0, accepts = 0, tabs: [Bool] = []
        bar.onCancel = { cancels += 1 }
        bar.onAccept = { accepts += 1 }
        bar.onTab = { tabs.append($0) }
        cancel.performClick(nil)
        accept.performClick(nil)
        cancel.keyDown(with: try cropBarEvent(53))
        accept.keyDown(with: try cropBarEvent(53))
        cancel.keyDown(with: try cropBarEvent(36))
        accept.keyDown(with: try cropBarEvent(76))
        cancel.keyDown(with: try cropBarEvent(49))
        accept.keyDown(with: try cropBarEvent(49))
        cancel.keyDown(with: try cropBarEvent(48))
        accept.keyDown(with: try cropBarEvent(48, shift: true))
        cancel.keyDown(with: try cropBarEvent(0))
        #expect(cancels == 5 && accepts == 3 && tabs == [false, true])
        bar.pixelSize = CGSize(width: 12000, height: 12000)
        bar.pixelSize = nil
        bar.layoutSubtreeIfNeeded()
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.viewDidChangeEffectiveAppearance()
        bar.pixelSize = CGSize(width: 12000, height: 12000)
        bar.setFrameSize(NSSize(width: 238, height: 360))
        bar.layoutSubtreeIfNeeded()
        #expect(glass.frame.minX >= 0 && glass.frame.maxX <= bar.bounds.maxX)
        bar.setFrameSize(NSSize(width: 440, height: 360))
        bar.layoutSubtreeIfNeeded()
        #expect(glass.frame.minX > 0 && glass.frame.maxX < bar.bounds.maxX)
    }

    /// Narrow bar: the design's font sizes always; first the padding tightens, then the size and separator go
    /// (the size stays with accessibility); Cancel and Accept stay whole. Widths come from the bar's own layout.
    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1050CropBarNarrowKeepsFontsThenTightensThenDropsSize() throws {
        _ = NSApplication.shared
        for (cancelTitle, acceptTitle) in [("取消", "确认"), ("Cancel", "Accept")] {
            func bar(width: CGFloat) -> ViewerCropBar {
                let bar = ViewerCropBar(frame: NSRect(x: 0, y: 0, width: width, height: 360)) {
                    $0 == "Cancel" ? cancelTitle : $0 == "Accept" ? acceptTitle : $0
                }
                bar.pixelSize = CGSize(width: 12000, height: 12000)
                bar.layoutSubtreeIfNeeded()
                return bar
            }
            func parts(_ bar: ViewerCropBar) throws -> (NSView, NSTextField, NSView, NSButton, NSButton) {
                let glass = try #require(bar.subviews.first { $0 is NSVisualEffectView })
                let size = try #require(bar.subviews.first {
                    $0.accessibilityIdentifier() == "viewer.crop.size" } as? NSTextField)
                let separator = try #require(bar.subviews.first {
                    !($0 is NSVisualEffectView) && !($0 is NSTextField) && !($0 is NSButton) })
                return (glass, size, separator, try #require(bar.cancelKeyView as? NSButton),
                        try #require(bar.acceptKeyView as? NSButton))
            }
            func textWidth(_ text: String, _ font: NSFont?) -> CGFloat {
                ceil((text as NSString).size(withAttributes: [.font: font!]).width)
            }
            func expectRules(_ bar: ViewerCropBar, _ label: String) throws {
                let (glass, size, _, cancel, accept) = try parts(bar)
                #expect(size.font?.pointSize == 12, "\(label): size font 12 pt")
                #expect(cancel.font?.pointSize == 13 && accept.font?.pointSize == 13, "\(label): buttons 13 pt")
                for button in [cancel, accept] {
                    #expect(button.frame.width >= textWidth(button.title, button.font), "\(label): \(button.title) whole")
                    #expect(glass.frame.contains(button.frame), "\(label): \(button.title) inside the bar")
                    #expect(button.frame.height == 28)
                }
                #expect(accept.frame.minX - cancel.frame.maxX == 6, "\(label): gap 6")
                #expect(glass.frame.minX >= 0 && glass.frame.maxX <= bar.bounds.maxX, "\(label): bar inside")
                #expect(bar.accessibilityValue() as? String == "12000 × 12000", "\(label): size spoken")
                if !size.isHidden {
                    #expect(size.frame.width >= textWidth(size.stringValue, size.font), "\(label): size whole")
                }
            }
            // Natural layout (variant A): padding 6 × 8, size at least 96 wide with 6 each side, buttons 12 each side.
            let wide = bar(width: 440)
            try expectRules(wide, "\(cancelTitle) 440")
            let (wideGlass, wideSize, wideSeparator, wideCancel, wideAccept) = try parts(wide)
            #expect(!wideSize.isHidden && !wideSeparator.isHidden)
            #expect(wideSize.frame.minX - wideGlass.frame.minX == 8)
            #expect(wideSize.frame.width == max(96, textWidth(wideSize.stringValue, wideSize.font) + 12))
            #expect(wideGlass.frame.maxX - wideAccept.frame.maxX == 8)
            #expect(wideCancel.frame.width == textWidth(wideCancel.title, wideCancel.font) + 24)
            // One point too narrow for the natural bar and its side margins: tighter padding, nothing left out.
            let margins = 2 * ViewerCropBar.bottomInset
            let snug = bar(width: wideGlass.frame.width + margins - 1)
            try expectRules(snug, "\(cancelTitle) snug")
            let (snugGlass, snugSize, snugSeparator, _, _) = try parts(snug)
            #expect(!snugSize.isHidden && !snugSeparator.isHidden, "\(cancelTitle): size kept while padding gives")
            #expect(snugGlass.frame.width < wideGlass.frame.width)
            #expect(snugSize.frame.minX - snugGlass.frame.minX < 8)
            // One point too narrow for the tight bar with the size: size and separator go, buttons stay whole.
            let bare = bar(width: snugGlass.frame.width + margins - 1)
            try expectRules(bare, "\(cancelTitle) without size")
            let (_, bareSize, bareSeparator, _, _) = try parts(bare)
            #expect(bareSize.isHidden && bareSeparator.isHidden, "\(cancelTitle): size left out")
            // The narrowest viewer the window allows (content minimum 238 pt): every rule holds.
            try expectRules(bar(width: 238), "\(cancelTitle) 238")
        }
    }

    /// L3: Return accepts only without ⌘, ⌃ or ⌥ (⇧ is allowed), on a focused button and on the canvas.
    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1050CropBarReturnIgnoresCommandControlOption() async throws {
        _ = NSApplication.shared
        let bar = ViewerCropBar(frame: NSRect(x: 0, y: 0, width: 440, height: 360))
        var accepts = 0, cancels = 0
        bar.onAccept = { accepts += 1 }
        bar.onCancel = { cancels += 1 }
        let accept = try #require(bar.acceptKeyView as? NSButton)
        let cancel = try #require(bar.cancelKeyView as? NSButton)
        func returnKey(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        }
        for flags in [NSEvent.ModifierFlags.command, .control, .option] {
            accept.keyDown(with: try returnKey(flags))
            cancel.keyDown(with: try returnKey(flags))
        }
        #expect(accepts == 0 && cancels == 0)
        accept.keyDown(with: try returnKey(.shift))
        #expect(accepts == 1)

        let scene = StatesScene(width: 400)
        defer { scene.window.close() }
        await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: StatesPipeline(), leases: StatesLeases())?.value
        let bytes = Data(repeating: 255, count: 40 * 30 * 4)
        let image = try #require(CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 40 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 40, height: 30),
                                          formatIdentifier: "public.png"))
        #expect(try scene.canvas.beginInternalCrop())
        let frame = scene.canvas.backdropFrame
        #expect(try scene.canvas.selectInternalCrop(from: frame.transform.imageToView(CGPoint(x: 10, y: 10)),
                                                    to: frame.transform.imageToView(CGPoint(x: 30, y: 20))))
        for flags in [NSEvent.ModifierFlags.command, .control, .option] {
            scene.canvas.keyDown(with: try returnKey(flags))
            #expect(scene.session.hasCropDraft, "Return with \(flags.rawValue) keeps the draft")
        }
        #expect(scene.session.editRecipe.crop == nil)
        scene.canvas.keyDown(with: try returnKey(.shift))
        #expect(!scene.session.hasCropDraft && scene.session.editRecipe.crop != nil)
    }

    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1050CropBarLocalizedAndCoderConstruction() throws {
        _ = NSApplication.shared
        let bar = ViewerCropBar(frame: NSRect(x: 0, y: 0, width: 440, height: 360)) {
            $0 == "Cancel" ? "取消" : $0 == "Accept" ? "确认" : $0
        }
        bar.layoutSubtreeIfNeeded()
        #expect((bar.cancelKeyView as? NSButton)?.title == "取消")
        #expect((bar.acceptKeyView as? NSButton)?.title == "确认")
        let archive = try NSKeyedArchiver.archivedData(withRootObject: bar, requiringSecureCoding: false)
        let decoded = try #require(NSKeyedUnarchiver.unarchiveTopLevelObjectWithData(archive) as? ViewerCropBar)
        decoded.layoutSubtreeIfNeeded()
        #expect(decoded.cancelKeyView is NSButton && decoded.acceptKeyView is NSButton)
    }

    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1050CropBarCropReserveAndChromeVisibility() async throws {
        let scene = StatesScene(width: 400)
        defer { scene.window.close() }
        let pipeline = StatesPipeline(), leases = StatesLeases()
        await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: pipeline, leases: leases)?.value
        let bytes = Data(repeating: 255, count: 40 * 30 * 4)
        let image = try #require(CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 40 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 40, height: 30),
                                          formatIdentifier: "public.png"))
        let before = scene.canvas.backdropFrame.transform
        #expect(try scene.canvas.beginInternalCrop(reserveBottom: true))
        let reserved = scene.canvas.backdropFrame.transform
        #expect(reserved.imageToView(CGPoint(x: 40, y: 30)).y < scene.canvas.bounds.height - 64)
        scene.chrome.setCropDraft(true)
        #expect(scene.chrome.groups.allSatisfy { $0.isHidden })
        scene.chrome.setCropDraft(true)
        try scene.canvas.cancelInternalCrop()
        scene.chrome.setCropDraft(false)
        #expect(scene.chrome.groups.allSatisfy { !$0.isHidden })
        #expect(scene.canvas.backdropFrame.transform.origin == before.origin)
        #expect(scene.canvas.backdropFrame.transform.zoom == before.zoom)
    }

    /// Audit r1 (gpt F1): Cancel after a resize during the draft gives the zoom mode from before the draft and the
    /// transform the same resize gives with no draft; the resized draft itself is fitted.
    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1050CropBarCancelAfterResizeReplaysTheZoomFromBefore() async throws {
        let scene = StatesScene(width: 400)
        defer { scene.window.close() }
        let pipeline = StatesPipeline(), leases = StatesLeases()
        await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: pipeline, leases: leases)?.value
        let bytes = Data(repeating: 255, count: 40 * 30 * 4)
        let image = try #require(CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 40 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 40, height: 30),
                                          formatIdentifier: "public.png"))
        let wide = scene.canvas.frame.size, narrow = NSSize(width: wide.width - 80, height: wide.height - 60)
        func start() {
            _ = scene.canvas.apply(.fit, from: .menu)
            scene.canvas.magnify(by: 0.5, at: CGPoint(x: 90, y: 70))
        }
        start()
        let mode = scene.session.zoomMode
        scene.canvas.setFrameSize(narrow)
        let expected = scene.canvas.backdropFrame.transform
        scene.canvas.setFrameSize(wide)
        start()
        #expect(scene.session.zoomMode == mode)
        #expect(try scene.canvas.beginInternalCrop(reserveBottom: true))
        scene.canvas.magnify(by: 0.3, at: CGPoint(x: 120, y: 60))
        scene.canvas.setFrameSize(narrow)
        #expect(scene.session.zoomMode == .fit, "the resized draft is fitted")
        try scene.canvas.cancelInternalCrop()
        #expect(scene.session.zoomMode == mode)
        #expect(scene.canvas.backdropFrame.transform.zoom == expected.zoom)
        #expect(scene.canvas.backdropFrame.transform.origin == expected.origin)
    }

    /// Item 1: Crop… is offered only when a box can really open: an editable image is the current frame, the
    /// viewer is viewing, and no draft is open already.
    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1050CropBarCanBeginOnlyOnTheCurrentEditableFrame() async throws {
        let scene = StatesScene(width: 400)
        defer { scene.window.close() }
        #expect(!scene.canvas.canBeginInternalCrop, "no image yet")
        await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: StatesPipeline(), leases: StatesLeases())?.value
        let bytes = Data(repeating: 255, count: 40 * 30 * 4)
        let image = try #require(CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 40 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 40, height: 30),
                                          formatIdentifier: "com.compuserve.gif"))
        #expect(!scene.canvas.canBeginInternalCrop, "a GIF cannot be cropped")
        scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 40, height: 30),
                                          formatIdentifier: "public.png"))
        #expect(scene.canvas.canBeginInternalCrop)
        #expect(try scene.canvas.beginInternalCrop())
        #expect(!scene.canvas.canBeginInternalCrop, "a draft is already open")
        try scene.canvas.cancelInternalCrop()
        #expect(scene.canvas.canBeginInternalCrop)
    }
}
