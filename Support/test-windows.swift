// Tests for two windows on one document, the recent files and reopening windows,
// through the real app delegate.
//
//   TEST_BIN="$(swift build --show-bin-path)"
//   mkdir -p /tmp/imark-test-windows
//   swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
//     -Xlinker -rpath -Xlinker "$TEST_BIN" \
//     $(find Sources/Imark -name '*.swift' ! -name main.swift) \
//     $(find Sources/ImarkRender -name '*.swift') \
//     Support/test-windows.swift -o /tmp/imark-test-windows/run && /tmp/imark-test-windows/run
//
// A folder of its own, because the renderer is put beside the executable.
// The windows are on screen for a few seconds.

import AppKit
import WebKit

@main
enum WindowsTest {
    static var failures = 0

    static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition { return print("OK   \(name)") }
        failures += 1
        print("FAIL \(name)  \(detail())")
    }

    static func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    static func evaluate(_ script: String, in controller: DocumentWindowController) -> Any? {
        guard let page = controller.content.renderer.subviews.compactMap({ $0 as? WKWebView }).first
        else { return nil }
        var result: Any?
        var done = false
        page.evaluateJavaScript(script) { value, _ in
            result = value
            done = true
        }
        let deadline = Date().addingTimeInterval(5)
        while !done, Date() < deadline { spin(0.02) }
        return result
    }

    static func scrollY(_ controller: DocumentWindowController) -> Double {
        (evaluate("window.scrollY", in: controller) as? Double) ?? -1
    }

    /// A file that exists, in a folder named as the Trash is. Never the real one.
    static func trashed(in folder: URL) throws -> URL {
        let trash = folder.appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let file = trash.appendingPathComponent("C.md")
        try "# C\n".write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    static func main() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("imark-windows-\(UUID().uuidString)")
        let pending = folder.appendingPathComponent("pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        // Never the real one: a review may be open while this runs.
        setenv("IMARK_PENDING_DIR", pending.path, 1)

        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for name in ["index.html", "mermaid.js", "bundle.js", "bundle.css"] {
            let target = Bundle.main.resourceURL!.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(
                at: repo.appendingPathComponent("Resources/\(name)"), to: target)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate

        let filler = (0..<120).map { "Filler paragraph number \($0)." }.joined(separator: "\n\n")
        let file = folder.appendingPathComponent("A.md").resolvingSymlinksInPath().standardizedFileURL
        try "# A\n\n\(filler)\n".write(to: file, atomically: true, encoding: .utf8)

        delegate.open(file)
        spin(1.5)
        delegate.open(file)
        check("opening a file twice still brings its window forward",
              delegate.windows(showing: file).count == 1)

        print("▸ recent files")
        func recent(_ url: URL) -> Bool { RecentDocuments.urls.contains(url) }
        check("an opened document is a recent file", recent(file), "\(RecentDocuments.urls)")
        let plan = pending.appendingPathComponent("0123456789ab.md").resolvingSymlinksInPath()
        try "---\nimark: review\n---\n\n# Plan\n".write(to: plan, atomically: true, encoding: .utf8)
        delegate.open(plan)
        spin(0.5)
        check("a document made only for a review is not",
              !NSDocumentController.shared.recentDocumentURLs.contains { $0.lastPathComponent == plan.lastPathComponent })
        NSDocumentController.shared.noteNewRecentDocumentURL(plan)
        check("nor is one an earlier version remembered", !recent(plan))
        delegate.windows(showing: plan).first?.window?.close()
        let doomed = folder.appendingPathComponent("B.md").resolvingSymlinksInPath().standardizedFileURL
        try "# B\n".write(to: doomed, atomically: true, encoding: .utf8)
        NSDocumentController.shared.noteNewRecentDocumentURL(doomed)
        check("a file is offered while it exists", recent(doomed))
        try FileManager.default.removeItem(at: doomed)
        check("and not once it is deleted", !recent(doomed))
        check("nor from the Trash", !RecentDocuments.canComeBack(try trashed(in: folder)))

        print("▸ File ▸ Open Recent")
        Menu.install()
        func openRecent() -> NSMenu? {
            let menu = app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
                .first { $0.title == "Open Recent" }?.submenu
            // What AppKit does as the menu opens.
            menu.map { $0.delegate?.menuNeedsUpdate?($0) }
            menu?.update()
            return menu
        }
        let listed = openRecent()?.items.first { $0.representedObject as? URL == file }
        check("it lists the recent files", listed?.title == "A.md", "\(openRecent()?.items.map(\.title) ?? [])")
        let twin = folder.appendingPathComponent("twin/A.md").resolvingSymlinksInPath().standardizedFileURL
        try FileManager.default.createDirectory(at: twin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# Twin\n".write(to: twin, atomically: true, encoding: .utf8)
        NSDocumentController.shared.noteNewRecentDocumentURL(twin)
        let twinItem = openRecent()?.items.first { $0.representedObject as? URL == twin }
        check("two files of one name say their folders", twinItem?.title == "A.md — twin", twinItem?.title ?? "missing")
        if let twinItem, let action = twinItem.action { app.sendAction(action, to: twinItem.target, from: twinItem) }
        spin(0.5)
        check("choosing one opens it", delegate.windows(showing: twin).count == 1)
        delegate.windows(showing: twin).first?.window?.close()
        let clear = openRecent()?.items.last
        check("it can be cleared", clear?.title == "Clear Menu" && clear?.isEnabled == true)
        if let clear, let action = clear.action { app.sendAction(action, to: clear.target, from: clear) }
        check("and is then empty", openRecent()?.items.count == 1 && openRecent()?.items.last?.isEnabled == false,
              "\(openRecent()?.items.map(\.title) ?? [])")

        print("▸ a second window")
        let first = delegate.windows(showing: file)[0]
        _ = evaluate("window.scrollTo(0, 700)", in: first)
        spin(0.5)
        // The menu's own item, sent along the responder chain from the view with
        // focus, which is where the key goes. Not `performKeyEquivalent`: that
        // needs an active app, and a terminal is not always allowed to make one.
        Menu.install()
        let item = app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.keyEquivalent == "n" && $0.keyEquivalentModifierMask == [.command, .shift] }
        check("⇧⌘N is in the menu", item?.action == #selector(DocumentWindowController.openInNewWindow(_:)))
        check("and enabled for a document", item.map(first.validateMenuItem) == true)
        check("and reaches the window from the page", item?.action.map {
            first.window?.firstResponder?.tryToPerform($0, with: item) == true
        } == true)
        spin(1.5)

        let both = delegate.windows(showing: file)
        check("asking for a new window gives a second one", both.count == 2, "\(both.count)")
        guard let second = both.first(where: { $0 !== first }) else { exit(1) }
        check("it is not a tab of the first", second.window?.tabGroup?.windows.count ?? 1 == 1)
        check("it does not land exactly on top", first.window?.frame.origin != second.window?.frame.origin)
        check("it is the same size", first.window?.frame.size == second.window?.frame.size)
        check("it opens where the first was reading", abs(scrollY(second) - 700) < 3, "\(scrollY(second))")
        check("the frontmost window comes first", both.first === second)

        _ = evaluate("window.scrollTo(0, 1500)", in: second)
        spin(0.5)
        check("each keeps its own place", abs(scrollY(first) - 700) < 3, "\(scrollY(first))")

        second.composingFileNote = true
        second.saveComment("Seen from both", colour: .amber)
        spin(1.5)
        check("a comment in one reaches the other", first.noteCount == 1 && second.noteCount == 1,
              "\(first.noteCount) and \(second.noteCount)")
        check("without moving the other", abs(scrollY(first) - 700) < 3, "\(scrollY(first))")

        // A review: the extra window closes without a question, and the answer
        // closes whatever is left.
        let request = pending.appendingPathComponent("r.json")
        try JSONSerialization.data(withJSONObject: ["file": file.path, "at": "2026-01-01T00:00:00Z"])
            .write(to: request)
        check("the document is under review", Review.isReview(file))
        second.window?.performClose(nil)
        spin(0.3)
        check("a second view of a review just closes", delegate.windows(showing: file).count == 1)
        first.openInNewWindow(nil)
        spin(1.0)
        first.approveReview(nil)
        spin(1.2)
        check("the answer is recorded", Review.decision(for: file) == .approve)
        check("and closes every window on it", delegate.windows(showing: file).isEmpty,
              "\(delegate.windows(showing: file).count)")

        // What AppKit does across a quit, without the quit: the window writes its
        // state, and the delegate is asked for a window back from it.
        print("▸ reopening at the next launch")
        func state(of controller: DocumentWindowController) throws -> Data {
            let coder = NSKeyedArchiver(requiringSecureCoding: true)
            controller.window.map { controller.window($0, willEncodeRestorableState: coder) }
            return coder.encodedData
        }
        func reopen(_ state: Data) throws -> DocumentWindowController? {
            var window: NSWindow?
            AppDelegate.restoreWindow(
                withIdentifier: NSUserInterfaceItemIdentifier("ImarkDocument"),
                state: try NSKeyedUnarchiver(forReadingFrom: state)
            ) { restored, _ in window = restored }
            return window?.windowController as? DocumentWindowController
        }
        let kept = folder.appendingPathComponent("kept.md").resolvingSymlinksInPath().standardizedFileURL
        try "# Kept\n".write(to: kept, atomically: true, encoding: .utf8)
        delegate.open(kept)
        let keptWindow = delegate.windows(showing: kept)[0]
        check("a document window can be reopened", keptWindow.window?.isRestorable == true)
        check("and says who reopens it", keptWindow.window?.restorationClass === AppDelegate.self)
        let saved = try state(of: keptWindow)
        keptWindow.show(plan, pushingHistory: true)
        check("not while it shows a document made only for a review", keptWindow.window?.isRestorable == false)
        keptWindow.show(kept, pushingHistory: true)
        check("and again once it does not", keptWindow.window?.isRestorable == true)
        keptWindow.window?.close()

        check("the document comes back", try reopen(saved)?.url == kept)
        check("so does a second window on it", try reopen(saved) != nil && delegate.windows(showing: kept).count == 2)
        delegate.open(kept)
        check("and opening it then adds no other", delegate.windows(showing: kept).count == 2)
        for controller in delegate.windows(showing: kept) { controller.window?.close() }

        let moved = folder.appendingPathComponent("moved.md")
        try FileManager.default.moveItem(at: kept, to: moved)
        let followed = try reopen(saved)
        check("a file that moved is followed", followed?.url.lastPathComponent == "moved.md", "\(String(describing: followed?.url))")
        followed?.window?.close()
        try FileManager.default.moveItem(at: moved, to: folder.appendingPathComponent(".Trash/moved.md"))
        check("one in the Trash stays closed", try reopen(saved) == nil)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(".Trash/moved.md"))
        check("and so does one that is gone", try reopen(saved) == nil)

        try? FileManager.default.removeItem(at: folder)
        print(failures == 0 ? "\nall good" : "\n\(failures) failing")
        exit(failures == 0 ? 0 : 1)
    }
}
