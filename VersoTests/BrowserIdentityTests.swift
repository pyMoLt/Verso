import XCTest
@testable import Verso

/// Auftreten im Web: Seiten wie im Browser, Fach-APIs mit der Kennung der App.
@MainActor
final class BrowserIdentityTests: XCTestCase {
    func testPagesLookLikeSafari() {
        let headers = BrowserIdentity.pageHeaders()
        XCTAssertNotNil(headers["User-Agent"]?.range(of: #"^Mozilla/5\.0 \(Macintosh; .*\) AppleWebKit/.* Version/[\d.]+ Safari/[\d.]+$"#, options: .regularExpression))
        for word in ["bot", "verso", "curl", "python"] { XCTAssertFalse(headers["User-Agent"]!.lowercased().contains(word), word) }
        XCTAssertEqual(BrowserIdentity.acceptLanguage(["de-DE", "en-GB"]), "de-DE,de;q=0.9,en-GB;q=0.8,en;q=0.7")
        XCTAssertEqual(BrowserIdentity.acceptLanguage(["fr"]), "fr,en;q=0.9")
        XCTAssertEqual(BrowserIdentity.imageHeaders(accept: "image/png", page: "https://a.de/b/c")["Referer"], "https://a.de/")
    }

    /// Regeln des Limiters von SearXNG (botdetection): Accept mit text/html, Sprache, Sec-Fetch eines Seitenaufrufs.
    func testSearXNGLimiterAcceptsTheHeaders() {
        let headers = SearchService.searxngPageHeaders
        XCTAssertTrue(headers["Accept"]!.contains("text/html") && headers["Accept"]!.contains("application/json"))
        XCTAssertFalse(headers["Accept-Language"]!.isEmpty)
        XCTAssertEqual([headers["Sec-Fetch-Mode"], headers["Sec-Fetch-Site"], headers["Sec-Fetch-Dest"]], ["navigate", "none", "document"])
    }

    func testAPIsGetTheAppIdentity() {
        XCTAssertTrue(SourceHTTP.apiUserAgent.hasPrefix("Verso/"))
        var settings = ResearchSettings()
        settings.apiContactEmail = "a@b.de"
        XCTAssertTrue(settings.apiUserAgent.contains("a@b.de"))
        XCTAssertTrue(ResearchImages.wantsAppIdentity(URL(string: "https://upload.wikimedia.org/x.png")!))
        XCTAssertFalse(ResearchImages.wantsAppIdentity(URL(string: "https://notwikimedia.org/x.png")!))
    }

    func testBrowserCheckIsNotContent() {
        XCTAssertTrue(WebContentService.isBrowserCheck("Just a moment... Checking your browser before accessing example.com"))
        XCTAssertFalse(WebContentService.isBrowserCheck("Glykolyse. Die Glykolyse baut Glucose ab."))
        XCTAssertFalse(WebContentService.isBrowserCheck("Just a moment " + String(repeating: "Text über Enzyme. ", count: 100)))
    }

    func testStackExchangeAddressesUseTheAPI() {
        let id = StackExchangeSource.question(in: URL(string: "https://math.stackexchange.com/questions/12/titel")!)
        XCTAssertEqual(id?.site, "math"); XCTAssertEqual(id?.id, "12")
        XCTAssertNil(StackExchangeSource.question(in: URL(string: "https://stackoverflow.com/tags/swift")!))
        XCTAssertNil(StackExchangeSource.question(in: URL(string: "https://example.com/questions/12")!))
    }

    func testPortraitsAreNoFigures() {
        XCTAssertFalse(ResearchImages.isMeaningful("Dr. rer. nat. Fabienne Reh"))
        XCTAssertFalse(ResearchImages.isMeaningful("Prof. Dr. med. Anna Beispiel-Muster"))
        XCTAssertTrue(ResearchImages.isMeaningful("Regulation der Glykolyse durch ATP und AMP"))
        XCTAssertTrue(ResearchImages.isMeaningful("Dr. House erklärt den Ablauf der Glykolyse im Zytosol"))
    }

    func testDerivedWordsShareTheirStem() {
        XCTAssertEqual(Set(["reguliert", "Regulation", "Regulierung", "regulieren", "regulated"].flatMap(PassageRanker.tokens)).count, 1)
        XCTAssertEqual(PassageRanker.tokens("nitrate"), PassageRanker.tokens("Nitrat"))
    }

    func testUnreachableTunnelIsExplained() {
        XCTAssertTrue(ChatViewModel.SearXNGPingResult.limited(["brave"]).isReachable)
        XCTAssertFalse(ChatViewModel.SearXNGPingResult.httpStatus(530).isReachable)
    }

    func testBlockedEnginesCountAsOutage() {
        XCTAssertEqual(SourceHealth.classify(SearchService.SearchError.enginesUnavailable("google, bing")), .outage)
        XCTAssertNil(SourceHealth.classify(SearchService.SearchError.noResults))
    }

    /// Echte Seiten, nur mit `TEST_RUNNER_VERSO_LIVE=1`: Was kommt an, was wird gelesen?
    func testRealPages() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VERSO_LIVE"] == "1", let list = env["VERSO_PAGES"] else { throw XCTSkip("Live-Test nur mit VERSO_LIVE=1 und VERSO_PAGES") }
        var settings = ResearchSettings()
        settings.imagesEnabled = false
        let configuration = settings
        let lines = await withTaskGroup(of: String.self) { group in
            for address in list.split(separator: " ").map(String.init) {
                group.addTask {
                    let start = Date()
                    var plain = "–"
                    do { plain = "\(try ContentExtractor.extract(try await WebFetcher().fetch(URL(string: address)!)).characterCount) Zeichen" } catch { plain = "\(error)" }
                    let read = await WebResearchPipeline.fetchContent(SearchHit(source: .searxng, title: "", url: address, snippet: "", rank: 0), configuration)?.blocks.joined(separator: " ") ?? ""
                    return String(format: "%5.1f s | %@ | direkt %@ | gelesen %d | %@", Date().timeIntervalSince(start), address, plain, read.count, String(read.prefix(70)))
                }
            }
            return await group.reduce(into: [String]()) { $0.append($1) }
        }
        try lines.sorted().joined(separator: "\n").write(toFile: env["VERSO_LIVE_OUT"] ?? NSTemporaryDirectory() + "/seiten.txt", atomically: true, encoding: .utf8)
    }
}
