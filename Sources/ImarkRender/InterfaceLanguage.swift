import Foundation

/// The interface language for the web pages, and its strings.
///
/// macOS has already matched the person's preferred languages against the
/// bundle's .lproj folders (Support/localize.mjs writes one per
/// Support/Localizations/<code>.json), so the page is told the result rather
/// than choosing for itself, and gets that folder's table: the same strings the
/// native controls read, from the same file. English has an empty table, which
/// leaves every key as written.
public enum InterfaceLanguage {
    /// The Mac's regional format can differ from the app's preferred language.
    public static var dateLocale: String {
        let identifier = UserDefaults.standard.string(forKey: "AppleLocale") ?? Locale.current.identifier
        return Locale(identifier: identifier).identifier(.bcp47)
    }

    public static let code: String = Bundle.main.preferredLocalizations.first ?? "en"

    /// Read once: the language cannot change while the app is running.
    public static let strings: [String: String] = {
        guard code != "en",
              let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings"),
              let table = NSDictionary(contentsOf: url) as? [String: String]
        else { return [:] }
        return table
    }()
}
