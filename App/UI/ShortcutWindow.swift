import AppKit
import MadoMacUI

@MainActor
final class ShortcutWindow: NSObject {
    static let contentSize = NSSize(width: 820, height: 502)
    let window: NSWindow
    private let menu: NSMenu
    private let appearanceAdapter: WindowAppearanceAdapter
    private var currentSaveTitle: String?

    init(menu: NSMenu, appearanceAdapter: WindowAppearanceAdapter) {
        self.menu = menu
        self.appearanceAdapter = appearanceAdapter
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = String(localized: "Keyboard Shortcuts")
        window.identifier = NSUserInterfaceItemIdentifier("keyboard-shortcuts.window")
        window.isReleasedWhenClosed = false
        window.contentView = ShortcutListView(frame: NSRect(origin: .zero, size: Self.contentSize),
            catalog: ShortcutCatalog(menu: menu))
        window.center()
    }

    func show() {
        let saveItem = menu.items.flatMap { $0.submenu?.items ?? [] }.first {
            $0.identifier?.rawValue == "annotate.save.menu"
        }
        if let saveItem, let commandMenu = saveItem.target as? CommandMenu {
            commandMenu.refreshSaveItemForShortcuts(saveItem)
        } else if let saveItem, let validator = saveItem.target as? NSMenuItemValidation {
            _ = validator.validateMenuItem(saveItem)
        }
        if currentSaveTitle != saveItem?.title {
            window.contentView = ShortcutListView(frame: NSRect(origin: .zero, size: Self.contentSize),
                catalog: ShortcutCatalog(menu: menu))
            currentSaveTitle = saveItem?.title
        }
        appearanceAdapter.register(window)
        window.makeKeyAndOrderFront(nil)
    }
}
