#!/usr/bin/env swift
//
// ./build.sh --debug --no-install
// swift build
// swift Support/test-localization.swift [path/to/Imark.app]
//
// The interface language and the date format, end to end, through the code the
// app runs. A copy of the built app (with its Quick Look extension) gets the
// partial French in Support/fixtures/localization, written by the same
// Support/localize.mjs the build uses, and a bundle identifier of its own, so
// nothing it does touches the real app's preferences. The bundle that was built
// is left as it was: the fixture never reaches it. Then
// Support/test-localization-host.swift is compiled into each bundle and started
// with -AppleLanguages and -AppleLocale, the per-process form of the Language &
// Region settings, so macOS chooses the .lproj and the region, and
// InterfaceLanguage, RendererView, LiveEditorView and PreviewViewController
// carry them to the pages as they do in the app.
//
// Puts borderless windows off screen for a few seconds per case.

import Foundation

let fm = FileManager.default
let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let builtApp = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
    ?? repo.appendingPathComponent("dist/Imark.app")
let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
let stage = temporary.appendingPathComponent("imark-test-localization-\(UUID().uuidString)")
let app = stage.appendingPathComponent("Imark.app")
let appex = app.appendingPathComponent("Contents/PlugIns/ImarkQuickLook.appex")
let identifiers = ["pt.miguelsilva.imark.test-localization", "pt.miguelsilva.imark.test-localization.quicklook"]

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if !ok { failures += 1 }
    print("\(ok ? "OK  " : "FAIL") \(name)\(ok ? "" : "  \(detail())")")
}

@discardableResult
func shell(_ arguments: [String], environment: [String: String] = [:], timeout: TimeInterval = 600) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    process.currentDirectoryURL = repo
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let output = temporary.appendingPathComponent("imark-test-localization-\(UUID().uuidString).log")
    fm.createFile(atPath: output.path, contents: nil)
    let handle = try! FileHandle(forWritingTo: output)
    process.standardOutput = handle
    process.standardError = handle
    try! process.run()
    let end = Date().addingTimeInterval(timeout)
    while process.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.1) }
    if process.isRunning { process.terminate(); process.waitUntilExit() }
    try? handle.close()
    let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
    try? fm.removeItem(at: output)
    return (process.terminationStatus, text)
}

func cleanUp() {
    try? fm.removeItem(at: stage)
    // What WebKit and Foundation keep for a bundle identifier: the test's own
    // identifiers only.
    let library = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    for id in identifiers {
        for place in ["Caches/\(id)", "WebKit/\(id)", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies",
                      "Preferences/\(id).plist", "Saved Application State/\(id).savedState"] {
            try? fm.removeItem(at: library.appendingPathComponent(place))
        }
    }
}

func fatal(_ message: String) -> Never {
    print("FAIL \(message)")
    cleanUp()
    exit(1)
}

// ------------------------------------------------------------------ stage

guard fm.fileExists(atPath: builtApp.appendingPathComponent("Contents/PlugIns/ImarkQuickLook.appex").path) else {
    fatal("no Quick Look extension in \(builtApp.path) — run ./build.sh --debug --no-install")
}
try! fm.createDirectory(at: stage, withIntermediateDirectories: true)
guard shell(["ditto", builtApp.path, app.path]).status == 0 else { fatal("could not copy \(builtApp.path)") }
let fixtures = repo.appendingPathComponent("Support/fixtures/localization").path
for (bundle, id) in zip([app, appex], identifiers) {
    let plist = bundle.appendingPathComponent("Contents/Info.plist").path
    guard shell(["plutil", "-replace", "CFBundleIdentifier", "-string", id, plist]).status == 0,
          shell(["node", "Support/localize.mjs", "build", bundle.appendingPathComponent("Contents/Resources").path, plist],
                environment: ["IMARK_LOCALIZATIONS": fixtures]).status == 0
    else { fatal("could not stage the fixture in \(bundle.lastPathComponent)") }
}

let bin = shell(["swift", "build", "--show-bin-path"]).output
    .split(separator: "\n").last.map(String.init) ?? ""
func sources(_ folder: String, skipping: String? = nil) -> [String] {
    let root = repo.appendingPathComponent(folder)
    return (fm.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? [])
        .filter { $0.hasSuffix(".swift") && ($0 as NSString).lastPathComponent != skipping }
        .map { root.appendingPathComponent($0).path }
        .sorted()
}
let linking = ["-parse-as-library", "-I", bin, "-I", "\(bin)/Modules", "-F", bin, "-Xlinker", "-rpath", "-Xlinker", bin]
let host = repo.appendingPathComponent("Support/test-localization-host.swift").path
let appHost = app.appendingPathComponent("Contents/MacOS/localization-host")
let previewHost = appex.appendingPathComponent("Contents/MacOS/localization-host")
for (output, inputs) in [
    (appHost, sources("Sources/Imark", skipping: "main.swift") + sources("Sources/ImarkRender")),
    (previewHost, ["-D", "QUICKLOOK"] + sources("Sources/ImarkQuickLook", skipping: "main.swift") + sources("Sources/ImarkRender")),
] {
    let built = shell(["swiftc"] + linking + inputs + [host, "-o", output.path])
    guard built.status == 0 else { fatal("could not build \(output.path):\n\(built.output)") }
}

// ------------------------------------------------------------------ run

