import AppKit
import MadoApplication
import MadoCore

@MainActor public enum GridWindowIdentity {
    /// Title = the name the user opened; proxy (`representedURL`) = the real folder (#600, owner option A, 2026-12-18).
    /// A symlink proxy costs AppKit several times more main-thread time on the next display than the real folder.
    /// A direct folder keeps the URL it was given. Pass `realFolder` when the canonical folder is already at hand.
    public static func showFolder(_ folder: URL, in window: NSWindow, realFolder: URL? = nil) {
        let real = realFolder ?? folder.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        window.representedURL = real.path == folder.standardizedFileURL.path ? folder : real
        window.title = folder.lastPathComponent
    }
    public static func enterFolder(_ folder: URL, session: ViewerSession, canvas: CanvasView, window: NSWindow) {
        session.enterFolderGrid(items: [], sourceVersion: .init(0))
        canvas.showFailure()
        showFolder(folder, in: window)
    }
}
