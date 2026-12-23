import Foundation
import WebKit
import PDFKit
import os

/// Service zum Abrufen und Bereinigen von Webinhalten.
class WebContentService {
    static let shared = WebContentService()

    /// Lädt den Inhalt einer Webseite und extrahiert ausschließlich bereinigte Textfelder.
    /// Versucht primär einen Headless-Browser (WKWebView), damit auch JavaScript-Seiten ihren
    /// fertigen DOM-Inhalt liefern. Fällt auf statisches HTTP zurück, falls das scheitert.
    func fetchContent(from url: URL) async throws -> String {
        try await fetchContent(from: url, offset: 0, maxCharacters: Int.max)
    }

    /// Gibt einen Abschnitt des bereinigten Gesamttexts zurück. `offset` zählt Zeichen im
    /// bereinigten Text (nicht HTML-Bytes); dadurch kann das Modell dieselbe Seite deterministisch
    /// in mehreren Tool-Aufrufen lesen.
    func fetchContent(from url: URL, offset: Int, maxCharacters: Int) async throws -> String {
        guard offset >= 0 else {
            throw NSError(domain: "WebContentService", code: -4,
                          userInfo: [NSLocalizedDescriptionKey: "Der Offset darf nicht negativ sein."])
        }
        let limit = max(1, maxCharacters)
        let fullText = try await fetchFullContent(from: url)
        guard !fullText.isEmpty else {
            throw NSError(domain: "WebContentService", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "Auf der Seite wurden keine fertigen Textfelder gefunden."])
        }

