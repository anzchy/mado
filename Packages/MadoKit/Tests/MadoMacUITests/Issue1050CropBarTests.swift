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
}
