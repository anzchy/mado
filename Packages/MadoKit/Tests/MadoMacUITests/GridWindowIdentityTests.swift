import AppKit
import Foundation
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

@Test(.timeLimit(.minutes(2))) @MainActor func gridWindowIdentityRestoresFolderAfterSuccessfulOrFailedPreview() {
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath: "/tmp/mado-grid-folder", isDirectory: true)
    let image = folder.appendingPathComponent("A.jpg")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
        styleMask: [.titled], backing: .buffered, defer: false)
    for previousTitle in ["A.jpg", "Mado"] {
        window.title = previousTitle
        window.representedURL = image
        GridWindowIdentity.showFolder(folder, in: window)
        #expect(window.title == "mado-grid-folder")
        #expect(window.representedURL == folder)
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor func nativeGridEntryRetiresCanvasInspectorAndDocumentTogether() throws {
    _ = NSApplication.shared
    let session = ViewerSession()
    let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), session: session)
    let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8,
        bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let bitmap = try #require(context.makeImage())
    let image = DecodedImage(image: bitmap, sourcePixelSize: CGSize(width: 4, height: 4),
        revision: FileRevision(byteCount: 64, modificationDate: nil), itemID: .ephemeral(UUID()))
    canvas.install(image)
    #expect(canvas.hasImage)
    session.setInspectorVisible(true)
    session.updateFocus(.textInput)
    let old = URL(fileURLWithPath: "/tmp/old-A.jpg")
    let folder = URL(fileURLWithPath: "/tmp/new-B", isDirectory: true)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.title = old.lastPathComponent
    window.representedURL = old
    GridWindowIdentity.enterFolder(folder, session: session, canvas: canvas, window: window)
    #expect(!canvas.hasImage)
    #expect(session.mode == .browsing)
    #expect(!session.inspectorFocus.isVisible && session.inspectorFocus.focus == .canvas)
    #expect(window.title == "new-B" && window.representedURL == folder)
}

/// #600, owner option A (2026-12-18): a folder reached through a symlink shows its real folder as the title-bar proxy
/// (`representedURL`) and keeps the link's name as the title; a direct folder keeps the URL it was given.
@Test(.timeLimit(.minutes(2))) @MainActor func gridWindowIdentityProxiesSymlinkedFolderToItsRealFolder() throws {
    _ = NSApplication.shared
    let fm = FileManager.default
    let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("grid-identity-600-\(UUID())")
    defer { try? fm.removeItem(at: base) }
    let actual = base.appendingPathComponent("actual", isDirectory: true)
    try fm.createDirectory(at: actual, withIntermediateDirectories: true)
    let link = base.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: actual)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
        styleMask: [.titled], backing: .buffered, defer: false)
    let kinds: [(String, URL)] = [("symlink", link),
        ("symlink (directory URL)", base.appendingPathComponent("link", isDirectory: true))]
    for (kind, input) in kinds {
        window.representedURL = nil
        GridWindowIdentity.showFolder(input, in: window)
        #expect(window.representedURL?.standardizedFileURL.path == actual.path, "\(kind): proxy must be the real folder")
        #expect(window.title == "link", "\(kind): title keeps the link's name")
    }
    // Direct: the given URL itself, unchanged. i600-audfix1 L6: `actual` resolves to a URL equal to itself, so it
    // cannot tell "keeps the given URL" from "always uses the resolved one"; `<base>/../<base name>/actual` names the
    // same folder (same last component) in a different text, so only the given URL itself passes.
    let direct = URL(fileURLWithPath: base.path + "/../" + base.lastPathComponent + "/actual", isDirectory: true)
    #expect(direct.absoluteString != actual.absoluteString, "fixture: the direct input must differ in text")
    window.representedURL = nil
    GridWindowIdentity.showFolder(direct, in: window)
    #expect(window.representedURL?.absoluteString == direct.absoluteString, "direct: proxy is the given URL")
    #expect(window.title == "actual", "direct: title")
    // A caller that already holds the canonical folder passes it; it is used as is, not resolved again.
    let held = URL(fileURLWithPath: "/held/canonical-600", isDirectory: true)
    GridWindowIdentity.showFolder(link, in: window, realFolder: held)
    #expect(window.representedURL == held, "symlink with realFolder: proxy is the folder the caller passed")
    #expect(window.title == "link", "symlink with realFolder: title")
    // When the held canonical folder names the same path, a direct folder still keeps its own URL.
    GridWindowIdentity.showFolder(direct, in: window, realFolder: URL(fileURLWithPath: actual.path))
    #expect(window.representedURL?.absoluteString == direct.absoluteString, "direct with realFolder: proxy is the given URL")
}

/// #600 option A through `enterFolder`: the first identity of a symlinked folder already points at the real folder.
@Test(.timeLimit(.minutes(2))) @MainActor func gridEntryProxiesSymlinkedFolderToItsRealFolder() throws {
    _ = NSApplication.shared
    let fm = FileManager.default
    let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("grid-entry-600-\(UUID())")
    defer { try? fm.removeItem(at: base) }
    let actual = base.appendingPathComponent("actual", isDirectory: true)
    try fm.createDirectory(at: actual, withIntermediateDirectories: true)
    let link = base.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: actual)
    let session = ViewerSession()
    let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), session: session)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
        styleMask: [.titled], backing: .buffered, defer: false)
    GridWindowIdentity.enterFolder(link, session: session, canvas: canvas, window: window)
    #expect(window.representedURL?.standardizedFileURL.path == actual.path, "symlink: entry proxy must be the real folder")
    #expect(window.title == "link", "symlink: entry title keeps the link's name")
}