        return Self.sliceContent(fullText, offset: offset, maxCharacters: limit)
    }

    static func sliceContent(_ fullText: String, offset: Int, maxCharacters limit: Int) -> String {
        let safeOffset = min(max(0, offset), fullText.count)
        let start = fullText.index(fullText.startIndex, offsetBy: safeOffset)
        let available = fullText.count - safeOffset
        let endOffset = safeOffset + min(max(1, limit), available)
        let end = fullText.index(fullText.startIndex, offsetBy: endOffset)
        var result = String(fullText[start..<end])

        if safeOffset > 0 {
            result = "[Bereinigter Seiteninhalt ab Zeichen \(safeOffset)]\n\n" + result
        }
        if endOffset < fullText.count {
            result += "\n\n[Weitere bereinigte Inhalte verfügbar. Für den nächsten Abschnitt browse_url erneut mit offset=\(endOffset) aufrufen.]"
        } else if safeOffset >= fullText.count {
            result = "[Offset \(offset) liegt hinter dem verfügbaren Seiteninhalt von \(fullText.count) Zeichen. Es gibt keinen weiteren Text.]"
        }
        return result
    }

    private func fetchFullContent(from url: URL) async throws -> String {
        // Direkte PDF-Links nicht durch WKWebView schicken: Dessen DOM liefert keinen Dokumenttext.
        if url.pathExtension.lowercased() == "pdf" {
            return try await fetchStaticContent(from: url)
        }
        do {
            return try await fetchDynamicContent(from: url)
        } catch {
            try Task.checkCancellation()
            AppLog.tools.info("WKWebView-Fallback auf statischen Download für \(url): \(error.localizedDescription)")
            return try await fetchStaticContent(from: url)
        }
    }

    /// Text der im Hintergrund dargestellten Seite, ohne Rückfall auf den einfachen Download.
    @MainActor
    func renderedText(of url: URL, timeout: TimeInterval) async throws -> String {
        try await fetchDynamicContent(from: url, timeout: timeout)
    }

    static func error(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "WebContentService", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// Zwischenseite, die den Browser prüft, statt des Inhalts.
    nonisolated static func isBrowserCheck(_ text: String) -> Bool {
        let head = text.lowercased()
        guard head.count < 1_400 else { return false }
        return ["just a moment", "nur einen moment", "einen moment, bitte", "checking your browser", "checking if the site connection is secure", "verify you are human",
                "bestätigen sie, dass sie ein mensch sind", "are you a robot", "enable javascript and cookies to continue", "attention required!",
                "unusual traffic", "ungewöhnlichen datenverkehr"].contains { head.contains($0) }
    }

    @MainActor
    private func fetchDynamicContent(from url: URL, timeout: TimeInterval = 30) async throws -> String {
        let scraper = WebScraper(timeout: timeout)
        let rawText = try await scraper.fetch(url: url)
        let cleaned = cleanText(rawText)
        guard !cleaned.isEmpty else {
            throw NSError(domain: "WebScraper", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "Kein fertiger Text im gerenderten DOM gefunden"])
        }
        return cleaned
    }

    private func fetchStaticContent(from url: URL) async throws -> String {
        var request = URLRequest(url: url)
        BrowserIdentity.pageHeaders().forEach { request.setValue($1, forHTTPHeaderField: $0) }
        // 20 s: Der WKWebView-Versuch davor kann schon bis zu 30 s gedauert haben.
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "WebContentService", code: http.statusCode,
                         userInfo: [NSLocalizedDescriptionKey: "HTTP-Fehler \(http.statusCode)"])
        }

        // Ein Server darf PDF auch ohne .pdf-Endung liefern (z.B. Download-Endpunkte).
        // PDFKit extrahiert Text seitenweise; der bestehende Offset-Slicer oben ist damit
        // für PDF und HTML identisch.
        let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("application/pdf") || data.starts(with: Data("%PDF-".utf8)) {
            guard data.count <= Self.maxPDFBytes else {
                throw NSError(domain: "WebContentService", code: -6,
                              userInfo: [NSLocalizedDescriptionKey: "PDF ist größer als 25 MB und wird zum Schutz der App nicht verarbeitet."])
            }
            return try await Task.detached(priority: .userInitiated) {
                try Self.extractPDFText(from: data)
            }.value
        }

        // Content-Type-Check: Bilder und Binärdateien nicht als Text ans Modell geben.
        let looksTextual = contentType.isEmpty
            || contentType.contains("text")
            || contentType.contains("html")
            || contentType.contains("xml")
            || contentType.contains("json")
        guard looksTextual else {
            throw NSError(domain: "WebContentService", code: -5,
                         userInfo: [NSLocalizedDescriptionKey: "Inhalt ist keine Textseite (Content-Type: \(contentType))"])
        }

        guard let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else {
            throw NSError(domain: "WebContentService", code: -1,
                         userInfo: [NSLocalizedDescriptionKey: "Inhalt konnte nicht als Text interpretiert werden"])
        }
        return cleanText(stripHTML(html))
    }

    private static let maxPDFBytes = 25 * 1024 * 1024
    nonisolated private static let maxPDFCharacters = 2_000_000

    /// Reine Textextraktion für URL-PDFs. Lokale Uploads behalten ihren separaten
    /// Dokumentprozessor einschließlich optionaler Bildbeschreibung.
    nonisolated static func extractPDFText(from data: Data) throws -> String {
        guard let document = PDFDocument(data: data) else {
            throw NSError(domain: "WebContentService", code: -7,
                          userInfo: [NSLocalizedDescriptionKey: "PDF konnte nicht gelesen werden."])
        }
        var text = "[PDF-Dokument, \(document.pageCount) Seiten]\n\n"
        let pageLimit = min(document.pageCount, 500)
        for pageIndex in 0..<pageLimit {
            try Task.checkCancellation()
            guard let pageText = document.page(at: pageIndex)?.string,
                  !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let remaining = maxPDFCharacters - text.count
            guard remaining > 0 else { break }
            text += "[Seite \(pageIndex + 1)]\n"
            text += String(pageText.prefix(remaining)) + "\n\n"
        }
        if document.pageCount > pageLimit || text.count >= maxPDFCharacters {
            text += "[Der extrahierte PDF-Text wurde aus Sicherheits- und Kontextgründen begrenzt.]"
        }
        guard text.contains("[Seite ") else {
            throw NSError(domain: "WebContentService", code: -8,
                          userInfo: [NSLocalizedDescriptionKey: "Das PDF enthält keinen auswählbaren Text; möglicherweise ist es ein Scan."])
        }
        return text
    }

    /// Entfernt aktive/strukturelle HTML-Blöcke und extrahiert Text mit lesbaren Zeilenumbrüchen.
    /// Der Fallback ist absichtlich konservativ: keine Attribute, URLs, Skripte, Styles oder
    /// Metadaten wandern in den Modellkontext.
    private func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        // Der komplette <head> besteht aus Metadaten/Preloads und ist kein Seiteninhalt.
        text = text.replacingOccurrences(of: "(?s)<head\\b[^>]*>.*?</head>", with: " ", options: [.regularExpression, .caseInsensitive])
        for tag in ["script", "style", "noscript", "template", "svg", "canvas", "iframe", "object", "embed", "nav", "footer", "aside", "form", "dialog"] {
            text = text.replacingOccurrences(
                of: "(?s)<\(tag)\\b[^>]*>.*?</\(tag)>",
                with: " ", options: [.regularExpression, .caseInsensitive]
            )
        }
        // Block-Tags werden vor dem Entfernen der übrigen Tags in Zeilenumbrüche umgewandelt.
        text = text.replacingOccurrences(
            of: "</?(?:h[1-6]|p|li|blockquote|pre|td|th|dt|dd|br|div|section|article|main|tr)[^>]*>",
            with: "\n", options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return decodeHTMLEntities(text)
    }

    /// Bereinigt den extrahierten Text von Metadaten-/Navigationsresten, überflüssigen Leer-
    /// räumen und doppelten Zeilen. Die Zeilen kommen aus fertigen Textfeldern, nicht aus der
    /// DOM-Gliederung.
    private func cleanText(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        var cleanedLines: [String] = []
        var previous: String?
        for rawLine in lines {
            let line = rawLine
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 2, line != previous else { continue }
            cleanedLines.append(line)
            previous = line
        }
        return cleanedLines.joined(separator: "\n\n")
    }

    private func decodeHTMLEntities(_ text: String) -> String {
        let namedEntities: [String: String] = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&#39;": "'", "&apos;": "'", "&mdash;": "—", "&ndash;": "–", "&hellip;": "…",
            "&rsquo;": "'", "&lsquo;": "'", "&ldquo;": "„", "&rdquo;": "”",
        ]
        var decoded = text
        for (entity, replacement) in namedEntities {
            decoded = decoded.replacingOccurrences(of: entity, with: replacement)
        }

        guard let regex = try? NSRegularExpression(pattern: "&#(?:x([0-9A-Fa-f]+)|([0-9]+));") else {
            return decoded
        }
        let nsRange = NSRange(decoded.startIndex..<decoded.endIndex, in: decoded)
        let matches = regex.matches(in: decoded, range: nsRange)
        let mutable = NSMutableString(string: decoded)
        for match in matches.reversed() {
            let hex = match.range(at: 1).location == NSNotFound
                ? nil
                : (decoded as NSString).substring(with: match.range(at: 1))
            let decimal = match.range(at: 2).location == NSNotFound
                ? nil
                : (decoded as NSString).substring(with: match.range(at: 2))
            let value = UInt32(hex ?? decimal ?? "", radix: hex != nil ? 16 : 10)
            let replacement = value.flatMap(Unicode.Scalar.init).map(String.init) ?? " "
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }
}

