import Foundation

/// Datenquellen der Websuche. Jede ist einzeln schaltbar.
nonisolated enum ResearchSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case searxng
    case wikipedia
    case europePMC = "europepmc"
    case pubmed
    case arxiv
    case stackExchange = "stackexchange"
    case openAlex = "openalex"
    case semanticScholar = "semanticscholar"
    case medlinePlus = "medlineplus"
    case openFDA = "openfda"
    /// Exa über MCP – nur Fallback, wenn die anderen Quellen zu wenig liefern.
    case exa
    /// Brave Search über offizielle REST-API – nur Fallback, wenn aktiviert und API-Key vorhanden.
    case brave

    var id: String { rawValue }

    var label: String {
        switch self {
        case .searxng:       return L("SearXNG (Websuche)")
        case .wikipedia:     return L("Wikipedia")
        case .europePMC:     return L("Europe PMC (Medizin/Biologie)")
        case .pubmed:        return L("PubMed (Medizin/Biologie)")
        case .arxiv:         return L("arXiv (Naturwissenschaft/Technik)")
        case .stackExchange: return L("Stack Exchange")
        case .openAlex:      return L("OpenAlex (Fachliteratur aller Fächer)")
        case .semanticScholar: return L("Semantic Scholar (Fachliteratur)")
        case .medlinePlus:   return L("MedlinePlus (Gesundheitsthemen, Englisch)")
        case .openFDA:       return L("openFDA (US-Fachinformationen zu Arzneimitteln)")
        case .exa:           return L("Exa (Fallback über MCP)")
        case .brave:         return L("Brave Search (Fallback mit API-Key)")
        }
    }

    /// Kurzname für Statuszeilen.
    var shortName: String {
        switch self {
        case .searxng: return "SearXNG"
        case .wikipedia: return "Wikipedia"
        case .europePMC: return "Europe PMC"
        case .pubmed: return "PubMed"
        case .arxiv: return "arXiv"
        case .stackExchange: return "Stack Exchange"
        case .openAlex: return "OpenAlex"
        case .semanticScholar: return "Semantic Scholar"
        case .medlinePlus: return "MedlinePlus"
        case .openFDA: return "openFDA"
        case .exa: return "Exa"
        case .brave: return "Brave"
        }
    }

    /// Fachdatenbanken führen ihre Texte auf Englisch; deutsche Anfragen finden dort fast nichts.
    var searchesInEnglish: Bool {
        switch self {
        case .europePMC, .pubmed, .arxiv, .stackExchange, .openAlex, .semanticScholar, .medlinePlus, .openFDA: true
        case .searxng, .wikipedia, .exa, .brave: false
        }
    }

    /// Findet nur Texte mit allen Wörtern der Anfrage: Lange Anfragen gehen leer aus und werden gekürzt wiederholt.
    var needsAllWords: Bool { ![.searxng, .exa, .brave].contains(self) }

    var systemImage: String {
        switch self {
        case .searxng:       return "magnifyingglass"
        case .wikipedia:     return "book.closed"
        case .europePMC:     return "cross.case"
        case .pubmed:        return "stethoscope"
        case .arxiv:         return "atom"
        case .stackExchange: return "bubble.left.and.text.bubble.right"
        case .openAlex:      return "books.vertical"
        case .semanticScholar: return "graduationcap"
        case .medlinePlus:   return "heart.text.square"
        case .openFDA:       return "pills"
        case .exa:           return "sparkle.magnifyingglass"
        case .brave:         return "shield.lefthalf.filled"
        }
    }

    var help: String {
        switch self {
        case .searxng:       return L("Allgemeine Websuche über eine eigene SearXNG-Instanz.")
        case .wikipedia:     return L("Artikel direkt über die Wikipedia-API – sauberer Text ohne Seitenmenüs.")
        case .europePMC:     return L("Fachartikel mit Abstracts aus Europe PMC (enthält PubMed).")
        case .pubmed:        return L("Fachartikel mit Abstracts direkt aus PubMed (NCBI). Kostenlos, ohne Key bis 3 Anfragen pro Sekunde; Abbildungen aus PubMed-Central-Artikeln.")
        case .arxiv:         return L("Preprints aus Physik, Mathematik, Informatik, Biologie.")
        case .stackExchange: return L("Beste Antworten von Stack Overflow und anderen Stack-Exchange-Seiten. Ohne Key etwa 300 Anfragen pro Tag.")
        case .openAlex:      return L("Offener Katalog wissenschaftlicher Arbeiten aller Fächer, mit Abstracts. Kostenlos, ohne Key.")
        case .semanticScholar: return L("Fachartikel mit Abstracts und Kurzfassungen. Ohne Key gemeinsamer, knapper Zugang – kann langsam sein.")
        case .medlinePlus:   return L("Verständliche Übersichten zu Krankheiten und Gesundheitsthemen der US-Nationalbibliothek (Englisch).")
        case .openFDA:       return L("Amerikanische Fachinformationen (Indikation, Dosierung, Kontraindikationen) zu einem Wirkstoff. Für deutsche Präparate gibt es keine freie Schnittstelle.")
        case .exa:           return L("KI-aufbereitete Websuche von Exa. Wird nur gefragt, wenn die anderen Quellen zu wenig liefern. Ohne Key: kostenlose Stufe.")
        case .brave:         return L("Unabhängiger Web-Index von Brave mit Zusatz-Textabsätzen. Standardmäßig aus; wird nur als Fallback gefragt, wenn aktiviert und ein Brave-API-Key hinterlegt ist.")
        }
    }
}

