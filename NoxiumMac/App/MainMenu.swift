import AppKit
import VaultStore

@MainActor
enum MainMenu {
    static let sorts: [(FrameSort, String)] = [(.dateAdded, "Date Added"), (.dateTaken, "Date Taken"), (.name, "Name"), (.size, "Size")]

    static func make(target: AppDelegate) -> NSMenu {
        let bar = NSMenu()

        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let holder = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            bar.addItem(holder)
            return menu
        }
        /// One of this app's own commands.
        func own(_ title: String, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = target
            item.tag = tag
            return item
        }
        /// A standard command, handled by whatever has the focus.
        func standard(_ title: String, _ action: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: Selector((action)), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            return item
        }

        _ = menu("NoxiumVault", [
            standard("About NoxiumVault", "orderFrontStandardAboutPanel:"),
            own("Check for Updates…", #selector(AppDelegate.checkForUpdates)),
            .separator(),
            own("Settings…", #selector(AppDelegate.showSettings), ","),
            .separator(),
            standard("Hide NoxiumVault", "hide:", "h"),
            standard("Hide Others", "hideOtherApplications:", "h", [.command, .option]),
            .separator(),
            standard("Quit NoxiumVault", "terminate:", "q"),
        ])
        _ = menu("File", [
            own("Add Files…", #selector(AppDelegate.addFiles), "o"),
            own("New Album…", #selector(AppDelegate.newAlbum), "n"),
            own("Favourite", #selector(AppDelegate.toggleFavourite), "d"),
            own("Export…", #selector(AppDelegate.exportSelection), "e"),
            .separator(),
            own("Close Window", #selector(AppDelegate.closeWindow), "w"),
        ])
        _ = menu("Edit", [
            standard("Undo", "undo:", "z"),
            standard("Redo", "redo:", "z", [.command, .shift]),
            .separator(),
            standard("Cut", "cut:", "x"),
            standard("Copy", "copy:", "c"),
            standard("Paste", "paste:", "v"),
            standard("Select All", "selectAll:", "a"),
        ])
        let sortHolder = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        let sortMenu = NSMenu(title: "Sort By")
        for (index, sort) in sorts.enumerated() { sortMenu.addItem(own(sort.1, #selector(AppDelegate.sortItems(_:)), tag: index)) }
        sortHolder.submenu = sortMenu
        _ = menu("View", LibraryModel.Kind.allCases.enumerated().map { index, kind in
            own(kind.title, #selector(AppDelegate.showKind(_:)), "\(index + 1)", tag: index)
        } + [own("Favourites", #selector(AppDelegate.showFavourites), "5"), .separator(), sortHolder])
        _ = menu("Vault", [
            own("Lock", #selector(AppDelegate.lockVault), "l"),
            .separator(),
            own("Back Up Now", #selector(AppDelegate.backUpNow), "b"),
        ])
        NSApp.windowsMenu = menu("Window", [
            own("Minimise", #selector(AppDelegate.minimiseWindow), "m"),
            own("Show NoxiumVault", #selector(AppDelegate.showWindow), "0"),
        ])
        return bar
    }
}
