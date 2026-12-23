// Tests for the warning before a review goes back with nothing to act on.
//
//   TEST_BIN="$(swift build --show-bin-path)"
//   mkdir -p /tmp/imark-test-send-back
//   swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
//     -Xlinker -rpath -Xlinker "$TEST_BIN" \
//     $(find Sources/Imark -name '*.swift' ! -name main.swift) \
//     $(find Sources/ImarkRender -name '*.swift') \
//     Support/test-send-back.swift -o /tmp/imark-test-send-back/run && /tmp/imark-test-send-back/run
//
// A folder of its own, because the renderer is put beside the executable to be
// served from there.
//
// The warning counted every note in the document, and the plugin leaves out the
// resolved ones. With only resolved notes left, Send Back went through without a
// word and the agent was told to revise with no notes at all.

import AppKit

@main
enum SendBackTest {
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
        .appendingPathComponent("imark-send-back-\(UUID().uuidString)")
    static let pending = folder.appendingPathComponent("pending")

    static func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    static func until(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { spin(0.05) }
        return condition()
    }

    /// The page is served from the executable's own resources, which for the
    /// app is its Resources folder and for this test is wherever swiftc put it.
    static func stageRenderer() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let built = repo.appendingPathComponent("Resources")
        guard let beside = Bundle.main.resourceURL else { return }
        for name in ["index.html", "mermaid.js", "bundle.js", "bundle.css"] {
            let target = beside.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: built.appendingPathComponent(name), to: target)
        }
    }

    static func main() throws {
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        // Never the real handshake directory: a review may be open.
        setenv("IMARK_PENDING_DIR", pending.path, 1)
        try stageRenderer()
        NSApplication.shared.setActivationPolicy(.prohibited)

        let open = "<!-- imark quote=\"first\" by=\"m\" at=\"2026-08-02T10:00Z\"\nStill open.\n-->\n"
        let done = "<!-- imark quote=\"second\" by=\"m\" at=\"2026-08-02T10:00Z\" resolved=\"2026-08-03\"\nDealt with.\n-->\n"
        let doneFile = "<!-- imark scope=\"file\" by=\"m\" at=\"2026-08-02T10:00Z\" resolved=\"2026-08-03\"\nDealt with.\n-->\n"
        let text = "The first and the second.\n\n"

        try sendBack("no notes", text, notes: 0, warns: "You haven't commented on anything.")
        try sendBack("only resolved notes", doneFile + "\n" + text + done, notes: 2,
                     warns: "Every comment here is already resolved.")
        try sendBack("an open note beside a resolved one", text + done + "\n" + open, notes: 2, warns: nil)

        try? FileManager.default.removeItem(at: folder)
        print(failures == 0 ? "\nall good" : "\n\(failures) failing")
        exit(failures == 0 ? 0 : 1)
    }

    /// Opens a document under review and presses Send Back through its own
    /// action. A warning is answered with Cancel, which must decide nothing.
    static func sendBack(_ name: String, _ text: String, notes: Int, warns: String?) throws {
        print("▸ \(name)")
        let id = UUID().uuidString
        let url = folder.appendingPathComponent("\(id).md")
        try text.write(to: url, atomically: true, encoding: .utf8)
        try JSONSerialization.data(withJSONObject: ["file": url.path, "at": "2026-08-04T10:00:00Z"])
            .write(to: pending.appendingPathComponent("\(id).json"))

        let window = DocumentWindowController(url: url)
        window.window?.setFrameOrigin(NSPoint(x: -6_000, y: 0))
        window.showWindow(nil)
        spin(1.0)
        check("every note is still counted", until { window.noteCount == notes }, "\(window.noteCount)")

        var warning: String?
        let answer = Timer(timeInterval: 0.1, repeats: true) { _ in
            guard let panel = NSApp.modalWindow else { return }
            warning = labels(in: panel.contentView).joined(separator: "\n")
            NSApp.stopModal(withCode: .alertSecondButtonReturn)
        }
        RunLoop.current.add(answer, forMode: .modalPanel)
        window.sendReviewBack(nil)
        answer.invalidate()

        if let warns {
            check("it warns, and says why", warning?.contains(warns) == true, warning ?? "no warning")
            check("Cancel sends nothing", Review.decision(for: url) == nil)
        } else {
            check("it does not warn", warning == nil, warning ?? "")
            check("it goes back", Review.decision(for: url) == .requestChanges)
        }
        // Past the moment a decided window takes to close itself.
        spin(0.7)
        window.close()
        spin(0.3)
    }

    static func labels(in view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { labels(in: $0) }
    }
}
