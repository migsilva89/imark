// Tests for which app opens .md files, and what "make default" asks for.
//
//   swiftc -parse-as-library Sources/Imark/MarkdownType.swift \
//          Support/test-default-app.swift -o /tmp/imark-test-default-app \
//     && /tmp/imark-test-default-app
//
// Another app can make macOS type .md files as com.unknown.md (#101). That Mac
// is played here with made-up answers: nothing is registered, and the real
// default app is never asked for or changed. Run from the repository root.

import Foundation
import UniformTypeIdentifiers

@main
enum DefaultAppTest {
    static var failures = 0

    static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            print("OK   \(name)")
        } else {
            failures += 1
            print("FAIL \(name)  \(detail())")
        }
    }

    static let imark = URL(fileURLWithPath: "/Applications/Imark.app")
    static let other = URL(fileURLWithPath: "/Applications/TeXShop.app")
    static let markdown = UTType(importedAs: "net.daringfireball.markdown")
    static let unknown = UTType(importedAs: "com.unknown.md")

    static func owns(_ mdType: UTType?, _ handlers: [UTType: URL]) -> Bool {
        MarkdownType.isDefault(imark, mdType: mdType) { handlers[$0] }
    }

    /// Presses the button on a Mac where `refused` cannot be changed.
    static func press(_ mdType: UTType?, refused: UTType? = nil) -> (asked: [String], said: [Bool]) {
        var asked: [String] = []
        var said: [Bool] = []
        MarkdownType.makeDefault(mdType: mdType, set: { type, done in
            asked.append(type.identifier)
            done(type != refused)
        }, completion: { said.append($0) })
        return (asked, said)
    }

    static func main() {
        print("▸ is Imark the default")
        check("yes, when .md has Markdown's type and Imark opens it", owns(markdown, [markdown: imark]))
        check("no, when another app opens it", !owns(markdown, [markdown: other]))
        check("no, when Imark only has the type .md does not use",
              !owns(unknown, [markdown: imark, unknown: other]))
        check("no, when nothing opens the type .md has", !owns(unknown, [markdown: imark]))
        check("yes, when Imark opens com.unknown.md", owns(unknown, [markdown: other, unknown: imark]))
        check("no, when .md has no type", !owns(nil, [markdown: imark]))

        print("▸ make Imark the default")
        var result = press(markdown)
        check("Markdown's type is asked for once", result.asked == [markdown.identifier], "\(result.asked)")
        check("and it says it worked", result.said == [true], "\(result.said)")
        result = press(unknown)
        check("com.unknown.md is asked for first, then Markdown's for .markdown",
              result.asked == [unknown.identifier, markdown.identifier], "\(result.asked)")
        check("and it says so once", result.said == [true], "\(result.said)")
        result = press(unknown, refused: unknown)
        check("refused for .md, it stops there", result.asked == [unknown.identifier], "\(result.asked)")
        check("and says it failed", result.said == [false], "\(result.said)")
        result = press(nil)
        check("with no type for .md, it fails without asking", result.asked.isEmpty && result.said == [false])

        print("▸ what Info.plist claims")
        let info = NSDictionary(contentsOfFile: "Support/Imark-Info.plist") as? [String: Any] ?? [:]
        let documents = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let opened = documents.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        for type in ["net.daringfireball.markdown", "com.unknown.md",
                     "pt.miguelsilva.imark.mdx", "pt.miguelsilva.imark.qmd"] {
            check("Imark opens \(type)", opened.contains(type))
        }
        check("never as the owner", !documents.isEmpty
            && documents.allSatisfy { $0["LSHandlerRank"] as? String == "Alternate" })
        let declared = ["UTExportedTypeDeclarations", "UTImportedTypeDeclarations"]
            .flatMap { info[$0] as? [[String: Any]] ?? [] }
            .compactMap { $0["UTTypeIdentifier"] as? String }
        check("com.unknown.md is left for other apps to declare",
              !declared.isEmpty && !declared.contains("com.unknown.md"), "\(declared)")

        print(failures == 0 ? "\nall good" : "\n\(failures) failing")
        exit(failures == 0 ? 0 : 1)
    }
}
