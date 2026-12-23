import Foundation

/// Webseiten liest Verso wie der Browser, der auch im Hintergrund arbeitet (WebKit): Kennung des installierten
/// Safari, Sprache des Nutzers und die üblichen Kopfzeilen. Fach-APIs bekommen stattdessen die Kennung der App,
/// weil deren Regeln das verlangen (siehe `SourceHTTP.apiUserAgent`).
nonisolated enum BrowserIdentity {
    /// Zusatz, den Safari an die WebKit-Kennung hängt.
    static let applicationName: String = {
        let version = Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"] as? String
        return "Version/\(version ?? "26.0") Safari/605.1.15"
    }()

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) \(applicationName)"

    static let pageAccept = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"

    /// Sprachen des Nutzers in der üblichen Gewichtung: „de-DE,de;q=0.9,en;q=0.8“.
    static func acceptLanguage(_ preferred: [String] = Locale.preferredLanguages) -> String {
        var languages: [String] = []
        for language in preferred.prefix(3) {
            for entry in [language, String(language.prefix { $0 != "-" })] where !languages.contains(entry) { languages.append(entry) }
        }
        if !languages.contains("en") { languages.append("en") }
        return languages.prefix(5).enumerated().map { $0.offset == 0 ? $0.element : "\($0.element);q=0.\(10 - $0.offset)" }.joined(separator: ",")
    }

    /// Kopfzeilen eines Seitenaufrufs.
    static func pageHeaders(accept: String = pageAccept) -> [String: String] {
        ["User-Agent": userAgent, "Accept": accept, "Accept-Language": acceptLanguage(),
         "Sec-Fetch-Dest": "document", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Site": "none"]
    }

    /// Kopfzeilen für ein Bild, das zu einer Seite gehört.
    static func imageHeaders(accept: String, page: String) -> [String: String] {
        var headers = ["User-Agent": userAgent, "Accept": accept, "Accept-Language": acceptLanguage(),
                       "Sec-Fetch-Dest": "image", "Sec-Fetch-Mode": "no-cors", "Sec-Fetch-Site": "cross-site"]
        if let url = URL(string: page), let scheme = url.scheme, let host = url.host { headers["Referer"] = "\(scheme)://\(host)/" }
        return headers
    }
}
