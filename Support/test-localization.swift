#!/usr/bin/env swift
//
// ./build.sh --debug --no-install
// swift Support/test-localization.swift [path/to/Imark.app]
//
// Stage a partial translation in copies of the bundle layouts, then drive
// the reader, Quick Look mode and Live editor in real WebKit pages.

import AppKit
import WebKit

let fm = FileManager.default
let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let builtApp = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
    ?? repo.appendingPathComponent("dist/Imark.app")
let stage = fm.temporaryDirectory.appendingPathComponent("imark-test-localization-\(UUID())")
try fm.createDirectory(at: stage, withIntermediateDirectories: true)
let pages = stage.appendingPathComponent("pages")
try fm.copyItem(at: builtApp.appendingPathComponent("Contents/Resources"), to: pages)

for name in ["index.html", "editor.html"] {
    let page = pages.appendingPathComponent(name)
    let html = try String(contentsOf: page, encoding: .utf8)
        .replacingOccurrences(of: #"<meta[^>]*Content-Security-Policy[^>]*>"#,
                              with: "", options: .regularExpression)
        .replacingOccurrences(of: "imark://app/", with: "")
    try html.write(to: page, atomically: true, encoding: .utf8)
}

func fixtureBundle(_ source: URL) throws -> Bundle {
    let url = stage.appendingPathComponent(source.lastPathComponent)
    let resources = url.appendingPathComponent("Contents/Resources")
    let plist = url.appendingPathComponent("Contents/Info.plist")
    try fm.createDirectory(at: resources, withIntermediateDirectories: true)
    try fm.copyItem(at: source.appendingPathComponent("Contents/Info.plist"), to: plist)

    let build = Process()
    build.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    build.arguments = ["node", repo.appendingPathComponent("Support/localize.mjs").path,
                       "build", resources.path, plist.path]
    var environment = ProcessInfo.processInfo.environment
    environment["IMARK_LOCALIZATIONS"] = repo.appendingPathComponent("Support/fixtures/localization").path
    build.environment = environment
    try build.run()
    build.waitUntilExit()
    guard build.terminationStatus == 0, let bundle = Bundle(url: url) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return bundle
}

func table(in bundle: Bundle, preferred: String, translatedKey: String,
           translation: String, missingKey: String) -> [String: String] {
    let selected = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: [preferred])
    precondition(selected.first == preferred, "Could not select \(preferred) in \(bundle.bundleURL)")
    let url = bundle.url(forResource: preferred, withExtension: "lproj")!
    let localization = Bundle(url: url)!
    precondition(localization.localizedString(forKey: translatedKey, value: nil, table: nil) == translation)
    precondition(localization.localizedString(forKey: missingKey, value: nil, table: nil) == missingKey)
    return NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings")) as! [String: String]
}

let appBundle = try fixtureBundle(builtApp)
let quickLookBundle = try fixtureBundle(builtApp.appendingPathComponent("Contents/PlugIns/ImarkQuickLook.appex"))
let truncate = "\n\n---\n\n> Preview truncated — open in Imark to see everything."
let appFrench = table(in: appBundle, preferred: "fr", translatedKey: "File", translation: "Fichier", missingKey: "Save")
let appEnglish = table(in: appBundle, preferred: "en", translatedKey: "File", translation: "File", missingKey: "Save")
let previewFrench = table(in: quickLookBundle, preferred: "fr", translatedKey: truncate,
                          translation: "\n\n---\n\n> Aperçu tronqué — ouvrez le fichier dans Imark pour tout voir.",
                          missingKey: "Edit this note")
let previewEnglish = table(in: quickLookBundle, preferred: "en", translatedKey: truncate,
                           translation: truncate, missingKey: "Edit this note")
print("OK   App and Quick Look bundles select the language and fall back to English")

