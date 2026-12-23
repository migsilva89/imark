import AppKit
import WebKit

/// Messages the JS bundle posts back through `webkit.messageHandlers.imark`.
public enum RendererMessage {
    case ready
    case rendered
    case toc([TocEntry])
    case active(String)
    case meta(words: Int, minutes: Int)
    case find(count: Int, index: Int)
    case wikilinks([String])
    /// A link inside the page was followed, or a heading picked in the outline.
    /// `from` is where the page was, which is where Back goes; `to` is where it
    /// is gliding, which it has not reported yet.
    case jumped(from: Double, to: Double)
    /// Where the page has scrolled to, once a frame while it moves.
    case scrolled(to: Double)
    case openWiki(String)
    /// A link to a file beside the document, and the heading in it the link
    /// named, if it named one — still percent-encoded, as the href had it.
    case openLocal(path: String, anchor: String?)
    case openExternal(URL)
    case selection(Selection)
    case selectionCleared
    case comments(notes: [NoteSummary], reviewing: Bool)
    case noteCommand(NoteCommand)
    /// A task list's box was pressed. `line` is the file's line with the `[ ]`
    /// on it, counted from zero; `checked` is what the reader asked for. The
    /// page has not changed the box — it changes when the file does.
    case task(line: Int, checked: Bool)
}

/// A live selection in the document, and where it came from in the file.
public struct Selection {
    public struct Lines: Equatable {
        public let start: Int
        public let end: Int
    }

    public let text: String
    /// The margin `+` was pressed, so the comment composer should open without
    /// first offering the actions used for a hand-made text selection.
    public let directComment: Bool
    /// In the renderer view's own coordinates, ready to anchor a popover to.
    public let rect: NSRect
    /// The tightest block that knows its lines — where a quote should be found.
    public let inline: Lines?
    /// The top-level block it belongs to — where a comment gets written.
    public let block: Lines?
    /// Which occurrence of this text inside the block it is, counting from one.
    /// Two notes on the same word would otherwise both anchor to the first.
    public let occurrence: Int
}

/// One note, flattened for listing. Built by the renderer, which has already
/// parsed the file — a second parser in Swift would be a second parser to keep
/// in step.
public struct NoteSummary {
    public let quote: String
    /// The name written in the file, or empty for the default. Validated by the
    /// renderer against a closed set before it gets here.
    public let colour: String
    public let author: String
    /// Already formatted by the renderer, which is the only place that copes
    /// with the shapes a hand-written timestamp comes in.
    public let when: String
    public let text: String
    /// The quoted words are gone from the document; the note has no exact place.
    public let orphan: Bool
    /// Marked `resolved=` in the file: a record of what was asked, which a review
    /// no longer hands back.
    public let resolved: Bool
}

/// Edit or delete, asked for from a note's own card.
public struct NoteCommand {
    public enum Kind: String { case edit, delete }

    public let kind: Kind
    /// The lines the block occupies in the file, both ends inclusive.
    public let lines: ClosedRange<Int>
    public let text: String
    public let quote: String
    public let colour: String
    /// Where to put the composer, in the renderer view's coordinates.
    public let rect: NSRect
}

public struct TocEntry: Identifiable, Equatable {
    public let id: String
    public let level: Int
    public let title: String
    /// The heading's first line in the file, counted from zero as `data-line`
    /// counts it: what an editor scrolls to, since it has no anchors.
    public let line: Int?

    public init(id: String, level: Int, title: String, line: Int? = nil) {
        self.id = id
        self.level = level
        self.title = title
        self.line = line
    }
}

/// A heading of a text the page was asked about rather than the one it shows:
/// the line it starts on, counted from zero as `data-line` counts it, and its
/// words as the outline would show them.
public struct HeadingPlace: Equatable {
    public let line: Int
    public let title: String

    public init(line: Int, title: String) {
        self.line = line
        self.title = title
    }
}

public final class RendererView: NSView {
    private let webView: WKWebView
    private var isReady = false
    private var pending: (markdown: String, path: String, scroll: Double?, anchor: String?)?

    public var onMessage: ((RendererMessage) -> Void)?

