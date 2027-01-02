# Contributing

Imark is one person's app. Issues get answered; pull requests are welcome but
please open an issue first, so nobody spends a weekend on something I was never
going to merge.

## Bugs

Anything that damages a document comes first. Everything else, use the [bug
report form](https://github.com/migsilva89/imark/issues/new?template=bug_report.yml)
— the version and the macOS version save a round trip.

## Before a pull request

Run the suites. `./release.sh` refuses to build if any of them fail, so a change
that breaks one cannot ship anyway.

```bash
(cd renderer && node build.mjs)
Support/test-review.sh
swift build
TEST_BIN="$(swift build --show-bin-path)"
swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
  -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-editor.swift -o /tmp/imark-test-editor && /tmp/imark-test-editor
mkdir -p /tmp/imark-test-history
swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
  -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-history.swift -o /tmp/imark-test-history/run && /tmp/imark-test-history/run
mkdir -p /tmp/imark-test-tasks
swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
  -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-tasks.swift -o /tmp/imark-test-tasks/run && /tmp/imark-test-tasks/run
mkdir -p /tmp/imark-test-windows
swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
  -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-windows.swift -o /tmp/imark-test-windows/run && /tmp/imark-test-windows/run
mkdir -p /tmp/imark-test-send-back
swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
  -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-send-back.swift -o /tmp/imark-test-send-back/run && /tmp/imark-test-send-back/run
node Support/test-notes.mjs
node Support/test-export.mjs
node Support/test-math.mjs
node Support/test-live-decorations.mjs
node Support/test-live-blocks.mjs
node Support/test-live-gutter.mjs
node Support/test-localize.mjs
swift Support/test-plus.swift
swift Support/test-text-size.swift
swift Support/test-pieces.swift
swift Support/test-preview.swift
swift Support/test-diagrams.swift
swift Support/test-diagram-zoom.swift
swift Support/test-anchors.swift
mkdir -p /tmp/imark-test-live
swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
  -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-live-editor.swift -o /tmp/imark-test-live/run && /tmp/imark-test-live/run
mkdir -p /tmp/imark-spike-live
swiftc -parse-as-library Sources/Imark/LiveMirror.swift \
  Sources/ImarkRender/SchemeHandler.swift Support/spike-live-editor.swift \
  -o /tmp/imark-spike-live/run && /tmp/imark-spike-live/run
```

The last two cover the Live Preview editor: `test-live-editor.swift` drives the
real window and CodeMirror page in a web view, and the spike harness checks the
page's mirror, undo and text input under the app's scheme handler and policy.
The harness puts a window on screen for a few seconds, so run it from a
frontmost Terminal.

The rest of the suites, the ones a release runs:

```bash
swiftc -parse-as-library Sources/Imark/Comments.swift Sources/Imark/NoteColour.swift \
  Support/test-comments.swift -o /tmp/imark-test && /tmp/imark-test
swiftc -parse-as-library $(find Sources/ImarkRender -name '*.swift') \
  Support/test-titlebar.swift -o /tmp/imark-test-titlebar && /tmp/imark-test-titlebar
swiftc -parse-as-library Sources/Imark/LinkRouter.swift Sources/Imark/MarkdownType.swift \
  Sources/ImarkRender/SchemeHandler.swift Support/test-links.swift \
  -o /tmp/imark-test-links && /tmp/imark-test-links
swiftc -parse-as-library Sources/Imark/MarkdownType.swift Support/test-default-app.swift \
  -o /tmp/imark-test-default-app && /tmp/imark-test-default-app
Support/test-setup.sh
Support/test-cli.sh
Support/test-update.sh
Support/test-tap.sh
swiftc -parse-as-library -I "$TEST_BIN" -I "$TEST_BIN/Modules" -F "$TEST_BIN" \
  -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-settings.swift -o /tmp/imark-test-settings && /tmp/imark-test-settings
mkdir -p /tmp/imark-test-selection && swiftc -parse-as-library -I "$TEST_BIN" \
  -I "$TEST_BIN/Modules" -F "$TEST_BIN" -Xlinker -rpath -Xlinker "$TEST_BIN" \
  $(find Sources/Imark -name '*.swift' ! -name main.swift) \
  $(find Sources/ImarkRender -name '*.swift') \
  Support/test-selection.swift -o /tmp/imark-test-selection/run \
  && /tmp/imark-test-selection/run
```

## Where things are

```
Sources/Imark/           the app
Sources/ImarkQuickLook/  the Quick Look extension
Sources/ImarkRender/     the renderer both of them share
renderer/                JavaScript source
Resources/               build output — not edited by hand
Support/                 Info.plist, entitlements, generators, and tests
testdata/                documents that exercise the renderer
plugin/                  the Claude Code plugin — uses the app, is not part of it
```

The renderer is the only part that knows how to turn Markdown into anything. The
Swift side handles windows, files and navigation, and talks to it in messages
over a private `imark://` scheme, so images beside a document load without
opening `file://` to the page. There is no `.xcodeproj`: Swift Package Manager
compiles it and `build.sh` assembles the `.app`.

`plugin/` is the single source for the agent files, copied into the app at build
time. Editing the copy inside `Imark.app` changes nothing in the repo.

The app icon is drawn in code from the rules in the design document:

```bash
swift Support/make-icon.swift
```

Two helpers exist for looking at the UI without photographing the whole desktop.
`Support/shoot.swift` renders a page in an off-screen web view, and
`Support/window-id.swift` resolves a window id so a screenshot can be taken of
one window:

```bash
screencapture -x -o -l"$(swift Support/window-id.swift Imark)" shot.png
```

## The review handshake: test the second round

Everything about a review passes through `~/.imark/pending`, and that directory
is the only state in Imark that outlives the thing that made it. A review that
is never answered — the session closed, the process killed — leaves its request
there, and 0.2.2 shipped an app that answered the leftover instead of the
review the reviewer was looking at. The agent waited four hours for a decision
that had already been made. Every suite passed: all of them reviewed a clean
document once.

So a change to `Review.swift` or to the handshake in `plugin/scripts/imark.mjs`
is not tested until it is tested **twice over the same document, with a
leftover in the directory**. Three cases in `Support/test-review.sh` hold that
line — the abandoned round, the interrupted one, the sweep — and a fourth
belongs there before the next one gets fixed.

The one step no suite reaches is the press itself: a synthetic click needs
accessibility permission a terminal does not have. Approve, Send Back, and
closing the window without deciding have to be tried by hand, in a build, on a
real review, before a release goes out.

## Translations

English is the source and needs no file. Every other language is one file,
`Support/Localizations/<code>.json` (`zh-Hans.json`, `fr.json`, `pt-BR.json`),
mapping the English text, exactly as the code writes it, to its translation:

```json
{
  "Copy": "Copier",
  "{count} comments": "{count} commentaires",
  "%@ of %@": "%@ sur %@"
}
```

The build turns each file into an `.lproj` for the app and Quick Look, and the
pages get the same table from the app, so a language needs nothing else. Keep
the `%@` and `{name}` placeholders as they are; they are the one thing a
translation can get wrong that fails the build. To put two `%@` in another
order, number them (`%2$@ … %1$@`). The check can tell a moved `%d` from a
`%@`, but not two `%@` swapped without numbers.

Plurals are limited. A count has two keys at most, a singular and a plural
(`"1 comment"` and `"{count} comments"`, or `"%@ comments"`), chosen by the
English rule: one is singular, anything else is plural. A language that treats
0 as singular, or has more than one plural form, cannot say that yet. Translate
the plural key in its most general form.

A translation never holds a change back. A new English string ships in English
until someone translates it, and nothing fails because a file is behind. To see
where a language stands:

```bash
node Support/localize.mjs check --verbose
```

It lists what each language is missing, keys nobody uses any more, and literals
that look like interface text but are not wrapped. In Swift, wrap interface text
in `NSLocalizedString("…", comment: "")`; on the page, in `t('…')`, with the
whole phrase as one literal so the check can find it. Use placeholders for
variable text and leave script-facing output in English. Dates follow the Mac’s
region independently of the interface language.

To run the localization tests against a built app:

```bash
node Support/test-localize.mjs
./build.sh --debug --no-install
swift build
node Support/localize.mjs check --app dist/Imark.app
swift Support/test-localization.swift
```

The last one copies the built app into a temporary folder under a test bundle
identifier, adds the partial French in `Support/fixtures/localization`, and
compiles `Support/test-localization-host.swift` into the copy and into its Quick
Look extension. It starts each one with `-AppleLanguages` and `-AppleLocale`, so
macOS picks the language and the region, and the app's own code carries both to
the reader, Quick Look and the Live editor. The fixture never reaches the built
app, and `check --app` fails if either bundle carries a language that is not in
`Support/Localizations`.

Translations are kept up by the people who use them. Changes to one are welcome
as their own pull request.

## What this is not

- **Not an editor.** Imark reads. Comments and ticks in task-list boxes are the
  only things it writes, each refused if the file changed on disk since Imark
  read it, and that is deliberate — your editor is better at editing than this
  will ever be.
- **Not cross-platform.** It is AppKit and a WebView, and the Quick Look
  extension only exists on macOS.
- **Not a vault.** No database, no index, no folder structure it insists on.

Changes that pull in any of those three directions are not going to be merged,
however well they are written.
