import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Keyed by nothing on purpose: a window's document changes as you follow
    // links, so identity has to be asked for rather than remembered.
    private var controllers: [DocumentWindowController] = []

    private var welcome: WelcomeWindowController?
    private var cascadePoint = NSPoint.zero

    func applicationDidFinishLaunching(_ notification: Notification) {
        // First, before anything writes a default: it tells an update from a
        // fresh install by whether earlier preferences exist.
        StarPrompt.noteLaunch()
        Menu.install()
        Settings.applyThemeToApp()
        MenuBarItem.shared.sync()
        NSApp.activate(ignoringOtherApps: true)
        // Launch Services delivers documents just after this callback, so give
        // it a beat before deciding the app was opened empty — otherwise the
        // welcome window flashes on every double-click.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.showWelcomeIfEmpty()
        }
        // Written straight away, and said a moment later. An agent could be
        // reading the skill at any time, so the files are not left stale while a
        // timer runs; the sentence about it can wait for the window.
        refreshAgentFiles()
        // Well after launch: an update window that beats the document to the
        // screen makes the update feel more important than the reading.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            Updates.start()
        }
    }

    // MARK: - Agent files

    /// The agent files are copies that live in other programs' folders, and a
    /// copy goes stale. Imark does not install itself, so the first launch of a
    /// new version is the first moment new code runs and the only place the
    /// refresh can happen. See AgentSetup.refresh for what it will and will not
    /// overwrite.
    private func refreshAgentFiles() {
        guard Settings.agentFilesVersion != Updates.current else { return }
        // Nothing of ours out there to bring forward. Left unrecorded on
        // purpose, so the day somebody does set up, the next launch checks.
        guard AgentSetup.hasInstalledFiles else { return }
        guard let report = try? AgentSetup.refresh() else { return }
        Settings.agentFilesVersion = Updates.current
        // Copies replaced by newer copies of the same thing is the whole point
        // of the refresh, and nobody asked for a dialog about it. The one case
        // worth a sentence is a file left alone, because that one leaves the
        // person with something only they can decide.
        guard !report.kept.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.reportKeptAgentFiles(report)
        }
    }

    /// The files somebody edited themselves, said once: their copy stays, and it
    /// is now a version behind the app that reads it. Not phrased as a failure —
    /// nothing failed, and keeping their work was the right thing to do — but
    /// they are the only ones who can decide what to do about the difference.
    private func reportKeptAgentFiles(_ report: AgentSetup.Refresh) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func list(_ files: [URL]) -> String {
            files
                .map { $0.path.replacingOccurrences(of: home, with: "~") }
                .joined(separator: "\n")
        }

        // One file or several changes every clause in these sentences, so both
        // are written out whole rather than stitched together from fragments.
        // Stitched, the singular came out as "These has changes of your own in
        // it", which is what reading it on screen showed.
        let one = report.kept.count == 1
        var lines = [
            one
                ? String(format: NSLocalizedString("Imark %@ has newer instructions for your coding agents. This file has changes of your own in it, so Imark left it exactly as it was:", comment: ""), String(describing: Updates.current))
                : String(format: NSLocalizedString("Imark %@ has newer instructions for your coding agents. These files have changes of your own in them, so Imark left them exactly as they were:", comment: ""), String(describing: Updates.current)),
            "",
            list(report.kept),
            "",
            one
                ? NSLocalizedString("Your agent goes on reading your version, so it is following the older instructions. Imark's own copy is inside the app, in Contents/Resources/agent, if you want to bring your changes across.", comment: "")
                : NSLocalizedString("Your agent goes on reading your versions, so it is following the older instructions. Imark's own copies are inside the app, in Contents/Resources/agent, if you want to bring your changes across.", comment: ""),
        ]
        if !report.updated.isEmpty {
            lines += [
                "",
                report.updated.count == 1
                    ? NSLocalizedString("The other file was still Imark's own, untouched, so it was brought up to date.", comment: "")
                    : NSLocalizedString("The other files were still Imark's own, untouched, so they were brought up to date.", comment: ""),
            ]
        }

        let alert = NSAlert()
        alert.messageText = report.kept.count == 1
            ? NSLocalizedString("One agent file was left as you had it", comment: "")
            : String(format: NSLocalizedString("%@ agent files were left as you had them", comment: ""), String(describing: report.kept.count))
        alert.informativeText = lines.joined(separator: "\n")
        alert.runModal()
    }

    @MainActor @objc func checkForUpdates(_ sender: Any?) { Updates.checkNow() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcomeIfEmpty() }
        return true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        showWelcomeIfEmpty()
        return true
    }

    private func showWelcomeIfEmpty() {
        guard controllers.isEmpty else { return }
        if let welcome {
            welcome.showWindow(nil)
            return
        }
        let controller = WelcomeWindowController()
        controller.onOpen = { [weak self] urls in
            for url in urls { self?.open(url) }
        }
        welcome = controller
        controller.showWindow(nil)
    }

    private func dismissWelcome() {
        welcome?.close()
        welcome = nil
    }

    /// Launch Services hands us documents here — Finder double-click, drag onto
    /// the Dock icon, and `open -a Imark file.md` all land in this method.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Settings.quitsWithLastWindow
    }

    /// ⌘Q does not go through `windowShouldClose`, so without this a window with
    /// unsaved text in the editor was thrown away silently — the one path out of
    /// the app that never asked.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for controller in controllers {
            controller.window?.makeKeyAndOrderFront(nil)
            guard controller.mayLeaveDocument() else { return .terminateCancel }
        }
        return .terminateNow
    }

    // MARK: - Windows

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// `host` asks for the document to land as a tab beside that window rather
    /// than wherever the window server would have put it. Said outright instead
    /// of left to `tabbingMode`, which answers to a system-wide preference we
    /// do not get to see and should not be second-guessing.
    func open(_ url: URL, asTabIn host: NSWindow? = nil) {
        let key = url.resolvingSymlinksInPath().standardizedFileURL
        dismissWelcome()

        // Opening the same file twice brings the existing window forward
        // instead of stacking duplicates (F2).
        if let existing = windows(showing: key).first {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }

        let controller = makeController(for: key)
        defer { StarPrompt.documentOpened(in: controller.content.view) }

        // Added to the group before it is shown: ordering it front first makes
        // it a window for an instant, and it keeps that window's shadow and
        // frame after joining.
        if let host, let window = controller.window {
            host.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        } else {
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)

            // Every document window restores the same autosaved frame, so
            // without this a second document lands exactly on top of the first
            // and looks like nothing happened. A window that joined a tab group
            // has no frame of its own to move, so cascading it would fight the
            // tab bar.
            if controllers.count > 1, let window = controller.window, window.tabGroup == nil {
                cascadePoint = window.cascadeTopLeft(from: cascadePoint)
            }
        }
        if !Review.isTemporary(key) { NSDocumentController.shared.noteNewRecentDocumentURL(key) }
    }

    /// A second window on the document `source` is showing, for reading two
    /// parts of it at once. The one way past the rule in `open`, and only
    /// because it was asked for by name. Each window has its own place on the
    /// page; both follow the file, so a save or a comment in one shows in the
    /// other.
    func openAnotherWindow(beside source: DocumentWindowController) {
        let controller = makeController(for: source.url, at: source.scrollOffset)
        guard let window = controller.window, let original = source.window else { return }

        // The same size, a step down and to the right, so it is plainly a
        // second window. A full-screen window's frame is the whole display,
        // which is no size to give one that is not.
        if !original.styleMask.contains(.fullScreen) {
            window.setFrame(original.frame, display: false)
            window.cascadeTopLeft(from: original.cascadeTopLeft(from: .zero))
        }

        // "Prefer tabs: always" would fold this into the window it came from,
        // and two tabs cannot be looked at side by side. Only while it opens:
        // afterwards it can be merged and dragged like any other.
        window.tabbingMode = .disallowed
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.tabbingMode = .automatic
    }

    /// Every window on this document, the frontmost first. The file is compared
    /// resolved: following a link can leave a window on another spelling of it.
    func windows(showing url: URL) -> [DocumentWindowController] {
        func resolved(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }
        let key = resolved(url)
        let order = NSApp.orderedWindows
        // A minimised window or a tab at the back may not be in the order; last.
        func depth(_ controller: DocumentWindowController) -> Int {
            controller.window.flatMap(order.firstIndex(of:)) ?? .max
        }
        return controllers.filter { resolved($0.url) == key }.sorted { depth($0) < depth($1) }
    }

    private func makeController(for url: URL, at offset: Double = 0) -> DocumentWindowController {
        let controller = DocumentWindowController(url: url, at: offset)
        controller.onClose = { [weak self, weak controller] in
            self?.controllers.removeAll { $0 === controller }
        }
        controllers.append(controller)
        return controller
    }

    /// Greys out the menu item once Imark already owns .md — offering to do
    /// something that is already done is just noise. Same for the command,
    /// which says where it went the first time and has nothing to add after.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(makeDefaultHandler(_:)) {
            return !MarkdownType.imarkIsDefault
        }
        if item.action == #selector(installCommandLineTool(_:)) {
            return !CommandLineTool.isInstalled
        }
        return true
    }

    /// Puts `imark` on the PATH, after saying exactly which file it is about to
    /// write and where. It writes outside Imark's own container, which is
    /// something to ask about rather than announce afterwards.
    @objc func installCommandLineTool(_ sender: Any?) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let target = CommandLineTool.destination.path
        let shown = target.replacingOccurrences(of: home, with: "~")
        let directory = CommandLineTool.destination.deletingLastPathComponent().path
            .replacingOccurrences(of: home, with: "~")

        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Install the imark command?", comment: "")
        alert.informativeText = [
            NSLocalizedString("This links:", comment: ""),
            "",
            shown,
            "",
            NSLocalizedString("`imark notes.md` then opens a document in the copy of Imark you are already running, and brings it forward if it is open. Deleting that one link undoes it.", comment: ""),
            CommandLineTool.mayNeedPathSetup
                ? String(format: NSLocalizedString("\nIf your terminal cannot find it, add %@ to PATH and open a new terminal.", comment: ""), String(describing: directory))
                : "",
        ].joined(separator: "\n")
        alert.addButton(withTitle: NSLocalizedString("Install", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try CommandLineTool.install()
            let done = NSAlert()
            done.messageText = NSLocalizedString("The imark command is installed.", comment: "")
            done.informativeText = CommandLineTool.mayNeedPathSetup
                ? String(format: NSLocalizedString("Try `imark notes.md` in a terminal. If it cannot find the command, add %@ to PATH and open a new terminal.", comment: ""), String(describing: directory))
                : NSLocalizedString("Try `imark notes.md` in a terminal.", comment: "")
            done.runModal()
        } catch {
            let failure = NSAlert()
            failure.messageText = NSLocalizedString("Imark couldn't install the command.", comment: "")
            failure.informativeText = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            failure.runModal()
        }
    }

    @objc func makeDefaultHandler(_ sender: Any?) {
        MarkdownType.makeImarkDefault { ok in
            let alert = NSAlert()
            alert.messageText = ok
                ? NSLocalizedString("Imark is now the default for .md", comment: "")
                : NSLocalizedString("Couldn't change the default app", comment: "")
            alert.informativeText = ok
                ? NSLocalizedString("Double-clicking a markdown file in the Finder opens it here.", comment: "")
                : NSLocalizedString("Use Get Info on a .md file → Open with → Change All.", comment: "")
            alert.alertStyle = ok ? .informational : .warning
            alert.runModal()
        }
    }

    @objc func showShortcuts(_ sender: Any?) { ShortcutsPanel.toggle() }

    /// The tip jar. `utm_source` tells the Buy Me a Coffee dashboard which app the visit came from.
    @objc func buyCoffee(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://buymeacoffee.com/migsilva?utm_source=imark-app")!)
    }

    @objc func showSettings(_ sender: Any?) { PreferencesWindowController.show() }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = MarkdownType.contentTypes
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url) }
    }
}

/// The windows that were open at the last quit. AppKit decides whether to ask,
/// from "Close windows when quitting an application" in System Settings, and
/// puts each window back where it was.
extension AppDelegate: NSWindowRestoration {
    static func restoreWindow(
        withIdentifier identifier: NSUserInterfaceItemIdentifier,
        state: NSCoder,
        completionHandler: @escaping (NSWindow?, Error?) -> Void
    ) {
        // Not through `open`, which would fold two windows on one document into
        // one and count the document as opened again.
        let url = DocumentWindowController.document(in: state)
        let delegate = NSApp.delegate as? AppDelegate
        completionHandler(url.flatMap { delegate?.makeController(for: $0).window }, nil)
    }
}