    private let bridge = Bridge()
    private var previewMode = false
    private var railSide: String?
    /// Whether the front matter card is drawn. Shown unless something says
    /// otherwise, so Quick Look and anything else that never sets it keep the
    /// behaviour they have always had.
    private var frontMatter = true
    /// Whether the page offers the moving `+` used to add a note. Existing
    /// notes still render when this is off.
    private var commentingControls = true

    /// Which palette to ask the page for on each side of the system's light and
    /// dark switch. The names are `[data-theme]` values in the stylesheet, and
    /// the defaults are the two the page has always had — so anything that does
    /// not set these, Quick Look included, behaves exactly as before.
    public var palettes: (light: String, dark: String) = ("light", "dark")

    private var palette: String { isDarkMode ? palettes.dark : palettes.light }

    public override init(frame frameRect: NSRect) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(SchemeHandler(), forURLScheme: SchemeHandler.scheme)
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // WKWebView copies its configuration on init, so the message handler
        // has to be installed before the web view exists.
        config.userContentController.add(bridge, name: "imark")

        webView = PageView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsBackForwardNavigationGestures = false

        super.init(frame: frameRect)

        bridge.owner = self
        webView.navigationDelegate = self

        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        webView.load(URLRequest(url: URL(string: "imark://app/index.html")!))
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: - Driving the page

    /// `scroll` is where the page lands: the top for a document just opened, or
    /// where the reader left it for a step Back. Nil keeps the place, which is
    /// what a reload wants. `anchor` is a heading to land on instead, when the
    /// document has it.
    public func render(markdown: String, path: String, scroll: Double? = nil, anchor: String? = nil) {
        guard isReady else {
            pending = (markdown, path, scroll, anchor)
            return
        }
        call("window.imark.render", [
            "markdown": markdown,
            "path": path,
            "scroll": scroll.map { $0 as Any } ?? NSNull(),
            "anchor": anchor ?? "",
            "theme": palette,
            "language": InterfaceLanguage.code,
            "strings": InterfaceLanguage.strings,
            "dateLocale": InterfaceLanguage.dateLocale,
            // Carried in the payload rather than sent separately: a standalone
            // call lands before the page is ready and is silently dropped.
            "preview": previewMode,
            "rail": railSide ?? "",
            "frontMatter": frontMatter,
            "commentingControls": commentingControls,
        ])
    }

    public func applyTheme() {
        call("window.imark.setTheme", palette)
    }

    public func scrollTo(anchor: String) {
        call("window.imark.scrollToAnchor", anchor)
    }

    /// Back and Forward inside one document: a place, not a heading.
    public func scrollTo(offset: Double) {
        call("window.imark.scrollToOffset", offset)
    }

    /// The file line, counted from zero, of the block at the top of the page,
    /// for an editor to open on. Nil when the page cannot say: not loaded yet,
    /// or gone.
    public func topLine(_ done: @escaping (Int?) -> Void) {
        guard isReady else { return done(nil) }
        webView.evaluateJavaScript("window.imark.topLine()") { value, _ in
            done((value as? NSNumber)?.intValue)
        }
    }

    /// Puts the block holding a file line (counted from zero) at the top of the
    /// page, at once: coming back from an editor is not a jump to glide.
    public func scrollTo(line: Int) {
        call("window.imark.scrollToLine", line)
    }

    /// The headings of `markdown`, parsed by this page's own pipeline without
    /// being shown: an editor's buffer, whose headings may have moved since the
    /// page last rendered the file. Nil when the page cannot say.
    public func headings(in markdown: String, _ done: @escaping ([HeadingPlace]?) -> Void) {
        guard isReady else { return done(nil) }
        webView.callAsyncJavaScript(
            "return window.imark.headingsOf(markdown)",
            arguments: ["markdown": markdown], in: nil, in: .page
        ) { result in
            guard case .success(let value) = result, let items = value as? [[String: Any]] else { return done(nil) }
            done(items.compactMap { item in
                guard let line = (item["line"] as? NSNumber)?.intValue, let title = item["title"] as? String
                else { return nil }
                return HeadingPlace(line: line, title: title)
            })
        }
    }

