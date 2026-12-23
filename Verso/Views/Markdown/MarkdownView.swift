import SwiftUI
import WebKit

// MARK: - MarkdownView (SwiftUI-Wrapper)

struct MarkdownView: View {
    let markdown: String
    var fontScale: Double = 1.0
    /// Schlüssel für den Höhen-Speicher (z. B. Nachrichten-ID). In der Lazy-Chatliste entstehen
    /// Zeilen beim Scrollen neu – mit der gemerkten Höhe stimmt das Layout sofort (kein Springen).
    var heightKey: String? = nil
    var onRepairDiagram: ((String, String) -> Void)? = nil
    /// Aktionen der Leiste über markiertem Text; leer = keine Leiste.
    var selectionActions: [SelectionAction] = []
    var onSelectionAction: ((SelectionAction, TextSelectionInfo) -> Void)? = nil
    @State var selection: TextSelectionInfo?
    @Environment(\.uiScale) var uiScale
    /// Nachricht, die vorgelesen werden kann (Markierung beim Vorlesen).
    var readAloudId: UUID? = nil

    @State private var webViewHeight: CGFloat

    init(markdown: String, fontScale: Double = 1.0, heightKey: String? = nil, readAloudId: UUID? = nil,
         onRepairDiagram: ((String, String) -> Void)? = nil, selectionActions: [SelectionAction] = [], onSelectionAction: ((SelectionAction, TextSelectionInfo) -> Void)? = nil) {
        self.markdown = markdown
        self.fontScale = fontScale
        self.heightKey = heightKey
        self.readAloudId = readAloudId
        self.onRepairDiagram = onRepairDiagram
        self.selectionActions = selectionActions
        self.onSelectionAction = onSelectionAction
        _webViewHeight = State(initialValue: heightKey.flatMap { RenderedHeightCache.shared.height(for: $0) } ?? 30)
    }

    var body: some View {
        MarkdownWebView(markdown: markdown, fontScale: fontScale, dynamicHeight: $webViewHeight,
                        onSelection: selectionActions.isEmpty ? nil : { selection = $0 }, onRepairDiagram: onRepairDiagram,
                        readAloudId: readAloudId)
            .frame(height: max(webViewHeight, 30))
            .overlay(alignment: .topLeading) { selectionBar }
            .zIndex(selection == nil ? 0 : 1)
            .onChange(of: webViewHeight) { _, height in
                if let heightKey { RenderedHeightCache.shared.store(height, for: heightKey) }
            }
    }
}

extension MarkdownView {
    /// Leiste an der Markierung. Sie darf über die Nachricht hinausragen.
    @ViewBuilder
    var selectionBar: some View {
        if let selection {
            GeometryReader { proxy in
                let width = SelectionBar.width(selectionActions.count, scale: uiScale)
                let x = min(max(selection.rect.midX - width / 2, 0), max(0, proxy.size.width - width))
                // Im sichtbaren Teil des Chats bleiben: über der Markierung, sonst darunter, sonst am unteren Rand.
                let visible = proxy.bounds(of: .scrollView(axis: .vertical)) ?? CGRect(x: 0, y: -SelectionBar.height, width: 0, height: .greatestFiniteMagnitude)
                SelectionBar(actions: selectionActions) { action in
                    self.selection = nil
                    onSelectionAction?(action, selection)
                }
                .offset(x: x, y: SelectionBar.top(for: selection.rect, visible: visible))
                .transition(.opacity)
            }
        }
    }
}

/// Zuletzt gemessene Höhen gerenderter Inhalte (Antworten, interaktive Ausgaben), nur im RAM.
@MainActor
final class RenderedHeightCache {
    static let shared = RenderedHeightCache()
    private var heights: [String: CGFloat] = [:]

    func height(for key: String) -> CGFloat? { heights[key] }

    func store(_ height: CGFloat, for key: String) {
        if heights.count > 2_000 { heights.removeAll(keepingCapacity: true) }
        heights[key] = height
    }
}

// MARK: - NonScrollingWebView
// WKWebView-Unterklasse, die Scroll-Events an den übergeordneten Responder
// (= SwiftUI ScrollView) weiterleitet, statt sie selbst zu schlucken.