// MARK: - Headless WKWebView Scraper

@MainActor
private class WebScraper: NSObject, WKNavigationDelegate {
    private var webView: WKWebView!
    private var continuation: CheckedContinuation<String, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var statusCode = 200
    private let timeout: TimeInterval

    /// Cookies und Speicher teilen sich alle Abrufe, nur im Speicher und nur bis zum Beenden der App.
    private static let dataStore = WKWebsiteDataStore.nonPersistent()

    init(timeout: TimeInterval) {
        self.timeout = timeout
        super.init()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.dataStore
        config.applicationNameForUserAgent = BrowserIdentity.applicationName
        config.mediaTypesRequiringUserActionForPlayback = .all
        // Übliche Fenstergröße: Ohne Fläche laden viele Seiten ihren Inhalt nicht nach.
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        webView.navigationDelegate = self
    }

    /// Native WebKit Ad-Blocker für Cookie-Banner (verhindert das Laden von Skripten/Elementen).
    private static let blockerJSON = """
    [
        {
            "trigger": { "url-filter": ".*" },
            "action": { "type": "css-display-none", "selector": ".cookie-banner, #cookie-notice, .fc-consent-root, .cmpbox, #cmpbox, .cmpcontainer" }
        }
    ]
    """

    func fetch(url: URL) async throws -> String {
        // Auf die kompilierten Cookie-Blocker-Regeln warten, bevor geladen wird: Nach dem Seitenaufbau
        // installierte Regeln wirken nicht mehr.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "CookieBlocker", encodedContentRuleList: Self.blockerJSON
            ) { list, _ in
                if let list = list {
                    self.webView.configuration.userContentController.add(list)
                }
                cont.resume()
            }
        }

        return try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            webView.load(request)

            self.timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if !Task.isCancelled {
                    self.resume(throwing: NSError(domain: "WebScraper", code: -2, userInfo: [NSLocalizedDescriptionKey: "WKWebView Timeout"]))
                }
            }
            Task { await self.watch() }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse { statusCode = http.statusCode }
        return .allow
    }

    /// Beobachtet die Seite und liest sie, sobald ihr Text steht; Werbung und Zähler dürfen weiterladen.
    /// Manche Seiten prüfen erst kurz den Browser und laden dann von selbst weiter: Das wartet Verso ab.
    /// Verlangt die Seite eine Eingabe (Captcha), bleibt sie ungelesen; die Bestätigung ist Sache des Nutzers.
    private func watch() async {
        let start = Date()
        var length = -1, checked = false
        while continuation != nil {
            try? await Task.sleep(for: .milliseconds(400))
            let state = try? await webView.evaluateJavaScript("[document.readyState, document.title, String(document.body ? document.body.innerText.length : 0), document.body ? document.body.innerText.slice(0, 1200) : '']") as? [String]
            guard continuation != nil, let state, state.count == 4, state[0] != "loading", webView.url != nil else { continue }
            let waited = Date().timeIntervalSince(start), current = Int(state[2]) ?? 0
            defer { length = current }
            if WebContentService.isBrowserCheck(state[1] + " " + state[3]) {
                checked = true
                guard waited > min(15, timeout - 1) else { continue }
                return resume(throwing: WebContentService.error(-9, "Die Seite verlangt eine Bestätigung im Browser und lässt sich nicht automatisch lesen."))
            }
            // Zwischen Prüfung und eigentlicher Seite ist das Dokument kurz leer.
            if current == 0, checked || waited < 6 { continue }
            let isComplete = state[0] == "complete" && !webView.isLoading
            if statusCode >= 400 {
                guard isComplete || waited > 6 else { continue }
                return resume(throwing: WebContentService.error(statusCode, "HTTP-Fehler \(statusCode)"))
            }
            // Fertig, oder der Text wächst nicht mehr. Kurze Texte bekommen Zeit für Nachgeladenes.
            guard current == length, current > 1_500 || waited > 5, isComplete || current > 400 else { continue }
            return extract()
        }
    }

    private func extract() {
        // Javascript Pipeline:
        // 1. wartet auf clientseitig gerenderten Inhalt und lädt Lazy-Content nach
        // 2. entfernt Navigation, Dialoge, Werbung, Metadaten und aktive Elemente
        // 3. wählt den semantisch größten Inhaltscontainer
        // 4. extrahiert nur fertige Textfelder statt DOM-Outline/innerHTML
        let js = """
        (async function() {
            const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
            await wait(500);

            // Cookie-/Consent-Banner zuerst ausblenden, damit sie nicht als Artikeltext gelten.
            const style = document.createElement('style');
            style.innerHTML = `
                [id*='cookie' i], [class*='cookie' i], 
                [id*='consent' i], [class*='consent' i], 
                [id*='banner' i], [class*='banner' i], 
                [id*='gdpr' i], [class*='gdpr' i], 
                [id*='overlay' i], [class*='overlay' i], 
                [id*='popup' i], [class*='popup' i],
                .fc-consent-root, .cmpbox, .cmpcontainer {
                    display: none !important;
                }
                body { overflow: auto !important; }
            `;
            document.head.appendChild(style);

            // Auto-Scroll für Lazy-Loading, mit festem Budget gegen Endlosschleifen.
            await new Promise(resolve => {
                let totalHeight = 0;
                let distance = 800;
                let timer = setInterval(() => {
                    let scrollHeight = document.body.scrollHeight;
                    window.scrollBy(0, distance);
                    totalHeight += distance;

                    if (totalHeight >= scrollHeight || totalHeight > 12000) {
                        clearInterval(timer);
                        setTimeout(resolve, 800);
                    }
                }, 100);
            });

            const removeSelectors = [
                'script', 'style', 'noscript', 'template', 'svg', 'canvas', 'iframe',
                'object', 'embed', 'nav', 'footer', 'aside', 'form', 'dialog',
                '[role="dialog"]', '[role="navigation"]', '[aria-modal="true"]',
                '[aria-hidden="true"]', '[hidden]', 'meta', 'link',
                'time', '[itemprop="datePublished"]', '[itemprop="dateModified"]',
                '[class*="byline" i]', '[class*="author" i]', '[class*="metadata" i]'
            ];
            document.querySelectorAll(removeSelectors.join(',')).forEach(el => el.remove());

            // Falls der Content nicht in article/main steckt, entferne typische Seiten- und
            // Empfehlungskästen anhand von id/class. Article/Main selbst bleiben erhalten.
            const junkMarker = /cookie|consent|gdpr|banner|popup|modal|sidebar|breadcrumb|share|social|newsletter|subscribe|advert|(^|[-_ ])ads?($|[-_ ])|related|recommend|comments?|table[-_ ]of[-_ ]contents?|(^|[-_ ])toc($|[-_ ])|pagination|pager/i;
            Array.from(document.querySelectorAll('body *')).forEach(el => {
                if (el.matches('article, main, [role="main"]')) return;
                const marker = `${el.id || ''} ${typeof el.className === 'string' ? el.className : ''}`;
                if (junkMarker.test(marker)) el.remove();
            });

            const candidates = Array.from(document.querySelectorAll('article, main, [role="main"]'));
            candidates.sort((a, b) => (b.innerText || '').length - (a.innerText || '').length);
            let root = candidates[0] || document.body;
            if ((root.innerText || '').trim().length < 300) root = document.body;

            const fields = Array.from(root.querySelectorAll(
                'h1, h2, h3, h4, h5, h6, p, li, blockquote, pre, td, th, figcaption, dt, dd'
            ));
            const lines = [];
            const seen = new Set();
            for (const field of fields) {
                if (field.closest('nav, footer, aside, form, dialog, [role="dialog"]')) continue;
                const value = (field.innerText || field.textContent || '')
                    .replace(/\\s+/g, ' ')
                    .trim();
                if (value.length < 2 || seen.has(value)) continue;
                seen.add(value);
                lines.push(value);
            }

            // Einige React-/Vue-Seiten verwenden nur div/span als Textfelder. Erst wenn keine
            // semantischen Felder existieren, fällt der Extraktor auf sichtbare Body-Zeilen zurück.
            if (lines.length === 0) {
                return (root.innerText || document.body.innerText || '')
                    .split(/\\n+/)
                    .map(value => value.replace(/\\s+/g, ' ').trim())
                    .filter(value => value.length >= 2)
                    .join('\\n');
            }
            return lines.join('\\n');
        })();
        """
        
        // callAsyncJavaScript statt evaluateJavaScript: Die async-IIFE liefert ein Promise, auf das
        // evaluateJavaScript nicht wartet (WKError 5).
        // Eigene Content-World: Seitenskripte sehen und verändern die Extraktion nicht.
        let body = "return await " + js.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ";"))
        webView.callAsyncJavaScript(body, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            switch result {
            case .success(let value):
                if let text = value as? String {
                    self?.resume(returning: text)
                } else {
                    self?.resume(throwing: NSError(domain: "WebScraper", code: -3, userInfo: [NSLocalizedDescriptionKey: "Kein Text extrahiert"]))
                }
            case .failure(let error):
                self?.resume(throwing: error)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        resume(throwing: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resume(throwing: error)
    }

    private func resume(returning text: String) {
        timeoutTask?.cancel()
        if let cont = continuation {
            continuation = nil
            cont.resume(returning: text)
        }
    }

    private func resume(throwing error: Error) {
        timeoutTask?.cancel()
        if let cont = continuation {
            continuation = nil
            cont.resume(throwing: error)
        }
    }
}