    public func markMissingWikiLinks(_ targets: [String]) {
        call("window.imark.markMissing", targets)
    }

    /// How much of the page's top edge the toolbar covers. The document runs the
    /// full height of the window so it can scroll under a blurred bar; without
    /// this the first line of every document would start out behind it.
    public func setTopInset(_ points: Double) {
        call("window.imark.setTopInset", points)
    }

    public func setTextScale(_ points: Double) {
        call("window.imark.setTextScale", points)
    }

    public func setWidth(_ name: String) {
        call("window.imark.setWidth", name)
    }

    /// Shows or hides the front matter card. Remembered here as well as sent,
    /// because the next document is rendered from scratch and would otherwise
    /// come back with the card the reader had just put away.
    public func setFrontMatter(_ shown: Bool) {
        frontMatter = shown
        call("window.imark.setFrontMatter", shown)
    }

    public func setCommentingControls(_ shown: Bool) {
        commentingControls = shown
        call("window.imark.setCommentingControls", shown)
    }

    /// Quick Look shows the same document in a much smaller panel: tighter
    /// margins, and only the links that stay on the page clickable: the ones to
    /// a heading or a footnote. The copy button on code blocks stays:
    /// the panel is where code gets copied from most.
    public func setPreviewMode() {
        previewMode = true
        setRail("left")
        call("window.imark.setPreview", true)
    }

    /// Which edge the outline rail hugs: `left` in the preview panel, `right`
    /// in a window where the sidebar already owns the left edge, nil for none.
    public func setRail(_ side: String?) {
        railSide = side
        call("window.imark.setRail", side ?? "")
    }

    public func find(_ query: String) {
        call("window.imark.find", query)
    }

    public func findStep(_ delta: Int) {
        call("window.imark.findStep", delta)
    }

    public func clearSelection() {
        webView.evaluateJavaScript("window.imark.clearSelection()")
    }

    /// Opens every note at once, for reading a document somebody commented on
    /// rather than hunting the dots one by one.
    public func setReviewingComments(_ on: Bool) {
        call("window.imark.setReviewing", on)
    }

    /// The document with every note turned into a visible blockquote. Built in
    /// the renderer because that is where the notes are already parsed — a
    /// second parser in Swift would be a second parser to keep in step.
    public func exportComments(_ done: @escaping (String?) -> Void) {
        webView.evaluateJavaScript("window.imark.exportComments()") { value, _ in
            done(value as? String)
        }
    }

    /// Moves to the next (+1) or previous (-1) note, wrapping around.
    public func stepNote(_ delta: Int) {
        call("window.imark.stepNote", delta)
    }

    /// Scrolls to a note and opens it — a comment that changes the file without
    /// visibly appearing is the same bug as a button that does nothing.
    public func revealNote(_ index: Int) {
        call("window.imark.revealNote", index)
    }



    public func findClear() {
        webView.evaluateJavaScript("window.imark.findClear()")
    }


    private var isDarkMode: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func call(_ function: String, _ argument: Any) {
        guard
            let data = try? JSONSerialization.data(withJSONObject: [argument], options: []),
            let json = String(data: data, encoding: .utf8)
        else { return }
        // The array wrapper keeps JSONSerialization happy with bare strings and
        // gives us correct escaping for free.
        let script = "\(function).apply(null, \(json))"
        // Before the bundle has parsed there is no `window.imark` to call, and
        // the call is thrown away without a word. Every setting applied at
        // startup went that way: the document opened on the defaults, and going
        // to Settings and picking the same value again was what made it stick.
        guard isReady else { return queued.append(script) }
        webView.evaluateJavaScript(script)
    }

    /// Calls made before the page was ready, in the order they were made.
    private var queued: [String] = []

    private func drainQueue() {
        let scripts = queued
        queued.removeAll()
        for script in scripts { webView.evaluateJavaScript(script) }
    }

    // MARK: - Appearance

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    // MARK: - Printing

    public func printOperation(with info: NSPrintInfo) -> NSPrintOperation {
        webView.printOperation(with: info)
    }

