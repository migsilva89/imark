import AppKit
import ImarkRender

final class DocumentWindowController: NSWindowController, NSWindowDelegate {
    private(set) var url: URL
    var onClose: (() -> Void)?

    private let split = NSSplitViewController()
    private let sidebar = SidebarViewController()
    let content = ContentViewController()
    private var sidebarItem: NSSplitViewItem!

    private let selectionPopover = SelectionPopover()
    private var selection: Selection?
    /// The file as it was when we read it, and the moment we last wrote it
    /// ourselves — one guards against clobbering somebody else's edit, the
    /// other stops our own write from being announced as an outside change.
    private var stamp: Comments.Stamp?
    private var lastWrite = Date.distantPast
    /// A snapshot of the whole document before each change, which is what makes
    /// undo work the same for writing, editing and deleting a note. Documents
    /// are capped at 5 MB and the stack at ten, so this stays small.
    private var undoStack = UndoStack()
    /// Set while the composer is editing a note rather than writing a new one.
    private var editingNote: ClosedRange<Int>?
    /// Whether the window is showing the file as text instead of as a page. A
    /// window opens reading, always: this is not remembered between documents or
    /// launches, because reading is what the app is for.
    private(set) var editMode = false
    private let commentsList = CommentsList()
    private var notes: [NoteSummary] = []
    private(set) var noteCount = 0
    /// The notes still asking for something, which are the ones a review sends:
    /// the plugin leaves resolved notes out of what it hands the agent.
    var openNoteCount: Int { notes.filter { !$0.resolved }.count }
    /// Set while the composer is open for a note about the document rather than
    /// about anything in it. There is no selection behind such a note, so the
    /// save path has nothing else to tell them apart by.
    /// Reachable from Support/test-undo.swift, which drives a whole comment
    /// through this controller rather than through the popover and the WebView.
    /// A file note is the one kind that needs no selection, which makes it the
    /// cheapest way to put a real change on the undo stack from a test.
    var composingFileNote = false
    private(set) var reviewingComments = false

    private var watcher: FileWatcher?

    /// A step of history: a document, and how far down it the reader was. The
    /// offset is what makes a jump inside one file a step as much as a link to
    /// another — and what brings Back to the paragraph you left, not the top.
    private struct Place {
        let url: URL
        let offset: Double
    }

    private var back: [Place] = []
    private var forward: [Place] = []
    /// Where the page is, as the renderer last reported it. Kept
    /// here because leaving is decided on this side, and the page cannot be
    /// asked synchronously on the way out.
    private(set) var scrollOffset: Double = 0
    private var here: Place { Place(url: url, offset: scrollOffset) }

    /// Documents past this size would lock the web view up; render a prefix and
    /// say so instead of beachballing.
    private static let sizeLimit = 5 * 1_024 * 1_024

