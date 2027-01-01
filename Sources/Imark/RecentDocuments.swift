import AppKit

/// The documents opened lately, as macOS keeps them. One list for every place
/// that offers them, so they cannot disagree about what is worth offering.
enum RecentDocuments {
    static var urls: [URL] {
        NSDocumentController.shared.recentDocumentURLs
            .map { $0.standardizedFileURL }
            .filter { MarkdownType.matches($0) && canComeBack($0) }
    }

    /// Whether a document from earlier is still one to offer. macOS follows a
    /// file that was moved, and follows it into the Trash as well, which is a
    /// file somebody meant to be rid of.
    static func canComeBack(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
            && Set(url.pathComponents).isDisjoint(with: [".Trash", ".Trashes"])
            && !Review.isTemporary(url)
    }
}

/// File ▸ Open Recent. AppKit fills this menu by itself only when it comes from
/// a nib, and this menu bar is built in code. Filled each time it opens, because
/// the files may have moved or gone since the last time.
final class OpenRecentMenu: NSObject, NSMenuDelegate {
    static let shared = OpenRecentMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = RecentDocuments.urls
        for url in urls {
            let name = url.lastPathComponent
            // Every project has a README.md, so a name that is there twice says
            // which folder it is in, the way macOS does it.
            let isAlone = urls.filter { $0.lastPathComponent == name }.count == 1
            let item = menu.addItem(
                withTitle: isAlone ? name : "\(name) — \(url.deletingLastPathComponent().lastPathComponent)",
                action: #selector(open(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        menu.addItem(
            withTitle: NSLocalizedString("Clear Menu", comment: ""),
            action: urls.isEmpty ? nil : #selector(NSDocumentController.clearRecentDocuments(_:)),
            keyEquivalent: ""
        ).target = NSDocumentController.shared
    }

    /// Nothing in here has a shortcut. Without this AppKit fills the menu, and
    /// asks the disk about every file in it, each time a ⌘ key is pressed.
    func menuHasKeyEquivalent(
        _ menu: NSMenu, for event: NSEvent,
        target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
        action: UnsafeMutablePointer<Selector?>
    ) -> Bool { false }

    @objc private func open(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        (NSApp.delegate as? AppDelegate)?.open(url)
    }
}