    /// Hands keyboard focus to the page so the arrow keys, page up/down, space
    /// and home/end scroll the document straight away.
    public func focus() {
        window?.makeFirstResponder(webView)
    }

    public func reloadPage() {
        webView.load(URLRequest(url: URL(string: "imark://app/index.html")!))
    }

    // MARK: - Bridge

    /// Split out so the content controller does not retain the view.
    private final class Bridge: NSObject, WKScriptMessageHandler {
        weak var owner: RendererView?

        func userContentController(
            _ controller: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            // Only the renderer's own page speaks for the renderer. The navigation
            // policy below is what keeps anything else from loading, and this is
            // the second lock on the same door: a message from any other page
            // would be somebody else's HTML opening links and deleting notes.
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame,
                  origin.protocol == SchemeHandler.scheme, origin.host == "app"
            else { return }

            guard let owner, let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }

            switch type {
            case "ready":
                owner.isReady = true
                // Settings first, then the document: rendering under the wrong
                // width and correcting it afterwards is a visible flinch.
                owner.drainQueue()
                if let pending = owner.pending {
                    owner.pending = nil
                    owner.render(
                        markdown: pending.markdown, path: pending.path,
                        scroll: pending.scroll, anchor: pending.anchor
                    )
                }
                owner.onMessage?(.ready)

            case "rendered":
                owner.onMessage?(.rendered)

            case "toc":
                let raw = body["items"] as? [[String: Any]] ?? []
                let items = raw.compactMap { item -> TocEntry? in
                    guard let id = item["id"] as? String,
                          let level = item["level"] as? Int,
                          let title = item["title"] as? String else { return nil }
                    return TocEntry(id: id, level: level, title: title, line: item["line"] as? Int)
                }
                owner.onMessage?(.toc(items))

            case "active":
                if let id = body["id"] as? String { owner.onMessage?(.active(id)) }

            case "meta":
                owner.onMessage?(.meta(
                    words: body["words"] as? Int ?? 0,
                    minutes: body["minutes"] as? Int ?? 0
                ))

            case "find":
                owner.onMessage?(.find(
                    count: body["count"] as? Int ?? 0,
                    index: body["index"] as? Int ?? 0
                ))

            case "selection":
                guard let text = body["text"] as? String,
                      let raw = body["rect"] as? [String: Any],
                      let x = raw["x"] as? Double, let y = raw["y"] as? Double,
                      let w = raw["width"] as? Double, let h = raw["height"] as? Double
                else { break }

                let lines = { (key: String) -> Selection.Lines? in
                    guard let v = body[key] as? [String: Any],
                          let s = v["start"] as? Int, let e = v["end"] as? Int
                    else { return nil }
                    return Selection.Lines(start: s, end: e)
                }

                // The page measures from the top-left; AppKit views from the
                // bottom-left unless flipped.
                let height = owner.bounds.height
                let rect = NSRect(x: x, y: height - y - h, width: w, height: h)
                owner.onMessage?(.selection(Selection(
                    text: text, directComment: body["directComment"] as? Bool ?? false,
                    rect: rect, inline: lines("inline"), block: lines("block"),
                    occurrence: body["occurrence"] as? Int ?? 1
                )))

            case "selectionCleared":
                owner.onMessage?(.selectionCleared)

            case "comments":
                let raw = body["items"] as? [[String: Any]] ?? []
                owner.onMessage?(.comments(
                    notes: raw.map { item in
                        NoteSummary(
                            quote: item["quote"] as? String ?? "",
                            colour: item["colour"] as? String ?? "",
                            author: item["by"] as? String ?? "",
                            when: item["when"] as? String ?? "",
                            text: item["text"] as? String ?? "",
                            orphan: item["orphan"] as? Bool ?? false,
                            resolved: item["resolved"] as? Bool ?? false
                        )
                    },
                    reviewing: body["reviewing"] as? Bool ?? false
                ))

            case "noteCommand":
                guard let raw = body["command"] as? String,
                      let kind = NoteCommand.Kind(rawValue: raw),
                      let start = body["line"] as? Int,
                      let end = body["endLine"] as? Int, start <= end,
                      let box = body["rect"] as? [String: Any],
                      let x = box["x"] as? Double, let y = box["y"] as? Double,
                      let w = box["width"] as? Double, let h = box["height"] as? Double
                else { break }
                owner.onMessage?(.noteCommand(NoteCommand(
                    kind: kind,
                    lines: start...end,
                    text: body["text"] as? String ?? "",
                    quote: body["quote"] as? String ?? "",
                    colour: body["colour"] as? String ?? "",
                    rect: NSRect(x: x, y: owner.bounds.height - y - h, width: w, height: h)
                )))

            case "task":
                guard let line = body["line"] as? Int, line >= 0,
                      let checked = body["checked"] as? Bool
                else { break }
                owner.onMessage?(.task(line: line, checked: checked))

            case "wikilinks":
                owner.onMessage?(.wikilinks(body["targets"] as? [String] ?? []))

            case "jump":
                if let from = body["from"] as? Double, let to = body["to"] as? Double {
                    owner.onMessage?(.jumped(from: from, to: to))
                }

            case "scrolled":
                if let y = body["y"] as? Double { owner.onMessage?(.scrolled(to: y)) }

            case "openWiki":
                if let target = body["target"] as? String { owner.onMessage?(.openWiki(target)) }

            case "openLocal":
                if let path = body["path"] as? String {
                    let anchor = body["anchor"] as? String ?? ""
                    owner.onMessage?(.openLocal(path: path, anchor: anchor.isEmpty ? nil : anchor))
                }

            case "openExternal":
                if let raw = body["url"] as? String, let url = URL(string: raw) {
                    owner.onMessage?(.openExternal(url))
                }

            default:
                break
            }
        }
    }
}

