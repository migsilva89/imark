// The process Support/test-localization.swift runs inside a staged copy of
// Imark.app (and, built with -D QUICKLOOK, inside its Quick Look extension), so
// that Bundle.main is that bundle. Nothing here hands the page a table or a
// locale: macOS picks the language from the bundle's .lproj folders and the
// -AppleLanguages / -AppleLocale arguments, InterfaceLanguage reads the result,
// and RendererView, LiveEditorView and PreviewViewController send it exactly as
// they do in the app. This prints what came out, on one line, for the driver
// to judge.

import AppKit
import WebKit

@main
enum LocalizationHost {
    static let markdown = """
        # Heading

        A paragraph.

        ```js
        const x = 1
        ```

        <!-- imark quote="A paragraph." at="2026-10-26T12:00Z" resolved="2026-10-26"
        A comment.
        -->

        """

    /// The page's own formatting of the note's date for a few locales, to judge
    /// what it showed against. Asked of the same WebKit, so the test does not
    /// depend on one ICU's spelling of a month.
    static let formats = """
        const options = { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' }
        const date = new Date('2026-10-26')
        const formats = {}
        for (const locale of ['en-PT', 'en-US', 'fr-FR', 'pt-PT']) formats[locale] = date.toLocaleDateString(locale, options)
        """

    static func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    static func run(_ web: WKWebView, _ body: String, timeout: TimeInterval = 30) -> [String: Any]? {
        var value: [String: Any]?
        var done = false
        web.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
            if case .success(let v) = result { value = v as? [String: Any] }
            done = true
        }
        let end = Date().addingTimeInterval(timeout)
        while !done && Date() < end { spin(0.05) }
        return value
    }

    /// Polls the page until `ready` holds, then reads `body` from it.
    static func read(_ web: WKWebView, ready: String, _ body: String) -> [String: Any]? {
        let end = Date().addingTimeInterval(60)
        while Date() < end {
            if let state = run(web, "return { ready: !!(\(ready)) }"), state["ready"] as? Bool == true {
                return run(web, formats + "\n" + body)
            }
            spin(0.2)
        }
        return nil
    }

    static func webView(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for child in view.subviews { if let web = webView(in: child) { return web } }
        return nil
    }

    static func window(_ content: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -6_000, y: 0, width: 900, height: 1_000),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = content
        window.orderFrontRegardless()
        return window
    }

    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        NSApplication.shared.setActivationPolicy(.prohibited)
        var report: [String: Any] = [
            "bundle": Bundle.main.bundleIdentifier ?? "",
            "code": InterfaceLanguage.code,
            "dateLocale": InterfaceLanguage.dateLocale,
            // One string the fixture translates, one it lacks, through the
            // lookup every native control uses.
            "nativeTranslated": NSLocalizedString("File", comment: ""),
            "nativeMissing": NSLocalizedString("Save", comment: ""),
        ]
        let work = URL(fileURLWithPath: CommandLine.arguments[1])

        #if QUICKLOOK
        // Past the extension's 2 MB cap, so the truncation notice — a native
        // string — is appended and rendered by the page.
        let file = work.appendingPathComponent("preview.md")
        let filler = String(repeating: "Filler text long enough to fill a line of the column.\n\n", count: 40_000)
        try! (markdown + filler).write(to: file, atomically: true, encoding: .utf8)
        let controller = PreviewViewController()
        let shown = window(controller.view)
        var failure: Error?
        var prepared = false
        Task { @MainActor in
            do { try await controller.preparePreviewOfFile(at: file) } catch { failure = error }
            prepared = true
        }
        while !prepared { spin(0.05) }
        if let failure { report["error"] = "\(failure)" }
        if let web = webView(in: controller.view),
           let page = read(web, ready: "document.querySelector('.note-card header') && document.querySelector('.copy-btn') && [...document.querySelectorAll('blockquote')].length", """
               const quotes = [...document.querySelectorAll('blockquote')]
               return {
                 lang: document.documentElement.lang,
                 translated: document.querySelector('.copy-btn').textContent,
                 missing: document.querySelector('.note-edit')?.title ?? null,
                 header: document.querySelector('.note-card header').textContent,
                 truncated: quotes[quotes.length - 1].textContent.trim(),
                 formats,
               }
               """) {
            report["quickLook"] = page
        }
        _ = shown
        #else
        let reader = RendererView(frame: NSRect(x: 0, y: 0, width: 900, height: 1_000))
        let readerWindow = window(reader)
        reader.render(markdown: markdown, path: work.appendingPathComponent("test.md").path)
        if let web = webView(in: reader),
           let page = read(web, ready: "document.querySelector('.note-card header') && document.querySelector('.copy-btn')", """
               return {
                 lang: document.documentElement.lang,
                 translated: document.querySelector('.copy-btn').textContent,
                 missing: document.querySelector('.note-edit')?.title ?? null,
                 header: document.querySelector('.note-card header').textContent,
                 formats,
               }
               """) {
            report["reader"] = page
        }
        _ = readerWindow

        report["liveAvailable"] = LiveEditorView.isAvailable
        let live = LiveEditorView(frame: NSRect(x: 0, y: 0, width: 900, height: 1_000))
        let liveWindow = window(live)
        live.load(markdown)
        if let page = read(live.webView, ready: "document.querySelector('.cm-live-note .cm-live-note-resolved-on')", """
               const card = document.querySelector('.cm-live-note')
               return {
                 lang: document.documentElement.lang,
                 translated: card.querySelector('.cm-live-note-label').textContent,
                 missing: card.title,
                 resolved: card.querySelector('.cm-live-note-resolved-on').textContent,
                 formats,
               }
               """) {
            report["live"] = page
        }
        _ = liveWindow
        #endif

        let data = try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("RESULT " + String(decoding: data, as: UTF8.self))
        exit(0)
    }
}