let common = #"""
const markdown = '# Heading\n\nA paragraph.\n\n```js\nconst x = 1\n```\n\n<!-- imark quote="A paragraph." at="2026-10-26T12:00Z" resolved="2026-10-26"\nA comment.\n-->\n'
const dateLocale = 'pt-PT'
const options = { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' }
const date = new Date('2026-10-26')
const expected = date.toLocaleDateString(dateLocale, options)
const results = { portugalDiffersFromFrance: expected !== date.toLocaleDateString('fr-FR', options) }
"""#

let reader = #"""
for (const preview of [false, true]) {
  const french = preview ? previewFrench : appFrench
  const english = preview ? previewEnglish : appEnglish
  const surface = preview ? 'Quick Look' : 'reader'
  for (const [step, language, strings] of [['default', 'en', english], ['switched', 'fr', french], ['restored', 'en', english]]) {
    await window.imark.render({ markdown, path: '/tmp/test.md', language, strings, dateLocale, preview })
    const label = document.querySelector('.copy-btn')?.textContent
    const edit = document.querySelector('.note-edit')?.title
    const header = document.querySelector('.note-card header')?.textContent
    const prefix = `${surface} ${step}`
    results[`${prefix} switches language`] = document.documentElement.lang === language &&
      label === (language === 'fr' ? 'Copier' : 'Copy')
    results[`${prefix} falls back for a missing key`] = edit === 'Edit this note'
    results[`${prefix} uses the Portugal date`] = header?.includes(`resolved ${expected}`) ?? false
  }
}
return results
"""#

let editor = #"""
for (const [step, language, strings] of [['default', 'en', appEnglish], ['switched', 'fr', appFrench], ['restored', 'en', appEnglish]]) {
  window.imarkEditor.load({ text: markdown, path: '/tmp/test.md', generation: 1, language, strings, dateLocale })
  const card = document.querySelector('.cm-live-note')
  const prefix = `Live editor ${step}`
  results[`${prefix} switches language`] = document.documentElement.lang === language &&
    card?.querySelector('.cm-live-note-label')?.textContent === (language === 'fr' ? 'Annotation' : 'Note')
  results[`${prefix} falls back for a missing key`] = card?.title.includes('Double-click to show the source') ?? false
  results[`${prefix} uses the Portugal date`] =
    card?.querySelector('.cm-live-note-resolved-on')?.textContent === `resolved ${expected}`
}
return results
"""#

@MainActor
final class Harness: NSObject, WKNavigationDelegate {
    private let window = NSWindow(
        contentRect: NSRect(x: -6_000, y: 0, width: 900, height: 1_000),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    private var isEditor = false
    private var failed = false

    func run() {
        load("index.html")
        window.orderFrontRegardless()
    }

    private func load(_ name: String) {
        let webView = WKWebView(frame: window.contentView!.bounds)
        webView.navigationDelegate = self
        window.contentView = webView
        webView.loadFileURL(pages.appendingPathComponent(name), allowingReadAccessTo: pages)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let arguments: [String: Any] = ["appFrench": appFrench, "appEnglish": appEnglish,
                                        "previewFrench": previewFrench, "previewEnglish": previewEnglish]
        webView.callAsyncJavaScript(common + "\n" + (isEditor ? editor : reader),
                                    arguments: arguments, in: nil, in: .page) { result in
            switch result {
            case .success(let value as [String: Bool]) where !value.isEmpty:
                for (name, ok) in value.sorted(by: { $0.key < $1.key }) {
                    print("\(ok ? "OK  " : "FAIL") \(name)")
                    if !ok { self.failed = true }
                }
            default:
                print("FAIL WebKit localization checks: \(result)")
                self.failed = true
            }
            if self.isEditor {
                self.finish()
            } else {
                self.isEditor = true
                self.load("editor.html")
            }
        }
    }

    func finish(timedOut: Bool = false) -> Never {
        if timedOut { print("FAIL localization test timed out") }
        try? fm.removeItem(at: stage)
        exit(failed || timedOut ? 1 : 0)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let harness = Harness()
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { harness.finish(timedOut: true) }
    harness.run()
    app.run()
}