// MARK: - Title bar

/// The page runs up under the toolbar, so the web view sits beneath the title
/// bar too — and a web view says no to `mouseDownCanMoveWindow`, which AppKit
/// reads as the title bar there being something to click. Double-clicking the
/// title bar then did nothing: no zoom, and no second double-click to put the
/// window back. The page never gets a mouse-down up there either way, because
/// the title bar is on top of it, and everywhere else the web view takes its
/// own clicks before the window could think of moving.
private final class PageView: WKWebView {
    override var mouseDownCanMoveWindow: Bool { true }

    /// A pinch goes to the page rather than magnifying the view. Magnified, the
    /// whole page would grow — toolbar inset, rails and all — and every place
    /// the page reports to the app, where a popover is anchored, would be off by
    /// the zoom. The page uses it to open a diagram and zoom into it instead.
    override func magnify(with event: NSEvent) {
        let at = pagePoint(event)
        evaluateJavaScript("window.imark?.magnify(\(event.magnification), \(at.x), \(at.y))")
    }

    /// The two-finger double tap: a diagram opens, or the open one closes.
    override func smartMagnify(with event: NSEvent) {
        let at = pagePoint(event)
        evaluateJavaScript("window.imark?.smartMagnify(\(at.x), \(at.y))")
    }

    /// Where the event is in the page's own pixels, which are this view's
    /// points counted from the top left.
    private func pagePoint(_ event: NSEvent) -> NSPoint {
        let point = convert(event.locationInWindow, from: nil)
        return NSPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }
}

// MARK: - Navigation

extension RendererView: WKNavigationDelegate {
    /// The web view shows the renderer and nothing else, ever.
    ///
    /// A document is somebody else's HTML, and HTML has ways to leave the page
    /// that no click handler sees — a form, an image map, some elements even
    /// without being clicked. Whatever loaded in the page's place would inherit
    /// the bridge, and with it every document rendered in this view afterwards,
    /// since `render` hands the text to whatever page is there. The content
    /// security policy has no directive for navigation, so the rule lives here.
    ///
    /// Links still work: the page catches them and sends them over the bridge,
    /// where the app decides what a link is allowed to open.
    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(SchemeHandler.isPage(navigationAction.request.url) ? .allow : .cancel)
    }

    /// If WebKit dies the page goes blank and silent; reloading is the only
    /// useful response, and it beats leaving the user staring at nothing.
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reloadPage()
    }
}
