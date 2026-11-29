// Tests for the half of the app that writes a whole document.
//
//   TEST_BIN="$(swift build --show-bin-path)"
//   swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
//     -Xlinker -rpath -Xlinker "$TEST_BIN" \
//     $(find Sources/Imark -name '*.swift' ! -name main.swift) \
//     $(find Sources/ImarkRender -name '*.swift') \
//     Support/test-editor.swift -o /tmp/imark-test-editor && /tmp/imark-test-editor
//
// Comments edit a range of lines and check the file first. The editor replaces the
// whole thing, which makes it the second place in Imark where a mistake costs
// somebody a document rather than a comment — and it had one: reloading the page
// after an outside save moved the mark that says how the file looked, while the
// buffer kept text from minutes earlier. The next ⌘S passed the staleness check
// and wrote the stale document over the other person's work.
//
// Most of it goes through a real window, because the model was never wrong on its
// own; the wiring was.

import AppKit

@main
enum EditorTest {
    static var failures = 0

    static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            print("OK   \(name)")
        } else {
            failures += 1
            print("FAIL \(name)  \(detail())")
        }
    }

    static let folder = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("imark-editor-\(UUID().uuidString)")

    static func fixture(_ text: String, named name: String) -> URL {
        let url = folder.appendingPathComponent(name)
        try! text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func read(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? "<unreadable>"
    }

    /// Lets the run loop turn: the watcher, the web view and the sheets all answer
    /// on the main queue, and a test that never yields sees none of it.
    static func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    static func main() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // These are the source editor's tests: they type into its NSTextView. The
        // Live editor is the default style and has its own suite
        // (Support/test-live-editor.swift).
        Settings.editorStyle = .source

        countingLines()
        modifiedLines()
        theOutlineFindsItsHeadingsInTheBuffer()
        try theEditorFollowsTheFile()
        try aSaveWillNotLandOnSomebodyElsesWork()
        try typingIsUndoneByTyping()
        try aSaveKeepsTheByteOrderMark()
        try aRecomposedLetterIsAnEdit()

        try?FileManager.default.removeItem(at: folder)
        print(failures == 0 ? "\nall good" : "\n\(failures) failing")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - The outline against a buffer

    static func entry(_ id: String, _ title: String, _ line: Int) -> TocEntry {
        TocEntry(id: id, level: 2, title: title, line: line)
    }

    static func places(_ list: [(Int, String)]) -> [HeadingPlace] {
        list.map { HeadingPlace(line: $0.0, title: $0.1) }
    }

    /// The outline is the file as last rendered; the buffer has moved on. Each
    /// entry has to find its own heading again, by title and by order, and
    /// never a longer title that happens to contain it.
    static func theOutlineFindsItsHeadingsInTheBuffer() {
        print("▸ the outline finds its headings in an unsaved buffer")
        let outline = [
            entry("intro", "Intro", 0),
            entry("usage", "Usage", 10),
            entry("advanced-usage", "Advanced Usage", 20),
            entry("examples", "Examples", 30),
            entry("examples-1", "Examples", 40),
        ]

        // Ten lines typed at the top: everything moves down by ten.
        var map = OutlineMap(outline: outline, buffer: places([
            (0, "Intro"), (20, "Usage"), (30, "Advanced Usage"), (40, "Examples"), (50, "Examples"),
        ]))
        check("a moved heading is found where it went", map.line(of: outline[1]) == 20, "\(map.line(of: outline[1]) ?? -1)")
        check("the first of two repeats is the first", map.line(of: outline[3]) == 40)
        check("the second of two repeats is the second", map.line(of: outline[4]) == 50)
        check("the editor's top line lights the heading above it", map.activeID(atOrAbove: 25) == "usage")
        check("and a repeat by its own position", map.activeID(atOrAbove: 55) == "examples-1")
        check("above every heading, nothing", map.activeID(atOrAbove: -1) == nil)

        // A near match nearer the file's line than the heading itself: the
        // longer title must not win.
        map = OutlineMap(outline: [entry("usage", "Usage", 10)], buffer: places([
            (12, "Advanced Usage"), (20, "Usage"),
        ]))
        check("a title is never matched to a longer one containing it",
              map.line(of: entry("usage", "Usage", 10)) == 20, "\(map.line(of: entry("usage", "Usage", 10)) ?? -1)")
        check("and a new heading is not one the outline knows", map.activeID(atOrAbove: 15) == nil)

        // A new repeat typed above the old ones: they are still themselves.
        map = OutlineMap(outline: outline, buffer: places([
            (0, "Intro"), (4, "Examples"), (14, "Usage"), (24, "Advanced Usage"), (34, "Examples"), (44, "Examples"),
        ]))
        check("a repeat added above keeps the old ones in order",
              map.line(of: outline[3]) == 34 && map.line(of: outline[4]) == 44,
              "\(map.line(of: outline[3]) ?? -1), \(map.line(of: outline[4]) ?? -1)")
        check("the added one lights the heading the outline has above it", map.activeID(atOrAbove: 6) == "intro")

        // A heading renamed in place.
        map = OutlineMap(outline: outline, buffer: places([
            (0, "Intro"), (8, "How to use it"), (18, "Advanced Usage"), (28, "Examples"), (38, "Examples"),
        ]))
        check("a heading renamed in place is found under its new name", map.line(of: outline[1]) == 8)
        check("and lights the outline's entry", map.activeID(atOrAbove: 9) == "usage")

        // A heading removed: the rest are still found, and the gone one lands
        // as far below its matched neighbour as it was in the file.
        map = OutlineMap(outline: outline, buffer: places([
            (0, "Intro"), (12, "Usage"), (25, "Examples"), (35, "Examples"),
        ]))
        check("with one heading removed, the repeats after it are found",
              map.line(of: outline[3]) == 25 && map.line(of: outline[4]) == 35)
        check("the removed one lands as far from its neighbour as it was",
              map.line(of: outline[2]) == 22, "\(map.line(of: outline[2]) ?? -1)")

        // A section moved, cut and pasted below another.
        map = OutlineMap(outline: outline, buffer: places([
            (0, "Intro"), (10, "Advanced Usage"), (20, "Usage"), (30, "Examples"), (40, "Examples"),
        ]))
        check("a section moved below another is found",
              map.line(of: outline[1]) == 20 && map.line(of: outline[2]) == 10,
              "\(map.line(of: outline[1]) ?? -1), \(map.line(of: outline[2]) ?? -1)")

        // Case and spacing are not a rename.
        map = OutlineMap(outline: [entry("api", "The API", 3)], buffer: places([(5, "The  api")]))
        check("case and spacing still match", map.line(of: entry("api", "The API", 3)) == 5)
    }

    // MARK: - The gutter's numbers

    /// The line the caret is on has to be counted the way the numbers beside it
    /// are drawn. Counting `\n` characters looks equivalent and is not: Swift reads
    /// `\r\n` as one character that is not a newline, so on a file saved by a
    /// Windows editor the caret lit a line further off with every break it passed.
    static func countingLines() {
        print("▸ counting lines")
        let unix = "one\ntwo\nthree\n" as NSString
        check("first line", LineGutter.lineNumber(at: 0, in: unix) == 1)
        check("second line", LineGutter.lineNumber(at: 4, in: unix) == 2)
        check("third line", LineGutter.lineNumber(at: 8, in: unix) == 3)
        check("past the end clamps", LineGutter.lineNumber(at: 9_999, in: unix) == 4,
              "\(LineGutter.lineNumber(at: 9_999, in: unix))")

        let windows = "one\r\ntwo\r\nthree\r\n" as NSString
        check("a CRLF break counts once",
              LineGutter.lineNumber(at: 5, in: windows) == 2,
              "\(LineGutter.lineNumber(at: 5, in: windows))")
        check("and again on the next one",
              LineGutter.lineNumber(at: 10, in: windows) == 3,
              "\(LineGutter.lineNumber(at: 10, in: windows))")

        check("an empty document is on line one",
              LineGutter.lineNumber(at: 0, in: "" as NSString) == 1)
    }

    /// The bars in the gutter are a diff, not a positional compare: one inserted
    /// line used to flag everything below it, which drowned the signal.
    static func modifiedLines() {
        print("▸ modified lines")
        let disk = "a\nb\nc\n"
        check("nothing changed, nothing marked",
              MarkdownEditorView.modifiedLines(current: disk, original: disk).isEmpty)
        check("one line retyped marks one line",
              MarkdownEditorView.modifiedLines(current: "a\nB\nc\n", original: disk) == [2],
              "\(MarkdownEditorView.modifiedLines(current: "a\nB\nc\n", original: disk))")
        check("a line inserted at the top does not mark the rest",
              MarkdownEditorView.modifiedLines(current: "new\na\nb\nc\n", original: disk) == [1],
              "\(MarkdownEditorView.modifiedLines(current: "new\na\nb\nc\n", original: disk))")
    }

    // MARK: - Through the window that people actually use

    /// The text view inside the editor, found the way somebody clicking into it
    /// finds it. Driving the real view rather than a seam cut into the class keeps
    /// the test honest about what typing does.
    static func buffer(of window: DocumentWindowController) -> NSTextView? {
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.isEditable { return text }
            for child in view.subviews { if let hit = find(child) { return hit } }
            return nil
        }
        guard let root = window.window?.contentView else { return nil }
        return find(root)
    }

    static func type(_ text: String, into window: DocumentWindowController) {
        guard let view = buffer(of: window) else { return check("found the buffer", false) }
        view.string = text
        // Setting a string is not typing, and only typing tells the delegate.
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: view)
    }

    static func open(_ url: URL) -> DocumentWindowController {
        let window = DocumentWindowController(url: url)
        window.window?.setFrameOrigin(NSPoint(x: -6_000, y: 0))
        window.showWindow(nil)
        spin(0.8)
        return window
    }

    /// With nothing unsaved, the editor is a reader too: somebody else's save has
    /// to land in it, or the next ⌘S writes a document from before their edit.
    static func theEditorFollowsTheFile() throws {
        print("▸ the editor follows the file")
        let url = fixture("# One\n\nOriginal.\n", named: "follows.md")
        let window = open(url)
        window.toggleEditMode(nil)
        spin(0.5)
        check("the editor opened on the file", window.content.editor.text.contains("Original."),
              window.content.editor.text)

        try "# One\n\nTheirs, saved elsewhere.\n".write(to: url, atomically: true, encoding: .utf8)
        spin(1.6)
        check("their save arrived in the buffer",
              window.content.editor.text.contains("Theirs, saved elsewhere."),
              window.content.editor.text)
        check("and nothing counts as unsaved", !window.content.editor.isDirty)
        window.close()
        spin(0.3)
    }

    /// The bug this suite exists for.
    static func aSaveWillNotLandOnSomebodyElsesWork() throws {
        print("▸ a save will not land on somebody else's work")
        let url = fixture("# Two\n\nMine to edit.\n", named: "race.md")
        let window = open(url)
        window.toggleEditMode(nil)
        spin(0.5)

        type("# Two\n\nMine to edit, with my change.\n", into: window)
        spin(0.3)
        check("the window knows it has something unsaved", window.content.editor.isDirty)

        let theirs = "# Two\n\nTheir work, which must survive.\n"
        try theirs.write(to: url, atomically: true, encoding: .utf8)
        spin(1.6)
        check("their save did not wipe the buffer",
              window.content.editor.text.contains("with my change"),
              window.content.editor.text)

        window.saveDocument(nil)
        spin(0.6)
        check("the save was refused and their work is intact", read(url) == theirs,
              read(url))
        check("and the text typed here is still on screen",
              window.content.editor.text.contains("with my change"))
        window.close()
        spin(0.3)
    }

    /// Foundation drops a byte order mark while decoding, so the buffer never holds
    /// one — and a save of the buffer used to write the file back three bytes short.
    /// A file comes back from a save as it was, but for the change.
    static func aSaveKeepsTheByteOrderMark() throws {
        print("▸ a save keeps the byte order mark")
        let mark = Data([0xEF, 0xBB, 0xBF])

        func saved(_ original: String, withMark: Bool, as name: String, edit: (String) -> String)
            -> (bytes: Data, text: String) {
            let url = folder.appendingPathComponent(name)
            try! ((withMark ? mark : Data()) + Data(original.utf8)).write(to: url)
            let window = open(url)
            window.toggleEditMode(nil)
            spin(0.5)
            let edited = edit(window.content.editor.text)
            type(edited, into: window)
            spin(0.3)
            window.saveDocument(nil)
            spin(0.6)
            window.close()
            spin(0.3)
            return ((try? Data(contentsOf: url)) ?? Data(), edited)
        }

        let withMark = saved("# Four\n\nBefore.\n", withMark: true, as: "bom.md") { $0 + "After.\n" }
        check("the mark is still the first three bytes",
              withMark.bytes.prefix(3) == mark, "\(Array(withMark.bytes.prefix(3)))")
        check("and the rest is the edited text",
              withMark.bytes.dropFirst(3) == Data(withMark.text.utf8),
              String(decoding: withMark.bytes.dropFirst(3), as: UTF8.self))

        let trivial = saved("# Five\n", withMark: true, as: "bom-trivial.md") { $0 + "\n" }
        check("a one-character change keeps it too",
              trivial.bytes.prefix(3) == mark && trivial.bytes.dropFirst(3) == Data(trivial.text.utf8),
              "\(Array(trivial.bytes.prefix(3)))")

        let plain = saved("# Six\n\nNo mark.\n", withMark: false, as: "plain.md") { $0 + "After.\n" }
        check("a file without one does not gain one",
              plain.bytes == Data(plain.text.utf8), "\(Array(plain.bytes.prefix(3)))")
    }

    /// `é` written as one code point and as `e` plus a combining accent are the
    /// same to Swift's `==` and different bytes in the file. Changing one into the
    /// other is an edit: compared as `String`s, the buffer said it had nothing
    /// unsaved, ⌘S did nothing and closing the window lost the change.
    static func aRecomposedLetterIsAnEdit() throws {
        print("▸ a recomposed letter is an edit")
        let url = fixture("Cafe\u{301}\n", named: "recomposed.md")
        let window = open(url)
        window.toggleEditMode(nil)
        spin(0.5)
        check("the editor opened clean", !window.content.editor.isDirty)

        type("Caf\u{E9}\n", into: window)
        spin(0.3)
        check("one code point for two counts as unsaved", window.content.editor.isDirty)

        window.saveDocument(nil)
        spin(0.6)
        check("and the save writes it",
              (try? Data(contentsOf: url)) == Data("Caf\u{E9}\n".utf8),
              "\(Array((try? Data(contentsOf: url)) ?? Data()))")
        window.close()
        spin(0.3)
    }

    /// ⌘Z while the file is open as text means the typing, not the app's own undo
    /// stack — which puts whole documents back and would throw away everything
    /// since the last save.
    static func typingIsUndoneByTyping() throws {
        print("▸ typing is undone by typing")
        let url = fixture("# Three\n\nAs it was.\n", named: "undo.md")
        let before = read(url)
        let window = open(url)
        window.toggleEditMode(nil)
        spin(0.5)

        guard let view = buffer(of: window) else { return check("found the buffer", false) }
        // Through the text view's own editing, so its undo manager records it.
        view.insertText("typed", replacementRange: NSRange(location: 0, length: 0))
        spin(0.3)
        check("the buffer has the typing", window.content.editor.text.hasPrefix("typed"),
              String(window.content.editor.text.prefix(20)))

        window.undoComment(nil)
        spin(0.4)
        check("undo took the typing back", !window.content.editor.text.hasPrefix("typed"),
              String(window.content.editor.text.prefix(20)))
        check("and the file was never touched", read(url) == before)
        window.close()
        spin(0.3)
    }
}