    /// `offset` is how far down the page the window opens.
    init(url: URL, at offset: Double = 0) {
        self.url = url

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_140, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // The document runs the full height of the window and slides under the
        // toolbar, which carries its own blur. A solid strip cuts a reading
        // window in two; a blurred one says there is more page up there.
        window.titlebarAppearsTransparent = true
        // Obeys "prefer tabs when opening documents", which is somebody's
        // stated preference and not ours to override. It only governs windows
        // the system groups on its own: ⌘-clicking a file in the sidebar asks
        // for its tab outright, and that still works at every setting. What
        // this gives up is Finder double-clicks tabbing for people who left
        // the preference on its default of full screen only.
        window.tabbingMode = .automatic
        // Every document window joins the same group. Without an identifier
        // macOS groups by class name, which happens to work here and would stop
        // working the moment a second kind of window wanted tabs.
        window.tabbingIdentifier = "ImarkDocument"
        // macOS reopens it at the next launch, when its own setting says to.
        window.identifier = NSUserInterfaceItemIdentifier("ImarkDocument")
        window.restorationClass = AppDelegate.self

        super.init(window: window)

        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 260
        sidebarItem.maximumThickness = 420
        sidebarItem.preferredThicknessFraction = 0.26
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = Settings.sidebarCollapsed

        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))

        // Assigning a content view controller resizes the window to the view's
        // fitting size, which for autolayout-only views is nothing. Restore a
        // real size first, then let the autosaved frame win if there is one.
        window.contentViewController = split
        window.minSize = NSSize(width: 680, height: 420)
        window.setContentSize(NSSize(width: 1_140, height: 800))
        window.center()
        window.setFrameAutosaveName("ImarkDocument")
        window.delegate = self

        // A popover belongs to the document under it. Switching tabs hides the
        // window but leaves the popover floating over whatever is now on top,
        // still editing a note in a file you can no longer see. Occlusion is
        // the right signal: a popover taking key status does not change it,
        // while a tab going to the back does.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(visibilityChanged),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: window
        )
        // Settings belong to the app, not to a window. Applying them where they
        // were changed left every other open document on the old value until it
        // happened to re-render.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsChanged),
            name: Settings.changed,
            object: nil
        )

        buildToolbar()

        content.documentPath = url.path
        content.onMessage = { [weak self] in self?.handle($0) }
        content.onOpenLink = { [weak self] link in
            // Only an editor on screen follows links; one still answering from
            // behind the preview has nothing to say.
            guard let self, self.editMode else { return }
            guard let message = Self.liveLinkMessage(link, from: self.url) else { return NSSound.beep() }
            self.handle(message)
        }
        // Through the content controller rather than onto `content.editor`: there
        // are two editors, and the Live one is not built until it is first used.
        content.onEditorEdit = { [weak self] in self?.editorChanged() }
        content.onEditorSave = { [weak self] in self?.saveDocument(nil) }
        content.onFindClosed = { [weak self] in
            guard let self else { return }
            // Back to whatever was being searched: the find bar is the Live
            // editor's while it is up.
            if self.editMode { self.content.editor.focus() }
            else { self.window?.makeFirstResponder(self.content.renderer) }
        }
        selectionPopover.onSaveComment = { [weak self] body, colour in
            self?.saveComment(body, colour: colour)
        }
        content.onShowComments = { [weak self] anchor in
            guard let self else { return }
            self.commentsList.show(self.notes, from: anchor)
        }
        commentsList.onSelect = { [weak self] index in
            self?.content.renderer.revealNote(index)
        }

        sidebar.onSelectHeading = { [weak self] entry in self?.selectHeading(entry) }
        // The page says which heading is current as it scrolls; while editing
        // the page is hidden, and the editor's top line says it instead.
        content.onEditorScroll = { [weak self] in self?.followEditor() }
        sidebar.onSelectFile = { [weak self] url in self?.show(url, pushingHistory: true) }
        sidebar.onOpenFileInTab = { [weak self] url in
            guard let window = self?.window else { return }
            (NSApp.delegate as? AppDelegate)?.open(url, asTabIn: window)
        }

        applySettings()
        // Left, same as the preview panel: the rail lives inside the web view,
        // which already starts to the right of the sidebar, so it never collides
        // with it — and one consistent position beats one clever one.
        content.renderer.setRail("left")

        show(url, pushingHistory: false, at: offset)

        // Without this nothing holds focus and the arrow keys do nothing until
        // you click into the document first.
        DispatchQueue.main.async { [weak self] in self?.content.renderer.focus() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: - Loading

    /// `offset` is where the page lands: the top for a document being opened,
    /// where the reader left it for a step Back or Forward. `anchor` is the
    /// heading a link to the document named, which wins when it is there.
    func show(_ target: URL, pushingHistory: Bool, at offset: Double = 0, anchor: String? = nil) {
        // Another document in the same window means this one is being put down.
        guard mayLeaveDocument() else { return }
        // It goes down reading: an editor left open on a file you are no longer
        // looking at is a buffer waiting to be written over the wrong thing. The
        // question about unsaved text was asked on the line above, so this only
        // has to put the mode back.
        if editMode {
            editMode = false
            applyEditMode()
        }
        if pushingHistory {
            back.append(here)
            forward.removeAll()
        }
        url = target
        previewLine = nil
        content.documentPath = target.path
        scrollOffset = offset
        window?.title = target.lastPathComponent
        window?.representedURL = target
        window?.isRestorable = !Review.isTemporary(target)
        window?.invalidateRestorableState()
        content.setStatus(path: target)
        // One document's folded sections should not carry over to the next.
        sidebar.resetOutlineState()
        refreshSiblings()
        load(landingAt: offset, anchor: anchor)

        watcher = FileWatcher(url: target) { [weak self] event in
            guard let self else { return }
            switch event {
            case .changed:
                // Our own atomic save trips the watcher; announcing it as an
                // outside change would be a lie and would fight the reload we
                // are already doing.
                guard Date().timeIntervalSince(self.lastWrite) > 1.0 else { return }
                // Following the file is the reason this app exists, and also the
                // one thing that could erase what somebody typed. With unsaved text
                // in the editor it stands still and says so in the status bar; the
                // save will refuse on its own when it comes.
                guard !self.content.editor.isDirty else {
                    return self.content.flashChangedOnDisk()
                }
                self.load()
                self.content.flashReloaded()
            case .vanished:
                self.showVanished()
            }
        }
    }

    /// `offset` nil keeps the place on the page, which is what a reload wants.
    private func load(landingAt offset: Double? = nil, anchor: String? = nil) {
        // Asked again from disk: a different document, or the same one after an
        // edit, may have stopped being a review — and the toolbar is built from
        // the answer.
        Review.forget()
        buildToolbar()
        // The toolbar is rebuilt on every load, which resets the pencil to its
        // off face while the window is still in editing mode.
        refreshEditButton()

        guard let source = try? String(contentsOf: url, encoding: .utf8) else {
            content.renderer.render(
                markdown: String(format: NSLocalizedString("# Can't read this file\n\n`%@`\n\nIt exists, but it isn't UTF-8 text.", comment: ""), String(describing: url.path)),
                path: url.path
            )
            return
        }
        var text = source

        if text.utf8.count > Self.sizeLimit {
            let prefix = String(decoding: Array(text.utf8.prefix(Self.sizeLimit)), as: UTF8.self)
            text = prefix + NSLocalizedString("\n\n---\n\n> **Truncated.** Above 5 MB Imark shows only the beginning.", comment: "")
        }

        stamp = Comments.Stamp(of: url)
        // The editor follows the file as well, and gets the file itself rather than
        // the copy truncated above for rendering. Without this the buffer kept the
        // text from whenever editing began while `stamp` moved on with the reload,
        // so the next save passed the staleness check and wrote a stale document
        // over somebody else's edit.
        //
        // Only when there is nothing unsaved: the caller checked that before
        // reloading at all, and this is the second lock on the same door.
        //
        // A reload, so the editor keeps its caret line and its top line: a file
        // somebody else is saving every few seconds should not throw the view
        // back to the top each time.
        if editMode, !content.editor.isDirty { content.reloadEditor(source) }
        content.renderer.render(markdown: text, path: url.path, scroll: offset, anchor: anchor)
    }

    private func showVanished() {
        content.renderer.render(
            markdown: String(format: NSLocalizedString("# This file no longer exists\n\n`%@`", comment: ""), String(describing: url.path)),
            path: url.path
        )
    }

    private func refreshSiblings() {
        let folder = url.deletingLastPathComponent()
        let found = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let markdown = found
            .filter(MarkdownType.matches)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        // Recently opened markdown from anywhere, minus what is already listed
        // as a neighbour — the sibling list is only useful inside a doc folder.
        let siblings = Set(markdown)
        let recents = RecentDocuments.urls
            .filter { $0 != url && !siblings.contains($0) }
            .prefix(5)

        sidebar.update(files: markdown, current: url, recents: Array(recents))
    }

    /// The heading the outline has lit.
    var activeHeadingID: String? { sidebar.activeID }

    /// An outline click. While editing, the page is hidden and its anchors go
    /// nowhere: the heading's line goes to whichever editor is on screen.
    func selectHeading(_ entry: TocEntry) {
        if content.isEditing {
            content.revealInEditor(entry)
            sidebar.setActive(entry.id)
        } else {
            content.renderer.scrollTo(anchor: entry.id)
        }
    }

    private func followEditor() {
        if let id = content.activeHeading() { sidebar.setActive(id) }
    }

    // MARK: - Messages

    private func handle(_ message: RendererMessage) {
        switch message {
        case .toc(let entries):
            // Kept by the content pane too, for following the editor.
            content.outline = entries
            sidebar.update(toc: entries)
            if content.isEditing { followEditor() }

        case .active(let id):
            // The hidden page, rendered again when the file changes under an
            // editor with nothing unsaved, is not where the reader is.
            guard !content.isEditing else { break }
            sidebar.setActive(id)

        case .meta(let words, let minutes):
            content.setStatus(words: words, minutes: minutes)

        case .jumped(let from, let to):
            // The outline still scrolls the page while the editor is on top of
            // it, and a move nobody could see is not one to go Back through.
            guard !editMode else { break }
            back.append(Place(url: url, offset: from))
            forward.removeAll()
            // Where the page is going. Its own report of that comes with the
            // next frame, and a Back pressed first has to leave the heading for
            // Forward, not the place the link was followed from.
            scrollOffset = to

        case .scrolled(let offset):
            scrollOffset = offset

        case .wikilinks(let targets):
            let dead = targets.filter { LinkRouter.resolveWiki($0, from: url) == nil }
            if !dead.isEmpty { content.renderer.markMissingWikiLinks(dead) }

        case .openExternal(let target):
            openExternal(target)

        case .openLocal(let path, let anchor):
            let target = URL(fileURLWithPath: path)
            if MarkdownType.matches(target), FileManager.default.fileExists(atPath: path) {
                // A heading in the document already open is a jump inside it,
                // not another visit: no reload, and Back is the place it left.
                if let anchor, target.standardizedFileURL == url.standardizedFileURL {
                    content.renderer.scrollTo(anchor: anchor)
                } else {
                    show(target, pushingHistory: true, anchor: anchor)
                }
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([target])
            }

        case .openWiki(let name):
            if let target = LinkRouter.resolveWiki(name, from: url) {
                show(target, pushingHistory: true)
            } else {
                NSSound.beep()
            }

        case .selection(let found):
            selection = found
            // The `+` in the margin is already a request to write, including
            // when it points at a list item or table cell and carries their
            // words as the quote. Translate and Search stay on a hand-made
            // selection and in the page's context menu.
            if found.directComment {
                selectionPopover.compose(
                    existing: "", colour: Settings.noteColour,
                    at: found.rect, in: content.renderer
                )
            } else {
                selectionPopover.show(text: found.text, at: found.rect, in: content.renderer)
            }

        case .selectionCleared:
            selection = nil
            selectionPopover.dismiss()

        case .noteCommand(let command):
            perform(command)

        case .task(let line, let checked):
            setTask(line: line, checked: checked)

        case .comments(let found, let reviewing):
            notes = found
            noteCount = found.count
            reviewingComments = reviewing
            content.setStatus(comments: found.count)
            // The renderer is the one that knows whether review mode survived
            // this render, and switching documents changes whether there is
            // anything to review at all.
            refreshCommentsButton()
            if found.isEmpty { commentsList.dismiss() }

        case .rendered:
            // Back from editing: the block the editor had at its top goes to
            // the top of the page.
            if let line = previewLine, !editMode {
                previewLine = nil
                content.renderer.scrollTo(line: line)
            }

        case .ready, .find:
            break
        }
    }

    /// What a ⌘-click in the Live editor asks for, as the message the preview's
    /// own links produce, so both go through one path in the window.
    ///
    /// The preview's page resolves a relative href while it renders; the editor
    /// shows the text as written, so it is resolved here, the same way: against
    /// the folder holding the document, with `?query` dropped (it is for a web
    /// server) and the `#heading` kept apart, still percent-encoded, which is how
    /// `openLocal` expects it. Nil when there is nowhere to go — a link to a
    /// heading in this document, which the editor does not scroll to yet, or an
    /// href that is not a URL at all. The open document itself is the same: a link
    /// to it, with or without a heading, goes nowhere while it is being edited.
    static func liveLinkMessage(_ link: LiveEditorView.Link, from document: URL) -> RendererMessage? {
        switch link {
        case .wiki(let target):
            return .openWiki(target)

        case .href(let href):
            if href.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil {
                guard let url = URL(string: href) else { return nil }
                return .openExternal(url)
            }
            let hash = href.firstIndex(of: "#")
            var path = String(hash.map { href[..<$0] } ?? href[...])
            let anchor = hash.map { String(href[href.index(after: $0)...]) } ?? ""
            if let query = path.firstIndex(of: "?") { path = String(path[..<query]) }
            guard !path.isEmpty else { return nil }
            path = path.removingPercentEncoding ?? path
            let file = path.hasPrefix("/")
                ? URL(fileURLWithPath: path)
                : URL(fileURLWithPath: path, relativeTo: document.deletingLastPathComponent())
            // The document being edited is not a destination: `openLocal` on it
            // would scroll the preview, which is hidden, or reload it out of
            // edit mode.
            if file.standardizedFileURL == document.standardizedFileURL { return nil }
            return .openLocal(path: file.standardizedFileURL.path, anchor: anchor.isEmpty ? nil : anchor)
        }
    }

    /// A link out of the document. Opening one used to be `NSWorkspace.open`
    /// on whatever the href said, and the page passes on every scheme but its
    /// own — so a link could start an app, or run a program sitting on the disk,
    /// in one click. See `LinkRouter.external` for what goes straight through.
    private func openExternal(_ target: URL) {
        switch LinkRouter.external(target) {
        case .open:
            NSWorkspace.shared.open(target)
        case .local(let path):
            // Spelled as file:// rather than as a path, and still a file on this
            // Mac: a document opens here, anything else is shown in the Finder.
            guard !path.isEmpty else { return NSSound.beep() }
            let anchor = target.fragment ?? ""
            handle(.openLocal(path: path, anchor: anchor.isEmpty ? nil : anchor))
        case .ask:
            // Nothing on this Mac answers to it, so there is nothing to ask.
            guard let app = NSWorkspace.shared.urlForApplication(toOpen: target) else {
                return NSSound.beep()
            }
            confirmOpening(target, with: app)
        }
    }

    private func confirmOpening(_ target: URL, with app: URL) {
        guard let window else { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Open this link in %@?", comment: ""), String(describing: FileManager.default.displayName(atPath: app.path)))
        alert.informativeText = String(format: NSLocalizedString("%@\n\nThe link comes from the document, and opening it hands it to another app.", comment: ""), target.absoluteString)
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("Open", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        // Return is not the way to agree to something a document asked for.
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            NSWorkspace.shared.open(target)
        }
    }

    /// Starts a note about the document rather than about anything in it.
    func beginFileNote() {
        // A note is written straight into the file, and with a buffer open the
        // file is the buffer's to write.
        guard !editMode else { return NSSound.beep() }
        selection = nil
        editingNote = nil
        composingFileNote = true
        content.renderer.clearSelection()
        let view = content.renderer
        // A thin strip across the top of the page: there is nothing to point at,
        // and a popover in the middle of the text would look like it belonged to
        // whatever it happened to cover.
        let rect = NSRect(x: view.bounds.midX - 40, y: view.bounds.maxY - 12, width: 80, height: 1)
        selectionPopover.compose(existing: "", colour: Settings.noteColour, at: rect, in: view)
    }

    /// Writes the note into the file, immediately after the block the selection
    /// came from. This is the first thing Imark does that changes a document, so
    /// it goes through an atomic replace and refuses to write over a file that
    /// moved underneath it.
    func saveComment(_ body: String, colour: NoteColour) {
        // The composer is put away when editing starts; this is the second lock.
        // A write here would move `stamp` under the buffer, and the buffer's next
        // save would then pass the staleness check over the note it never saw.
        guard !editMode else { return selectionPopover.dismiss() }
        if let range = editingNote {
            return updateComment(body, colour: colour, at: range)
        }
        let fileNote = composingFileNote
        composingFileNote = false
        guard fileNote || selection?.block != nil else {
            selectionPopover.reportCommentFailure(NSLocalizedString("Couldn't tell where that selection came from", comment: ""))
            return
        }
        do {
            snapshot(NSLocalizedString("Undo Comment", comment: ""))
            let index = try Comments.insert(
                quote: fileNote ? "" : (selection?.text ?? ""),
                body: body,
                colour: colour,
                after: selection?.block?.end ?? 0,
                occurrence: selection?.occurrence ?? 1,
                by: Settings.authorName,
                on: Date(),
                scope: fileNote ? .file : .block,
                into: url,
                expecting: stamp
            )
            lastWrite = Date()
            sealSnapshot()
            selectionPopover.dismiss()
            content.renderer.clearSelection()
            load()
            // After the re-render, not before: the note does not exist in the
            // DOM until the document has been rebuilt from the new file.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.content.renderer.revealNote(index)
            }
        } catch {
            undoStack.discardLast()
            selectionPopover.reportCommentFailure(
                (error as? LocalizedError)?.errorDescription ?? NSLocalizedString("Couldn't save the comment", comment: "")
            )
        }
    }

    /// Edit and delete, asked for from the note's own card.
    private func perform(_ command: NoteCommand) {
        // The page is behind the editor while it is open, and a delete is a
        // write to the file under the buffer.
        guard !editMode else { return }
        switch command.kind {
        case .edit:
            editingNote = command.lines
            selectionPopover.quotedText = command.quote
            selectionPopover.compose(
                existing: command.text,
                colour: NoteColour(attribute: command.colour),
                at: command.rect,
                in: content.renderer
            )

        case .delete:
            do {
                snapshot(NSLocalizedString("Undo Delete Comment", comment: ""))
                try Comments.remove(lines: command.lines, from: url, expecting: stamp)
                finishWrite()
            } catch {
                undoStack.discardLast()
                report(error, title: NSLocalizedString("Couldn't delete that comment", comment: ""))
            }
        }
    }

    private func updateComment(_ body: String, colour: NoteColour, at range: ClosedRange<Int>) {
        editingNote = nil
        guard !editMode else { return selectionPopover.dismiss() }
        do {
            snapshot(NSLocalizedString("Undo Edit Comment", comment: ""))
            try Comments.update(lines: range, body: body, colour: colour, in: url, expecting: stamp)
            selectionPopover.dismiss()
            finishWrite()
        } catch {
            undoStack.discardLast()
            selectionPopover.reportCommentFailure(
                (error as? LocalizedError)?.errorDescription ?? NSLocalizedString("Couldn't save the comment", comment: "")
            )
        }
    }

    /// A box in a task list was pressed. Written like a comment — the same
    /// check that the file has not moved, the same atomic replace, the same ⌘Z —
    /// and the page shows the tick once it is in the file, never before.
    private func setTask(line: Int, checked: Bool) {
        // The page is behind the editor while it is open.
        guard !editMode else { return }
        do {
            snapshot(checked ? NSLocalizedString("Undo Check Item", comment: "") : NSLocalizedString("Undo Uncheck Item", comment: ""))
            try Comments.setTask(line: line, checked: checked, in: url, expecting: stamp)
            finishWrite()
        } catch {
            undoStack.discardLast()
            report(error, title: checked ? NSLocalizedString("Couldn't check that item", comment: "") : NSLocalizedString("Couldn't uncheck that item", comment: ""))
        }
    }

    // MARK: - Editing the document

    /// ⌘E, and the menu item that carries the tick.
    @objc func toggleEditMode(_ sender: Any?) {
        setEditMode(!editMode)
    }

    /// ⇧⌘E: Live Preview and source trade places while editing, the buffer and
    /// its unsaved changes going across with it. For this window, until editing
    /// ends; the setting is what the next session starts in.
    @objc func toggleEditorStyle(_ sender: Any?) {
        guard editMode else { return NSSound.beep() }
        content.switchEditorStyle()
        editorChanged()
    }

    /// The switch in the toolbar: reading on the left, the pencil on the right.
    @objc func chooseMode(_ sender: NSSegmentedControl) {
        setEditMode(sender.selectedSegment == 1)
    }

    /// Entering editing reads the file again — the page may have been rendered
    /// from a copy that is minutes old. Leaving it asks first if there is
    /// anything unsaved, because the way back is a re-render and the buffer would
    /// go with it.
    private func setEditMode(_ on: Bool) {
        // Clicking the segment that is already lit used to re-enter the mode, which
        // re-read the file and loaded it over whatever was typed, without asking.
        guard on != editMode else { return }
        if on {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                return report(Comments.Failure.unreadable, title: NSLocalizedString("Couldn't edit this file", comment: ""))
            }
            stamp = Comments.Stamp(of: url)
            // The style is picked here, and so is the fallback: a file with mixed
            // line breaks opens in the source editor whatever the setting says.
            content.beginEditing(text)
            previewLine = nil
            openEditorOnPreviewLine()
        } else {
            // Asked before the question below: Don't Save loads the file back
            // into the editor, which puts it at the top.
            let line = content.editor.topLine
            // The same question the window asks on the way out, and the segment
            // has already moved under the pointer — putting it back is what makes
            // staying mean staying.
            guard mayLeaveDocument() else { return refreshEditButton() }
            previewLine = line
        }

        editMode = on
        selectionPopover.dismiss()
        commentsList.dismiss()
        applyEditMode()
        if !on { load() }
    }

    /// The editor's top line, waiting for the preview to finish the render that
    /// leaving editing starts. Applied on that render's `rendered`, not before:
    /// a render ends by putting the page back where it was, and would undo a
    /// scroll made while it was still drawing.
    private var previewLine: Int?

    /// The editor opens on the line the preview was showing at its top, with
    /// the caret on it. The page answers after the editor already has the file,
    /// so editing starts at once and moves there a moment later — unless the
    /// window has moved on by then.
    private func openEditorOnPreviewLine() {
        let document = url
        content.renderer.topLine { [weak self] line in
            guard let self, let line, self.editMode, self.url == document else { return }
            self.content.editor.scrollTo(line: line, caret: line)
        }
    }

    /// Puts the mode on screen: which of the two views is showing, which row of
    /// buttons is in the toolbar, and the marks that say whether anything is
    /// unsaved. Separate from `setEditMode` because putting the editor down on
    /// the way to another document has to do all of this and none of the asking.
    private func applyEditMode() {
        content.showEditor(editMode)
        // The row changes with the mode: Save and Revert have nothing to do with
        // reading, and Comments has nothing to do with a file open as text.
        buildToolbar()
        refreshEditButton()
        refreshEditedDot()
    }

    /// Called on every keystroke: the only thing it does is keep the window's
    /// close button, the toolbar and the menu telling the same story.
    private func editorChanged() {
        refreshEditedDot()
        refreshSaveButtons()
    }

    /// The system's own mark for a document with unsaved changes — a dot in the
    /// close button. Free, and where people already look for it.
    private func refreshEditedDot() {
        window?.isDocumentEdited = editMode && content.editor.isDirty
    }

    @objc func saveDocument(_ sender: Any?) {
        _ = saveDocument()
    }

    /// Writes the buffer over the file. Returns whether it landed, so the places
    /// that save on the way out can stop when it did not.
    @discardableResult
    private func saveDocument() -> Bool {
        guard editMode, content.editor.isDirty else { return true }
        guard content.editor.textIsCurrent else {
            report(Comments.Failure.editorCatchingUp, title: NSLocalizedString("Couldn't save this file", comment: ""))
            return false
        }
        // Read before snapshotting. The snapshot is what ⌘Z restores, and a file
        // that cannot be read snapshots as an empty string — so a save on a
        // vanished file, followed by ⌘Z, emptied the document.
        guard (try? String(contentsOf: url, encoding: .utf8)) != nil else {
            report(Comments.Failure.fileChanged, title: NSLocalizedString("Couldn't save this file", comment: ""))
            return false
        }
        do {
            snapshot(NSLocalizedString("Undo Edit", comment: ""))
            try Comments.save(content.editor.text, to: url, expecting: stamp)
            content.editor.markSaved()
            lastWrite = Date()
            sealSnapshot()
            stamp = Comments.Stamp(of: url)
            refreshEditedDot()
            refreshSaveButtons()
            return true
        } catch {
            undoStack.discardLast()
            report(error, title: NSLocalizedString("Couldn't save this file", comment: ""))
            return false
        }
    }

    /// Throws the buffer away and reads the file again. Asks first: this is the
    /// one command in the app whose whole job is to lose what you typed.
    @objc func revertDocument(_ sender: Any?) {
        guard editMode, content.editor.isDirty else { return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Throw away your changes?", comment: "")
        alert.informativeText = NSLocalizedString("The file on disk goes back into the editor. This cannot be undone.", comment: "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("Throw Away", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Keep Editing", comment: ""))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return report(Comments.Failure.unreadable, title: NSLocalizedString("Couldn't read this file again", comment: ""))
        }
        stamp = Comments.Stamp(of: url)
        content.loadEditor(text)
        refreshEditedDot()
        refreshSaveButtons()
    }

    enum UnsavedAnswer { case save, discard, cancel }

    /// One question, asked wherever unsaved text is about to be lost: leaving
    /// editing, opening another document, closing the window.
    func askAboutUnsaved() -> UnsavedAnswer {
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Save your changes to %@?", comment: ""), String(describing: url.lastPathComponent))
        alert.informativeText = NSLocalizedString("You have edits that are not in the file yet.", comment: "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("Save", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Don't Save", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    /// Whether it is safe to leave this document behind. Answers the same
    /// question for the window closing, for another file being opened in it, and
    /// for the switch going back to reading.
    /// Throws the buffer away and puts the file back in it, without asking — the
    /// asking already happened. Without this, "Don't Save" left the editor dirty
    /// forever, and the watcher's dirty guard then kept live reload switched off
    /// for the rest of the window's life.
    private func discardBuffer() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        stamp = Comments.Stamp(of: url)
        content.loadEditor(text)
        refreshEditedDot()
        refreshSaveButtons()
    }

    func mayLeaveDocument() -> Bool {
        guard editMode, content.editor.isDirty else { return true }
        switch askAboutUnsaved() {
        case .save: return saveDocument()
        case .discard: discardBuffer(); return true
        case .cancel: return false
        }
    }

    private func snapshot(_ what: String) {
        undoStack.push(
            text: (try? String(contentsOf: url, encoding: .utf8)) ?? "",
            what: what,
            url: url,
            stamp: nil
        )
    }

    /// Called once a change has landed: the entry now knows what the file looks
    /// like with the change in it, which is what makes an outside edit
    /// afterwards detectable.
    private func sealSnapshot() {
        undoStack.stampLast(Comments.Stamp(of: url))
    }

    private func finishWrite() {
        lastWrite = Date()
        sealSnapshot()
        load()
    }

    private func report(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = (error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription
        alert.alertStyle = .warning
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    @objc func undoComment(_ sender: Any?) {
        // While the file is open as text, ⌘Z means the typing. The app's own undo
        // puts whole documents back, which here would throw away everything since
        // the last save and leave the buffer showing text no longer in the file.
        if editMode {
            guard content.editor.canUndo else { return NSSound.beep() }
            return content.editor.undo()
        }
        guard !undoStack.isEmpty else { return NSSound.beep() }
        do {
            // The stack knows which file each snapshot belongs to. This window
            // may well be showing a different one by now.
            try undoStack.undoLast()
            lastWrite = Date()
            load()
        } catch {
            report(error, title: NSLocalizedString("Couldn't undo that", comment: ""))
        }
    }

    /// ⇧⌘Z. Only ever the editor's: a comment that was taken back is written
    /// again from its own card, not from the menu.
    @objc func redoTyping(_ sender: Any?) {
        guard editMode, content.editor.canRedo else { return NSSound.beep() }
        content.editor.redo()
    }

    // MARK: - Actions

    @objc func reloadDocument(_ sender: Any?) { load() }

    /// ⌘[. Not `goBack(_:)`: the web view has focus nearly all the time and
    /// answers that one itself, with a history of its own that is always empty
    /// — so the key did nothing and the menu item stayed grey.
    @objc func goBackInHistory(_ sender: Any?) {
        // Asked before the stacks are touched: `show` can be called off by the
        // unsaved-text question, and an entry taken off for a move that never
        // happened is a step of history nobody can get back to.
        guard mayLeaveDocument() else { return }
        guard let previous = back.popLast() else { return NSSound.beep() }
        forward.append(here)
        visit(previous)
    }

    /// ⌘]. Named apart from the web view's own for the same reason as Back.
    @objc func goForwardInHistory(_ sender: Any?) {
        guard mayLeaveDocument() else { return }
        guard let next = forward.popLast() else { return NSSound.beep() }
        back.append(here)
        visit(next)
    }

    /// A place in the document on screen is a scroll, not a reload: the page
    /// is already there. Unless the editor is up — Back puts it down on the way
    /// to any place, the same as it does for another file. Compared the way a
    /// link to a heading is: the same file by another spelling of its path, with
    /// a `.` or a `..` in it, is still the page on screen.
    private func visit(_ place: Place) {
        guard place.url.standardizedFileURL == url.standardizedFileURL, !editMode else {
            return show(place.url, pushingHistory: false, at: place.offset)
        }
        scrollOffset = place.offset
        content.renderer.scrollTo(offset: place.offset)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        sidebarItem.animator().isCollapsed.toggle()
        Settings.sidebarCollapsed = sidebarItem.isCollapsed
    }

    /// Gives the tab bar its + button and ⌘T. Without it macOS shows tabs but
    /// no way to open another one, which reads as a broken tab bar.
    override func newWindowForTab(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.openDocument(sender)
    }

    @objc func openInNewWindow(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.openAnotherWindow(beside: self)
    }

    /// Whatever is selected goes into the search field. Selecting a phrase and
    /// pressing ⌘F only ever meant one thing, and typing it again was the app
    /// ignoring what you had already told it.
    @objc func performFind(_ sender: Any?) {
        selectionPopover.dismiss()
        // The editor has the system's own find bar, with its match counter and
        // its Replace field. Ours is for the page.
        if editMode { return content.editor.showFind() }
        content.showFind(with: selection?.text)
    }

    @objc func toggleAllComments(_ sender: Any?) {
        guard noteCount > 0 else { return NSSound.beep() }
        reviewingComments.toggle()
        content.renderer.setReviewingComments(reviewingComments)
        refreshCommentsButton()
    }

    @objc func nextComment(_ sender: Any?) {
        noteCount > 0 ? content.renderer.stepNote(1) : NSSound.beep()
    }

    @objc func previousComment(_ sender: Any?) {
        noteCount > 0 ? content.renderer.stepNote(-1) : NSSound.beep()
    }

    /// Greys the comment commands out in a document with no notes, and ticks
    /// the toggle when review mode is on.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoComment(_:)):
            // Named after what it will actually put back, so the menu never
            // offers a vague "Undo" that might mean something else.
            if editMode {
                item.title = NSLocalizedString("Undo Typing", comment: "")
                return content.editor.canUndo
            }
            item.title = undoStack.last?.what ?? NSLocalizedString("Undo", comment: "")
            return !undoStack.isEmpty
        case #selector(toggleEditMode(_:)):
            item.state = editMode ? .on : .off
            return true
        case #selector(toggleEditorStyle(_:)):
            item.state = editMode && content.isLiveActive ? .on : .off
            return editMode
        case #selector(goBackInHistory(_:)):
            return !back.isEmpty
        case #selector(goForwardInHistory(_:)):
            return !forward.isEmpty
        case #selector(redoTyping(_:)):
            return editMode && content.editor.canRedo
        case #selector(saveDocument(_:)), #selector(revertDocument(_:)):
            // Both are about text that is not in the file yet, and there is none
            // of that while the window is reading.
            return editMode && content.editor.isDirty
        case #selector(toggleAllComments(_:)):
            item.state = reviewingComments ? .on : .off
            return noteCount > 0
        case #selector(chooseWidth(_:)):
            item.state = (item.representedObject as? String) == Settings.width.rawValue ? .on : .off
            return true
        case #selector(toggleFrontMatter(_:)):
            item.state = Settings.showsFrontMatter ? .on : .off
            return true
        case #selector(nextComment(_:)), #selector(previousComment(_:)),
             #selector(exportComments(_:)):
            return noteCount > 0
        default:
            return true
        }
    }

    @objc func findNext(_ sender: Any?) { content.findNext() }

    @objc func findPrevious(_ sender: Any?) { content.findPrevious() }

    @objc func increaseText(_ sender: Any?) { setTextScale(Settings.textScale + 1) }

    @objc func decreaseText(_ sender: Any?) { setTextScale(Settings.textScale - 1) }

    @objc func resetText(_ sender: Any?) { setTextScale(Settings.defaultTextScale) }

    private func setTextScale(_ value: Double) {
        Settings.textScale = value
        content.renderer.setTextScale(Settings.textScale)
    }

    @objc func chooseWidth(_ sender: NSMenuItem) {
        guard let width = Settings.Width(rawValue: sender.representedObject as? String ?? "") else { return }
        Settings.width = width
        content.renderer.setWidth(width.rawValue)
    }

    /// Shows or hides the card the front matter is drawn in. The document is not
    /// rendered again: the page only stops drawing the card, so the file, its
    /// line numbers and every note anchored in it stay exactly as they were.
    @objc func toggleFrontMatter(_ sender: Any?) {
        Settings.showsFrontMatter.toggle()
    }

    /// System → Light → Dark → System. The button announces the change, every
    /// window hears it, and each one moves its own glyph.
    @objc func cycleTheme(_ sender: Any?) {
        Settings.theme = Settings.theme.next
        Settings.applyThemeToApp()
    }

    @objc func printDocument(_ sender: Any?) {
        guard let window else { return }
        let info = NSPrintInfo.shared
        info.topMargin = 36
        info.bottomMargin = 36
        info.leftMargin = 36
        info.rightMargin = 36
        content.renderer.printOperation(with: info)
            .runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Writes a copy with the notes turned into blockquotes. A copy, not the
    /// document: HTML comments are the right home for a note between two people
    /// who both use Imark, and useless for a review the other person has to read
    /// on GitHub. Converting in place would trade one for the other.
    @objc func exportComments(_ sender: Any?) {
        guard noteCount > 0 else { return NSSound.beep() }
        content.renderer.exportComments { [weak self] text in
            guard let self, let text, let window = self.window else { return NSSound.beep() }

            let panel = NSSavePanel()
            panel.nameFieldStringValue = self.url.deletingPathExtension().lastPathComponent
                + "-comments." + (self.url.pathExtension.isEmpty ? "md" : self.url.pathExtension)
            panel.directoryURL = self.url.deletingLastPathComponent()
            panel.message = NSLocalizedString("The comments become blockquotes. Your document is not changed.", comment: "")
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let target = panel.url else { return }
                do {
                    try text.write(to: target, atomically: true, encoding: .utf8)
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                } catch {
                    self.report(error, title: NSLocalizedString("Couldn't export the comments", comment: ""))
                }
            }
        }
    }

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The plain POSIX path, not a file:// URL: what a terminal, a chat or
    /// another app's Go to Folder expects when you paste it.
    @objc func copyPath(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }

    @objc func openInEditor(_ sender: NSMenuItem) {
        guard let editor = sender.representedObject as? URL else { return NSSound.beep() }
        Editors.open(url, with: editor)
        buildToolbar()   // the button now wears the icon of what you just chose
    }

    @objc func openInPreferredEditor(_ sender: Any?) {
        let editors = Editors.installed(for: url)
        guard let editor = Editors.preferred(from: editors) else { return NSSound.beep() }
        Editors.open(url, with: editor)
    }

    // MARK: - NSWindowDelegate

    @objc private func settingsChanged() {
        let rebuildToolbar = appliedCommentingControls != Settings.showsCommentingControls
        applySettings()
        if rebuildToolbar { buildToolbar() }
    }

    private var appliedCommentingControls: Bool?

    /// Everything the page takes from the settings, in one place, so a window
    /// opened now and a window opened an hour ago cannot disagree.
    private func applySettings() {
        content.renderer.palettes = (
            light: Settings.palette.face(dark: false),
            dark: Settings.palette.face(dark: true)
        )
        content.renderer.applyTheme()
        content.renderer.setTextScale(Settings.textScale)
        content.renderer.setWidth(Settings.width.rawValue)
        content.renderer.setFrontMatter(Settings.showsFrontMatter)
        content.renderer.setCommentingControls(Settings.showsCommentingControls)
        content.applyEditorSettings()
        selectionPopover.setCommentingControls(Settings.showsCommentingControls)
        appliedCommentingControls = Settings.showsCommentingControls
        refreshThemeButton()
    }

    @objc private func visibilityChanged() {
        guard let window, !window.occlusionState.contains(.visible) else { return }
        selectionPopover.dismiss()
        commentsList.dismiss()
    }

    // MARK: - Reopening at the next launch

    private static let documentKey = "ImarkDocumentBookmark"

    /// AppKit keeps the frame, the tabs and the order of the windows; which
    /// document was in each is ours to say. A bookmark rather than a path, so a
    /// file that was moved in the meantime is still found.
    func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
        guard let bookmark = try? url.bookmarkData() else { return }
        state.encode(bookmark as NSData, forKey: Self.documentKey)
    }

    /// Nil when the document is gone, and the window then stays closed.
    static func document(in state: NSCoder) -> URL? {
        var stale = false
        guard let bookmark = state.decodeObject(of: NSData.self, forKey: documentKey),
              let url = try? URL(
                  resolvingBookmarkData: bookmark as Data,
                  options: [.withoutUI, .withoutMounting],
                  bookmarkDataIsStale: &stale
              ),
              RecentDocuments.canComeBack(url)
        else { return nil }
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        watcher = nil
        onClose?()
    }
}
