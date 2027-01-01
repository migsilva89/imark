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