/// Reranker-Modus für das Absatz-Ranking.
nonisolated enum RerankerMode: String, Codable, CaseIterable, Sendable {
    /// Nur Stichwörter (BM25).
    case off
    /// Reranker nutzen, wenn einer gewählt und erreichbar ist – sonst nach Stichwörtern.
    case auto

    var label: String {
        switch self {
        case .off:  return L("Aus (nur Keyword-Relevanz)")
        case .auto: return L("An (bei Fehler Keyword-Relevanz)")
        }
    }
}

/// Wo der Reranker läuft.
nonisolated enum RerankerPlace: String, Codable, CaseIterable, Sendable {
    case mac, server
}

/// Alle Einstellungen der Websuche. Als ein Codable-Block in settings.json gespeichert –
/// neue Felder brauchen nur einen Default in `init(from:)`.
nonisolated struct ResearchSettings: Codable, Equatable, Sendable {
    var enabledSources: Set<ResearchSource> = [.searxng, .wikipedia, .pubmed, .arxiv, .stackExchange, .exa]
    /// Version der Standardwerte. Ab 2: PubMed an, Europe PMC aus. Ab 3: halb so viele Kandidaten für den Reranker.
    static let currentSourceDefaultsVersion = 3
    var sourceDefaultsVersion = ResearchSettings.currentSourceDefaultsVersion

    // Zuverlässigkeit
    /// Gesamtzeit für die Quellen einer Suche; wer bis dahin nicht antwortet, wird übersprungen.
    var sourceBudgetSeconds: Double = 30
    /// Pause einer Quelle nach Rate-Limit oder zwei Ausfällen hintereinander (Minuten).
    var sourcePauseMinutes: Double = 4
    /// Zeitlimit für SearXNG (wartet intern auf langsame Suchmaschinen).
    var searxngTimeout: Double = 70
    /// Früher Abschluss: Haben die Quellen zusammen so viele Treffer geliefert, wartet die Suche auf
    /// Nachzügler nur noch `earlyFinishGraceSeconds`. 0 = immer das volle Zeitbudget abwarten.
    var earlyFinishHits: Int = 12
    static let earlyFinishGraceSeconds: Double = 3

    // Treffer & Volltexte
    var resultsPerSource: Int = 6
    var fullTextPages: Int = 3
    var fetchTimeout: Double = 15
    var maxDownloadMB: Double = 10

    // Absätze
    var passageChars: Int = 600
    var maxPassages: Int = 8
    var maxPassagesPerSource: Int = 2
    /// Ungefähres Token-Budget der Belege, die an das Modell zurückgehen.
    var tokenBudget: Int = 2_500

    // Reranker
    var rerankerMode: RerankerMode = .auto
    var rerankerPlace: RerankerPlace = .mac
    /// Reranker auf diesem Mac; `nil` = keiner gewählt.
    var localReranker: LocalRerankerID?
    /// Reranker auf dem Server; leer = keiner gewählt.
    var rerankerModel: String = ""
    /// Server, über den gerankt wird (nil = derselbe wie beim Hauptmodell).
    var rerankerProfileID: UUID? = nil
    var rerankerTimeout: Double = 8
    /// So viele Absätze der Vorauswahl beurteilt der Reranker.
    var rerankerWindow: Int = 30

    // Quellen-Details
    var wikipediaLanguage: String = "de"
    var stackExchangeSites: [String] = ["stackoverflow"]
    /// Exa wird gefragt, wenn weniger als so viele Webquellen (SearXNG) Treffer liefern.
    var exaMinWebResults: Int = 3
    var exaResults: Int = 5

    // Domains
    var trustedDomains: [String] = ResearchSettings.defaultTrustedDomains
    var goodDomains: [String] = ResearchSettings.defaultGoodDomains
    var blockedDomains: [String] = ["pinterest.com", "facebook.com", "instagram.com", "tiktok.com", "quora.com"]

    var cacheMinutes: Int = 10
    /// Abbildungen aus der Recherche anbieten ([B#], die App zeigt sie im Chat).
    var imagesEnabled: Bool = true
    /// Kontakt (E-Mail) für die App-Kennung bei Fach-APIs (Wikipedia, Europe PMC, arXiv,
    /// Stack Exchange). Wikimedia empfiehlt das ausdrücklich; leer = anonyme Kennung.
    var apiContactEmail: String = ""

    /// User-Agent für API-Quellen.
    var apiUserAgent: String {
        let contact = apiContactEmail.trimmingCharacters(in: .whitespaces)
        return contact.isEmpty ? SourceHTTP.apiUserAgent : SourceHTTP.appIdentity(contact)
    }

    init() {}

    static let defaultTrustedDomains = [
        "awmf.org", "register.awmf.org", "leitlinien.de", "pubmed.ncbi.nlm.nih.gov", "ncbi.nlm.nih.gov",
        "europepmc.org", "cochrane.org", "cochranelibrary.com", "rki.de", "who.int", "gesund.bund.de",
        "aerzteblatt.de", "amboss.com", "msdmanuals.com",
    ]
    static let defaultGoodDomains = [
        "thieme-connect.de", "springer.com", "link.springer.com", "springermedizin.de", "flexikon.doccheck.com",
        "de.wikipedia.org", "en.wikipedia.org", "arxiv.org", "mathworld.wolfram.com", "math.stackexchange.com",
        "physics.stackexchange.com", "stackoverflow.com", "docs.python.org", "developer.mozilla.org", "britannica.com",
        "spektrum.de", "lecturio.de", "studyflix.de",
    ]

    enum DomainTier { case trusted, good, neutral, blocked }

    func tier(of domain: String) -> DomainTier {
        let d = domain.lowercased()
        func matches(_ list: [String]) -> Bool { list.contains { d == $0 || d.hasSuffix("." + $0) } }
        if matches(blockedDomains) { return .blocked }
        if matches(trustedDomains) { return .trusted }
        if matches(goodDomains) { return .good }
        return .neutral
    }

    func tierBonus(of domain: String) -> Double {
        switch tier(of: domain) {
        case .trusted: return 0.15
        case .good:    return 0.05
        default:       return 0
        }
    }

    // Codable mit Defaults für fehlende Felder
    private enum CodingKeys: String, CodingKey {
        case enabledSources, resultsPerSource, fullTextPages, fetchTimeout, maxDownloadMB
        case passageChars, maxPassages, maxPassagesPerSource, tokenBudget
        case rerankerMode, rerankerPlace, localReranker, rerankerModel, rerankerProfileID, rerankerTimeout, rerankerWindow
        case wikipediaLanguage, stackExchangeSites, exaMinWebResults, exaResults
        case trustedDomains, goodDomains, blockedDomains, cacheMinutes, apiContactEmail, imagesEnabled
        case sourceDefaultsVersion, sourceBudgetSeconds, sourcePauseMinutes, searxngTimeout, earlyFinishHits
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ResearchSettings()
        // Unbekannte (künftige/entfernte) Quellen beim Laden ignorieren statt den Block zu verwerfen.
        let rawSources = try c.decodeIfPresent([String].self, forKey: .enabledSources)
        enabledSources = rawSources.map { Set($0.compactMap(ResearchSource.init(rawValue:))) } ?? d.enabledSources
        resultsPerSource = try c.decodeIfPresent(Int.self, forKey: .resultsPerSource) ?? d.resultsPerSource
        fullTextPages = try c.decodeIfPresent(Int.self, forKey: .fullTextPages) ?? d.fullTextPages
        fetchTimeout = try c.decodeIfPresent(Double.self, forKey: .fetchTimeout) ?? d.fetchTimeout
        maxDownloadMB = try c.decodeIfPresent(Double.self, forKey: .maxDownloadMB) ?? d.maxDownloadMB
        passageChars = try c.decodeIfPresent(Int.self, forKey: .passageChars) ?? d.passageChars
        maxPassages = try c.decodeIfPresent(Int.self, forKey: .maxPassages) ?? d.maxPassages
        maxPassagesPerSource = try c.decodeIfPresent(Int.self, forKey: .maxPassagesPerSource) ?? d.maxPassagesPerSource
        tokenBudget = try c.decodeIfPresent(Int.self, forKey: .tokenBudget) ?? d.tokenBudget
        rerankerMode = try c.decodeIfPresent(RerankerMode.self, forKey: .rerankerMode) ?? d.rerankerMode
        rerankerModel = try c.decodeIfPresent(String.self, forKey: .rerankerModel) ?? d.rerankerModel
        // Ältere Fassungen kannten nur den Server.
        rerankerPlace = (try? c.decodeIfPresent(RerankerPlace.self, forKey: .rerankerPlace)) ?? (rerankerModel.isEmpty ? .mac : .server)
        localReranker = try? c.decodeIfPresent(LocalRerankerID.self, forKey: .localReranker)
        rerankerProfileID = try c.decodeIfPresent(UUID.self, forKey: .rerankerProfileID)
        rerankerTimeout = try c.decodeIfPresent(Double.self, forKey: .rerankerTimeout) ?? d.rerankerTimeout
        rerankerWindow = try c.decodeIfPresent(Int.self, forKey: .rerankerWindow) ?? d.rerankerWindow
        wikipediaLanguage = try c.decodeIfPresent(String.self, forKey: .wikipediaLanguage) ?? d.wikipediaLanguage
        stackExchangeSites = try c.decodeIfPresent([String].self, forKey: .stackExchangeSites) ?? d.stackExchangeSites
        exaMinWebResults = try c.decodeIfPresent(Int.self, forKey: .exaMinWebResults) ?? d.exaMinWebResults
        exaResults = try c.decodeIfPresent(Int.self, forKey: .exaResults) ?? d.exaResults
        trustedDomains = try c.decodeIfPresent([String].self, forKey: .trustedDomains) ?? d.trustedDomains
        goodDomains = try c.decodeIfPresent([String].self, forKey: .goodDomains) ?? d.goodDomains
        blockedDomains = try c.decodeIfPresent([String].self, forKey: .blockedDomains) ?? d.blockedDomains
        cacheMinutes = try c.decodeIfPresent(Int.self, forKey: .cacheMinutes) ?? d.cacheMinutes
        imagesEnabled = try c.decodeIfPresent(Bool.self, forKey: .imagesEnabled) ?? true
        apiContactEmail = try c.decodeIfPresent(String.self, forKey: .apiContactEmail) ?? ""
        sourceBudgetSeconds = (try? c.decodeIfPresent(Double.self, forKey: .sourceBudgetSeconds)) ?? d.sourceBudgetSeconds
        sourcePauseMinutes = (try? c.decodeIfPresent(Double.self, forKey: .sourcePauseMinutes)) ?? d.sourcePauseMinutes
        searxngTimeout = (try? c.decodeIfPresent(Double.self, forKey: .searxngTimeout)) ?? d.searxngTimeout
        earlyFinishHits = (try? c.decodeIfPresent(Int.self, forKey: .earlyFinishHits)) ?? d.earlyFinishHits
        // Einmalige Umstellung älterer Einstellungen: PubMed statt des gestörten Europe PMC.
        let version = (try? c.decodeIfPresent(Int.self, forKey: .sourceDefaultsVersion)) ?? 1
        if version < 2, rawSources != nil {
            enabledSources.remove(.europePMC)
            enabledSources.insert(.pubmed)
        }
        if version < 3, rerankerWindow == 60 { rerankerWindow = d.rerankerWindow }
        sourceDefaultsVersion = Self.currentSourceDefaultsVersion
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabledSources.map(\.rawValue).sorted(), forKey: .enabledSources)
        try c.encode(resultsPerSource, forKey: .resultsPerSource)
        try c.encode(fullTextPages, forKey: .fullTextPages)
        try c.encode(fetchTimeout, forKey: .fetchTimeout)
        try c.encode(maxDownloadMB, forKey: .maxDownloadMB)
        try c.encode(passageChars, forKey: .passageChars)
        try c.encode(maxPassages, forKey: .maxPassages)
        try c.encode(maxPassagesPerSource, forKey: .maxPassagesPerSource)
        try c.encode(tokenBudget, forKey: .tokenBudget)
        try c.encode(rerankerMode, forKey: .rerankerMode)
        try c.encode(rerankerPlace, forKey: .rerankerPlace)
        try c.encodeIfPresent(localReranker, forKey: .localReranker)
        try c.encode(rerankerModel, forKey: .rerankerModel)
        try c.encodeIfPresent(rerankerProfileID, forKey: .rerankerProfileID)
        try c.encode(rerankerTimeout, forKey: .rerankerTimeout)
        try c.encode(rerankerWindow, forKey: .rerankerWindow)
        try c.encode(wikipediaLanguage, forKey: .wikipediaLanguage)
        try c.encode(stackExchangeSites, forKey: .stackExchangeSites)
        try c.encode(exaMinWebResults, forKey: .exaMinWebResults)
        try c.encode(exaResults, forKey: .exaResults)
        try c.encode(trustedDomains, forKey: .trustedDomains)
        try c.encode(goodDomains, forKey: .goodDomains)
        try c.encode(blockedDomains, forKey: .blockedDomains)
        try c.encode(cacheMinutes, forKey: .cacheMinutes)
        try c.encode(imagesEnabled, forKey: .imagesEnabled)
        try c.encode(apiContactEmail, forKey: .apiContactEmail)
        try c.encode(sourceDefaultsVersion, forKey: .sourceDefaultsVersion)
        try c.encode(sourceBudgetSeconds, forKey: .sourceBudgetSeconds)
        try c.encode(sourcePauseMinutes, forKey: .sourcePauseMinutes)
        try c.encode(searxngTimeout, forKey: .searxngTimeout)
        try c.encode(earlyFinishHits, forKey: .earlyFinishHits)
    }
}