private class NonScrollingWebView: WKWebView {
    /// Richtung der laufenden Geste: seitlich gehört sie breiten Tabellen, Formeln und Code.
    private var scrollsSideways = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            scrollsSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        if scrollsSideways {
            super.scrollWheel(with: event)
            return
        }
        // Direkt an den Scrollbereich des Chats statt über die Responder-Kette: So behält AppKit
        // die Geste samt Nachlauf in einer Hand, und beim Übergang zwischen Antwort (Web) und
        // Nutzer-Nachricht (nativ) gibt es keinen Ruck.
        if let outer = enclosingScrollView {
            outer.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

// MARK: - MarkdownWebView (NSViewRepresentable)

struct MarkdownWebView: NSViewRepresentable {
    let markdown: String
    var fontScale: Double = 1.0
    @Binding var dynamicHeight: CGFloat
    var onSelection: ((TextSelectionInfo?) -> Void)?
    var onRepairDiagram: ((String, String) -> Void)? = nil
    var readAloudId: UUID? = nil

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        if readAloudId != nil {
            config.userContentController.add(context.coordinator, name: "readerTap")
            config.userContentController.addUserScript(WKUserScript(source: ReadAloudHighlighter.script,
                                                                    injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        
        config.userContentController.add(context.coordinator, name: "heightChanged")
        config.userContentController.add(context.coordinator, name: "linkClicked")
        config.userContentController.add(context.coordinator, name: "selection")
        config.userContentController.add(context.coordinator, name: "runHTML")
        config.userContentController.add(context.coordinator, name: "copyText")
        config.userContentController.add(context.coordinator, name: "repairDiagram")
        // Texte im Renderer in der App-Sprache.
        let uiTexts: [String: String] = [
            "diagramFailed": L("Diagramm konnte nicht gezeichnet werden – Quelltext:"), "repair": L("Reparieren lassen"),
            "repairing": L("Wird repariert …"), "copy": L("Kopieren"), "copied": L("Kopiert"),
            "simulation": L("Als Simulation anzeigen"), "open": L("offen"), "done": L("erledigt"),
        ]
        if let json = try? JSONSerialization.data(withJSONObject: uiTexts), let text = String(data: json, encoding: .utf8) {
            config.userContentController.addUserScript(WKUserScript(source: "window._ui = \(text);",
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // Links, Zitate und Kästchen in der gewählten Akzentfarbe.
        config.userContentController.addUserScript(WKUserScript(source: Self.accentScript,
                                                                injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        // Abbildungen aus der Recherche kommen über ein eigenes Schema direkt aus dem App-Speicher.
        config.setURLSchemeHandler(ResearchImageSchemeHandler(), forURLScheme: ResearchImageSchemeHandler.scheme)

        let hideScrollbarCSS = """
            ::-webkit-scrollbar { display: none !important; }
            html, body { overflow: hidden !important; }
            """
        let hideScrollbarScript = WKUserScript(
            source: """
                (function() {
                    var s = document.createElement('style');
                    s.textContent = \(Self.jsStringLiteral(hideScrollbarCSS));
                    document.documentElement.appendChild(s);
                })();
                """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(hideScrollbarScript)

        let webView = NonScrollingWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        
        webView.navigationDelegate = context.coordinator

        context.coordinator.webView = webView
        context.coordinator.pendingMarkdown = markdown

        if let (htmlURL, resourcesURL) = Self.bundleURLs() {
            webView.loadFileURL(htmlURL, allowingReadAccessTo: resourcesURL)
        } else {
            webView.loadHTMLString(Self.minimalFallbackHTML, baseURL: nil)
        }
        return webView
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        if let id = coordinator.parent.readAloudId {
            ReadAloudHighlighter.shared.unregister(messageId: id, webView: nsView)
        }
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        // Parent-Struktur aktuell halten: Der Coordinator bekommt in makeCoordinator() nur eine Kopie des
        // Parents; Bindings und Callbacks im JS-Message-Handler sollen dem aktuellen Stand folgen.
        context.coordinator.parent = self
        context.coordinator.fontScale = fontScale
        context.coordinator.updateContent(markdown)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    // MARK: - Hilfsfunktionen

    private static var accentScript: String {
        let color = Theme.accentNSColor(Theme.current.accent)
        func css(_ name: NSAppearance.Name) -> String {
            var text = "#7345DB"
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                guard let rgb = color.usingColorSpace(.sRGB) else { return }
                text = "rgb(\(Int(rgb.redComponent * 255)), \(Int(rgb.greenComponent * 255)), \(Int(rgb.blueComponent * 255)))"
            }
            return text
        }
        let style = ":root { --accent: \(css(.aqua)); } @media (prefers-color-scheme: dark) { :root { --accent: \(css(.darkAqua)); } }"
        return """
            (function() {
                var s = document.createElement('style');
                s.textContent = \(jsStringLiteral(style));
                document.head.appendChild(s);
            })();
            """
    }

    /// Wandelt einen Swift-String in ein sicheres JS-String-Literal um (mit JSON-Encoding).
    static func jsStringLiteral(_ s: String) -> String {
        (try? String(data: JSONEncoder().encode(s), encoding: .utf8)) ?? "\"\""
    }

    // MARK: - Bundle-Pfade ermitteln

    /// Gibt (index.html URL, Resources/-Verzeichnis URL) zurück.
    /// Versucht zuerst den Pfad mit Resources/-Unterordner,
    /// dann direkt im Bundle-Resources (falls Xcode die Struktur flach kopiert).
    static func bundleURLs() -> (html: URL, dir: URL)? {
        let fm = FileManager.default
        guard let bundleRes = Bundle.main.resourceURL else { return nil }

        // Variante 1: Verso/Resources/ → MyApp.app/Contents/Resources/Resources/
        let subDir  = bundleRes.appendingPathComponent("Resources")
        let subHTML = subDir.appendingPathComponent("index.html")
        if fm.fileExists(atPath: subHTML.path) {
            return (subHTML, subDir)
        }

        // Variante 2: Dateien direkt in Resources/ (Xcode hat Ordner-Struktur geflacht)
        let flatHTML = bundleRes.appendingPathComponent("index.html")
        if fm.fileExists(atPath: flatHTML.path) {
            return (flatHTML, bundleRes)
        }

        return nil
    }

    // MARK: - Minimaler Fallback (plain text, kein Markdown)

    static let minimalFallbackHTML = """
    <!DOCTYPE html>
    <html>
    <head><meta charset="UTF-8">
    <style>
    body { margin:0; padding:0; background:transparent;
           font-family:-apple-system,sans-serif; font-size:14px;
           line-height:1.6; word-wrap:break-word; }
    @media(prefers-color-scheme:dark){body{color:#e0e0e0;}}
    code,pre{font-family:'SF Mono',Menlo,monospace;font-size:.88em;
             background:rgba(0,0,0,.08);border-radius:4px;padding:2px 5px;}
    pre{display:block;padding:10px;overflow-x:auto;}pre code{background:none;padding:0;}
    </style>
    </head>
    <body><div id="content"></div>
    <script>
    function updateContent(t){
      document.getElementById('content').textContent=t;
      requestAnimationFrame(function(){
        try{window.webkit.messageHandlers.heightChanged.postMessage(
          document.body.scrollHeight);}catch(e){}
      });
    }
    </script></body></html>
    """

    // MARK: - Coordinator

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: MarkdownWebView
        var isPageLoaded = false
        var pendingMarkdown: String?
        var lastInjectedMarkdown: String?   // Duplikat-Schutz: kein JS wenn Inhalt unverändert
        var lastInjectedFontScale: Double   // ... und kein JS, wenn auch die Skala unverändert ist
        var fontScale: Double
        weak var webView: WKWebView?

        init(_ parent: MarkdownWebView) {
            self.parent = parent
            self.fontScale = parent.fontScale
            self.lastInjectedFontScale = parent.fontScale
        }

        // Seite fertig → ausstehenden Inhalt injizieren
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isPageLoaded = true
            if let md = pendingMarkdown {
                inject(md, into: webView)
                pendingMarkdown = nil
            }
        }

        // SwiftUI hat neuen Markdown-Inhalt (oder eine neue Schriftgröße)
        func updateContent(_ markdown: String) {
            // Kein erneutes Rendern, wenn Inhalt und Schriftgröße gleich sind (z. B. SwiftUI-Update durch andere
            // Nachrichten). Eine reine Änderung der Schriftgröße löst die Injektion ebenfalls aus.
            let contentChanged = markdown != lastInjectedMarkdown
            let scaleChanged = fontScale != lastInjectedFontScale
            guard contentChanged || scaleChanged else { return }
            guard let wv = webView else { pendingMarkdown = markdown; return }
            if isPageLoaded {
                inject(markdown, into: wv)
            } else {
                pendingMarkdown = markdown
            }
        }

        // Sicheres JS-Encoding via JSONEncoder (kein manuelles Escaping nötig)
        // Rate-limiting während Streaming: max alle 150ms injizieren (Performance!)
        private var lastInjectTime: Date = .distantPast
        private var injectTimer: Timer?

        private func inject(_ markdown: String, into webView: WKWebView) {
            // Falls gerade gestreamt wird, drosseln wir die Updates
            let now = Date()
            let streaming = markdown.count > (lastInjectedMarkdown?.count ?? 0) + 1 // Heuristik für Streaming

            if streaming && now.timeIntervalSince(lastInjectTime) < 0.15 {
                // Zu schnell → Timer setzen für das finale Update des Chunks
                injectTimer?.invalidate()
                injectTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                    guard let self, let wv = self.webView else { return }
                    self.performInject(markdown, into: wv)
                }
                return
            }

            performInject(markdown, into: webView)
        }

        private func performInject(_ markdown: String, into webView: WKWebView) {
            guard
                let data   = try? JSONEncoder().encode(markdown),
                let jsStr  = String(data: data, encoding: .utf8)
            else { return }
            
            lastInjectTime = Date()
            injectTimer?.invalidate()
            injectTimer = nil

            lastInjectedMarkdown = markdown
            lastInjectedFontScale = fontScale
            let readAloudId = parent.readAloudId
            webView.evaluateJavaScript("updateContent(\(jsStr), \(fontScale));") { [weak webView] _, _ in
                // Neuer Inhalt: Markierung (falls gerade vorgelesen wird) neu aufsetzen.
                guard let readAloudId, let webView else { return }
                MainActor.assumeIsolated { ReadAloudHighlighter.shared.register(webView, messageId: readAloudId) }
            }
        }

        // Höhe und Link-Klicks vom JS empfangen
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            switch message.name {
            case "heightChanged":
                if let raw = message.body as? Double {
                    let h = CGFloat(raw) + 2
                    DispatchQueue.main.async {
                        // Wachsen sofort (sonst fehlt die letzte Zeile), schrumpfen erst ab 5 px –
                        // verhindert Mikrozittern bei einfließendem Text.
                        let current = self.parent.dynamicHeight
                        if h > current + 0.5 || current - h > 5 {
                            self.parent.dynamicHeight = h
                        }
                    }
                }
            case "linkClicked":
                if let urlStr = message.body as? String, let url = URL(string: urlStr) {
                    if url.scheme == ResearchImageSchemeHandler.scheme {
                        // Abbildung aus der Recherche: groß im eigenen Fenster.
                        if let id = UUID(uuidString: url.host ?? ""), let image = NSImage(contentsOf: AppStorageLocation.imageFile(id: id)) {
                            DispatchQueue.main.async { OptimizedImageView.openImageWindow(image) }
                        }
                    } else {
                        NSWorkspace.shared.open(url)
                    }
                }
            case "selection":
                let dict = message.body as? [String: Any]
                let number = { (key: String) in CGFloat((dict?[key] as? NSNumber)?.doubleValue ?? 0) }
                let text = (dict?["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let info = text.isEmpty ? nil : TextSelectionInfo(text: text, rect: CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height")))
                DispatchQueue.main.async { self.parent.onSelection?(info) }
            case "repairDiagram":
                if let dict = message.body as? [String: Any], let source = dict["source"] as? String {
                    let error = dict["error"] as? String ?? ""
                    DispatchQueue.main.async { self.parent.onRepairDiagram?(source, error) }
                }
            case "copyText":
                if let text = message.body as? String {
                    DispatchQueue.main.async {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            case "readerTap":
                guard let dict = message.body as? [String: Any], let id = parent.readAloudId else { break }
                if let segment = dict["segment"] as? Int, let word = dict["word"] as? Int {
                    DispatchQueue.main.async { ReadAloudHighlighter.shared.handleTap(messageId: id, segment: segment, word: word) }
                } else if let top = (dict["top"] as? NSNumber)?.doubleValue, let height = (dict["height"] as? NSNumber)?.doubleValue {
                    if let webView = message.webView { DispatchQueue.main.async { ReadAloudHighlighter.shared.handlePlace(in: webView, top: top, height: height) } }
                }
            case "runHTML":
                if let html = message.body as? String, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DispatchQueue.main.async { HTMLArtifactView.openWindow(html: html) }
                }
            default: break
            }
        }
    }
}

// MARK: - Abbildungen aus der Recherche

/// Liefert `verso-image://<UUID>` aus dem Bildspeicher der App – nur Bilder, nur lokale Dateien.
final class ResearchImageSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "verso-image"

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let id = UUID(uuidString: url.host ?? ""),
              let data = try? Data(contentsOf: AppStorageLocation.imageFile(id: id)) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime: String
        switch DataDownloader.classify(data.prefix(16)).kind {
        case "PNG": mime = "image/png"
        case "JPEG": mime = "image/jpeg"
        case "GIF": mime = "image/gif"
        case "RIFF (z. B. WebP)": mime = "image/webp"
        default:
            urlSchemeTask.didFailWithError(URLError(.cannotDecodeContentData))
            return
        }
        urlSchemeTask.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

