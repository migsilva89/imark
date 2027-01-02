import AppKit
import UniformTypeIdentifiers

enum MarkdownType {
    /// Extensions Imark claims in Info.plist. Kept in one place so the open
    /// panel, the sibling-file list and the plist can never drift apart.
    static let extensions = ["md", "markdown", "mdown", "mkd", "mdtext", "mdx", "qmd"]

    static let contentTypes: [UTType] = {
        var types: [UTType] = [.init(filenameExtension: "md") ?? .plainText]
        if let markdown = UTType("net.daringfireball.markdown") { types.append(markdown) }
        return types
    }()

    static func matches(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// The type macOS gives `.md` files on this Mac, which decides the app a
    /// double-click opens. Normally Markdown's own, but another app can declare
    /// one for the same extension (TeXShop brings `com.unknown.md`) and macOS
    /// picks which of them counts.
    private static var mdType: UTType? { UTType(filenameExtension: "md") }

    /// Whether the system already opens `.md` files with us. Asked of Launch
    /// Services every time rather than remembered — the user can change the
    /// handler in the Finder behind our back.
    static var imarkIsDefault: Bool {
        isDefault(Bundle.main.bundleURL, mdType: mdType) {
            NSWorkspace.shared.urlForApplication(toOpen: $0)
        }
    }

    /// Registers Imark as the handler for markdown, so the user does not have
    /// to walk through Get Info → Open with → Change All.
    static func makeImarkDefault(completion: @escaping (Bool) -> Void) {
        makeDefault(mdType: mdType, set: { type, done in
            NSWorkspace.shared.setDefaultApplication(
                at: Bundle.main.bundleURL,
                toOpen: type
            ) { error in
                DispatchQueue.main.async { done(error == nil) }
            }
        }, completion: completion)
    }

    /// The two above without Launch Services in them, so the tests can play a
    /// Mac with another type for `.md` and never touch the real default.
    static func isDefault(_ app: URL, mdType: UTType?, handler: (UTType) -> URL?) -> Bool {
        guard let mdType, let handler = handler(mdType) else { return false }
        return handler.standardizedFileURL == app.standardizedFileURL
    }

    /// The type `.md` really has goes first, and its answer is the one reported.
    /// Markdown's own follows when it is a different one, because `.markdown`
    /// files still carry it.
    static func makeDefault(
        mdType: UTType?,
        set: @escaping (UTType, @escaping (Bool) -> Void) -> Void,
        completion: @escaping (Bool) -> Void
    ) {
        guard let mdType else { return completion(false) }
        set(mdType) { ok in
            guard ok, let markdown = UTType("net.daringfireball.markdown"), markdown != mdType else {
                return completion(ok)
            }
            set(markdown) { _ in completion(true) }
        }
    }
}