func launch(_ executable: URL, languages: String, locale: String) -> [String: Any] {
    let work = stage.appendingPathComponent("work-\(UUID().uuidString)")
    try! fm.createDirectory(at: work, withIntermediateDirectories: true)
    let result = shell([executable.path, work.path, "-AppleLanguages", languages, "-AppleLocale", locale], timeout: 120)
    guard let line = result.output.split(separator: "\n").last(where: { $0.hasPrefix("RESULT ") }),
          let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(7).utf8)) as? [String: Any]
    else { fatal("\(executable.path) \(languages) \(locale) gave no result:\n\(result.output)") }
    return json
}

struct Case {
    let name: String
    let languages: String
    let locale: String
    /// The language macOS should pick from the bundle's .lproj folders.
    let picked: String
    /// The region whose format the reader's dates should take.
    let region: String
}

// English, then French, then English again on the same Mac region; a language
// the bundle does not carry; and French with another region, which shows the
// date follows the region and not the language.
let cases = [
    Case(name: "English, region Portugal", languages: "(en)", locale: "en_PT", picked: "en", region: "en-PT"),
    Case(name: "French, region Portugal", languages: "(fr, en)", locale: "en_PT", picked: "fr", region: "en-PT"),
    Case(name: "English again, region Portugal", languages: "(en)", locale: "en_PT", picked: "en", region: "en-PT"),
    Case(name: "German, which the bundle lacks, region Portugal", languages: "(de)", locale: "en_PT", picked: "en", region: "en-PT"),
    Case(name: "French, region United States", languages: "(fr)", locale: "en_US", picked: "fr", region: "en-US"),
]

let english = (native: "File", page: "Copy", live: "Note", resolved: "resolved",
               truncated: "Preview truncated — open in Imark to see everything.")
let french = (native: "Fichier", page: "Copier", live: "Annotation", resolved: "résolu",
              truncated: "Aperçu tronqué — ouvrez le fichier dans Imark pour tout voir.")
// The note's date with the translated word taken out, per page, for every
// case on the Portugal region: English and French must leave one value.
var portugalDates: [String: Set<String>] = [:]
var liveDates: Set<String> = []

for test in cases {
    print("▸ \(test.name)")
    let expected = test.picked == "fr" ? french : english
    for (surface, executable) in [("app", appHost), ("Quick Look", previewHost)] {
        let report = launch(executable, languages: test.languages, locale: test.locale)
        check("\(surface) runs as the staged bundle", identifiers.contains(report["bundle"] as? String ?? ""), "\(report["bundle"] ?? "")")
        check("\(surface) picks \(test.picked)", report["code"] as? String == test.picked, "\(report["code"] ?? "")")
        check("\(surface) native string in \(test.picked)", report["nativeTranslated"] as? String == expected.native,
              "\(report["nativeTranslated"] ?? "")")
        check("\(surface) native string the fixture lacks stays English", report["nativeMissing"] as? String == "Save",
              "\(report["nativeMissing"] ?? "")")
        check("\(surface) reads the region \(test.region)", report["dateLocale"] as? String == test.region,
              "\(report["dateLocale"] ?? "")")
        if let error = report["error"] { check("\(surface) prepared the preview", false, "\(error)") }

        for name in surface == "app" ? ["reader", "live"] : ["quickLook"] {
            let label = ["reader": "reader", "live": "Live editor", "quickLook": "Quick Look page"][name]!
            guard let page = report[name] as? [String: Any], let formats = page["formats"] as? [String: String] else {
                check("\(label) answered", false, "\(report)")
                continue
            }
            check("\(label) lang is \(test.picked)", page["lang"] as? String == test.picked, "\(page["lang"] ?? "")")
            check("\(label) translated string in \(test.picked)",
                  page["translated"] as? String == (name == "live" ? expected.live : expected.page), "\(page["translated"] ?? "")")
            let missing = page["missing"] as? String ?? ""
            check("\(label) missing key falls back to English",
                  name == "live" ? missing.hasSuffix("Double-click to show the source") : missing == "Edit this note", missing)
            if name == "live" {
                // As the file writes it, which is how Live has always shown it.
                let resolved = page["resolved"] as? String ?? ""
                check("Live editor resolved date as written", resolved == "\(expected.resolved) 2026-10-26", resolved)
                liveDates.insert(String(resolved.dropFirst(expected.resolved.count)))
                continue
            }
            let header = page["header"] as? String ?? ""
            let date = formats[test.region] ?? "?"
            check("\(label) note dates in the \(test.region) format (\(date))",
                  header == "\(date) · \(expected.resolved) \(date)", header)
            if test.region == "en-PT" {
                check("\(label) note date is not the French format", !header.contains(formats["fr-FR"] ?? "?"), header)
                portugalDates[label, default: []].insert(header.replacingOccurrences(of: expected.resolved, with: ""))
            }
            if name == "quickLook" {
                let truncated = page["truncated"] as? String ?? ""
                check("Quick Look truncation notice in \(test.picked)", truncated.hasSuffix(expected.truncated), truncated)
            }
        }
    }
}

print("▸ across languages")
for label in ["reader", "Quick Look page"] {
    check("\(label) date unchanged by switching English → French → English (region Portugal)",
          portugalDates[label]?.count == 1, "\(portugalDates[label] ?? [])")
}
check("Live editor date unchanged in every case", liveDates == [" 2026-10-26"], "\(liveDates)")

cleanUp()
print(failures == 0 ? "\nall good" : "\n\(failures) failing")
exit(failures == 0 ? 0 : 1)
