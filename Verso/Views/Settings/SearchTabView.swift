import SwiftUI

// MARK: - SearchTabView
// Websuche: SearXNG, Quellen, Exa, Reranker, Belege, Domains.

struct SearchTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var usage = ResearchUsageStore.shared
    @State private var readsPages = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            searxngSection
            ResearchSettingsSections(viewModel: viewModel) { pagesSection }
            SettingsPointer(text: L("Rechner, Quiz, Dateien und Python stehen unter „Werkzeuge & MCP“."), button: L("Werkzeuge & MCP")) { viewModel.openSettings(tab: SettingsTab.toolsAndMCP.rawValue) }
        }
        .onAppear { readsPages = ToolRegistry.shared.tool(named: "browse_url")?.isEnabled ?? false }
        .onChange(of: viewModel.searchEnabled) { _, _ in readsPages = ToolRegistry.shared.tool(named: "browse_url")?.isEnabled ?? false }
        .onChange(of: viewModel.maxBrowseCharacters) { _, _ in
            viewModel.syncToolRegistry()
            viewModel.saveSettings()
        }
        .onChange(of: readsPages) { _, on in
            guard let tool = ToolRegistry.shared.tool(named: "browse_url"), tool.isEnabled != on else { return }
            tool.isEnabled = on
            viewModel.syncToolRegistry()
            viewModel.saveSettings()
        }
    }

    private var searxngSection: some View {
        settingsSection(icon: "magnifyingglass", title: L("Websuche"), tint: DS.Accent.cyan) {
            SearXNGCatalogView(viewModel: viewModel)
        }
    }

    /// Webseiten öffnen, die in der Frage stehen oder die Suche findet.
    private var pagesSection: some View {
        SettingsDisclosureSection(title: L("Webseiten lesen"), subtitle: readsPages ? L("An: Links aus Fragen und Treffer der Suche") : L("Aus")) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                SettingsRow(title: L("Das Modell darf Seiten öffnen"), subtitle: L("Links aus deiner Frage und Treffer der Suche. Geht auch ohne Websuche.")) {
                    HStack(spacing: DS.Space.s) {
                        UsageBadge(counts: usage.counts(tool: "browse_url"))
                        Spacer(minLength: 0)
                        Toggle("", isOn: $readsPages).toggleStyle(.switch).labelsHidden().accessibilityLabel(L("Webseiten lesen"))
                    }
                }
                SettingsHairline()
                SettingsRow(title: L("Seiten merken"), subtitle: L("So lange stehen gelesene Seiten für Folgefragen bereit, ohne neu zu laden.")) {
                    stepperBadge(L("\(Int(viewModel.documentCacheDuration / 60)) min"), value: Binding(get: { Int(viewModel.documentCacheDuration / 60) }, set: { viewModel.documentCacheDuration = Double($0 * 60) }), range: 1...60)
                }
                SettingsHairline()
                SettingsRow(title: L("Zeichen je Webseite"), subtitle: L("So viel Text einer Seite bekommt das Modell. Weniger lässt mehr Platz für den Chat.")) {
                    stepperBadge(Loc.number(viewModel.maxBrowseCharacters), value: $viewModel.maxBrowseCharacters, range: 1_000...100_000, step: 1_000)
                }
            }
        }
    }
}

// MARK: - Recherche-Einstellungen

private struct ResearchSettingsSections<Pages: View>: View {
    @ObservedObject var viewModel: ChatViewModel
    /// Steht als erster der aufklappbaren Bereiche.
    @ViewBuilder let pages: () -> Pages
    @ObservedObject private var usage = ResearchUsageStore.shared

    /// Letzte Nutzung bzw. letzter Fehler von Exa in einer Zeile.
    private var exaUsageSubtitle: String {
        guard let entry = usage.entry(.exa) else { return L("Noch keine Exa-Suche. Exa springt nur ein, wenn SearXNG zu wenig findet.") }
        let format = Date.RelativeFormatStyle(presentation: .named).locale(Loc.locale)
        if let error = entry.lastError, let at = entry.lastErrorAt, at >= (entry.lastUsedAt ?? at) {
            return L("Letzter Fehler \(at.formatted(format)): \(error)")
        }
        if let used = entry.lastUsedAt { return L("Zuletzt genutzt \(used.formatted(format)).") }
        return L("Exa springt nur ein, wenn SearXNG zu wenig findet.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            settingsSection(icon: "square.stack.3d.up.fill", title: L("Fachquellen & Wissensdatenbanken"), tint: DS.Accent.indigo) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(ResearchSource.allCases) { source in
                        SettingsRow(
                            title: source.label,
                            subtitle: source.help,
                            icon: source.systemImage,
                            tint: DS.Accent.indigo
                        ) {
                            HStack(spacing: DS.Space.s) {
                                UsageBadge(counts: usage.counts(source))
                                Spacer(minLength: 0)
                                Toggle("", isOn: Binding(
                                    get: { viewModel.research.enabledSources.contains(source) },
                                    set: { on in
                                        if on { viewModel.research.enabledSources.insert(source) }
                                        else { viewModel.research.enabledSources.remove(source) }
                                    }
                                ))
                                .toggleStyle(.switch)
                                .labelsHidden()
                            }
                        }
                        if source.id != ResearchSource.allCases.last?.id {
                            SettingsHairline()
                        }
                    }
                }
            }

            settingsSection(icon: "photo.on.rectangle.angled", title: L("Abbildungen aus der Recherche"), tint: DS.Accent.emerald) {
                SettingsRow(
                    title: L("Abbildungen anbieten"),
                    subtitle: L("Passende Bilder aus Wikipedia, Webseiten und Fachartikeln. Das Modell zeigt eins mit [B#], die App fügt es mit Quelle in die Antwort ein."),
                    icon: "photo",
                    tint: DS.Accent.emerald,
                    help: L("Nur echte Bilder mit Bildunterschrift oder aussagekräftigem Alt-Text, mindestens 200 × 150 Pixel, höchstens 8 MB, keine Logos oder Icons, keine lokalen Adressen. Ist der Reranker an, wählt er die passendsten aus.")
                ) {
                    Toggle("", isOn: $viewModel.research.imagesEnabled).toggleStyle(.switch).labelsHidden()
                }
            }

            settingsSection(icon: "arrow.up.arrow.down.circle.fill", title: L("Relevanz der Fundstellen (Reranker)"), tint: DS.Accent.emerald) {
                SettingsRow(title: L("Reranker: \(RerankerSettings.status(viewModel))"),
                            subtitle: L("Sortiert Unpassendes aus, bevor es ans Modell geht. Auswählen und laden kannst du ihn unter „Server & KI“.")) {
                    Button(L("Auswählen …")) { viewModel.openSettings(tab: SettingsTab.serverAndAI.rawValue) }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.emerald))
                }
            }

            pages()

            SettingsDisclosureSection(title: L("Fach-APIs"), subtitle: L("Kontaktadresse, Wikipedia-Sprache und Foren")) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    AdaptiveColumns(trailingWidth: 150) {
                        labeledField(L("Kontakt-E-Mail für Fach-APIs (empfohlen)")) {
                            TextField(L("name@beispiel.de"), text: $viewModel.research.apiContactEmail)
                                .modifier(SettingsFieldStyle())
                                .settingHelp(L("Wird nur Wikipedia, Europe PMC, arXiv und Stack Exchange als Teil der App-Kennung mitgeschickt. Wikimedia empfiehlt eine Kontaktangabe – das senkt das Risiko, als Bot gesperrt zu werden. Bleibt lokal in den Einstellungen dieses Macs und steht nie im Code."))
                        }

                        labeledField(L("Wikipedia-Sprache")) {
                            SoftDropdownMenu(label: viewModel.research.wikipediaLanguage == "en" ? L("Englisch") : L("Deutsch")) {
                                Button {
                                    viewModel.research.wikipediaLanguage = "de"
                                } label: {
                                    if viewModel.research.wikipediaLanguage == "de" {
                                        Label(L("Deutsch"), systemImage: "checkmark")
                                    } else {
                                        Text(L("Deutsch"))
                                    }
                                }
                                Button {
                                    viewModel.research.wikipediaLanguage = "en"
                                } label: {
                                    if viewModel.research.wikipediaLanguage == "en" {
                                        Label(L("Englisch"), systemImage: "checkmark")
                                    } else {
                                        Text(L("Englisch"))
                                    }
                                }
                            }
                        }
                    }

                    labeledField(L("Stack-Exchange-Seiten (durch Komma getrennt)")) {
                        TextField(L("stackoverflow, math, physics"), text: Binding(
                            get: { viewModel.research.stackExchangeSites.joined(separator: ", ") },
                            set: { viewModel.research.stackExchangeSites = Self.list($0) }))
                            .modifier(SettingsFieldStyle())
                    }
                }
            }

            SettingsDisclosureSection(title: L("Exa- und Brave-Fallback"), subtitle: L("Zugänge, Nutzung und ab wann Exa einspringt")) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    labeledField(L("Exa-API-Key (optional)")) {
                        SecureField(L("Leer = kostenlose Stufe"), text: $viewModel.exaAPIKey)
                            .modifier(SettingsFieldStyle())
                            .settingHelp(L("Ohne Key nutzt Verso die kostenlose, rate-limitierte Stufe des Exa-MCP. Der Key liegt im Schlüsselbund."))
                    }

                    labeledField(L("Brave-Search-API-Key (für Brave-Fallback erforderlich)")) {
                        SecureField(L("X-Subscription-Token (api.search.brave.com)"), text: $viewModel.braveAPIKey)
                            .modifier(SettingsFieldStyle())
                            .settingHelp(L("Wird nur genutzt, wenn oben in den Quellen „Brave Search“ eingeschaltet und hier ein gültiger API-Key hinterlegt ist. Der Key liegt im Schlüsselbund."))
                    }

                    SettingsRow(
                        title: L("Nutzung"),
                        subtitle: exaUsageSubtitle,
                        icon: "chart.bar",
                        tint: DS.Accent.amber,
                        help: L("Zählt die Exa-Suchen dieser App (heute, diesen Monat und insgesamt), mit oder ohne Key. Wie viel von der kostenlosen Stufe noch übrig ist, gibt Exa nicht heraus – mit Key zeigt das Exa-Dashboard den Verbrauch.")
                    ) {
                        UsageBadge(counts: usage.counts(.exa), tint: DS.Accent.amber)
                    }

                    SettingsHairline()
                    SettingsRow(
                        title: L("Fallback-Schwelle für Exa"),
                        subtitle: L("Exa wird befragt, wenn SearXNG weniger als \(viewModel.research.exaMinWebResults) Treffer liefert.")
                    ) {
                        stepperBadge("\(viewModel.research.exaMinWebResults)", value: $viewModel.research.exaMinWebResults, range: 1...10)
                    }
                }
            }

            SettingsDisclosureSection(title: L("Beleg-Budget für das Modell"), subtitle: L("Wie viele Textstellen und Abbildungen das Modell bekommt")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    stepper(L("Max. Absätze gesamt"), value: $viewModel.research.maxPassages, range: 2...20)
                    SettingsHairline()
                    stepper(L("Max. Absätze pro Quelle"), value: $viewModel.research.maxPassagesPerSource, range: 1...5)
                    SettingsHairline()
                    stepper(L("Token-Budget der Belege"), value: $viewModel.research.tokenBudget, range: 500...12_000, step: 250)
                    SettingsHairline()
                    stepper(L("Absatzlänge (Zeichen)"), value: $viewModel.research.passageChars, range: 250...1_500, step: 50)
                    SettingsHairline()
                    stepper(L("Volltexte laden (Seiten)"), value: $viewModel.research.fullTextPages, range: 0...8)
                    SettingsHairline()
                    stepper(L("Treffer pro Quelle"), value: $viewModel.research.resultsPerSource, range: 2...15)
                    if viewModel.research.imagesEnabled {
                        SettingsHairline()
                        SettingsRow(title: L("Abbildungen je Suche"), icon: "photo.stack", tint: DS.Accent.emerald) {
                            TuningStepper(viewModel, \.imagesPerSearch, "imagesPerSearch")
                        }
                        SettingsHairline()
                        SettingsRow(title: L("Abbildungen je Webseite"), icon: "doc.richtext", tint: DS.Accent.emerald) {
                            TuningStepper(viewModel, \.imagesPerPage, "imagesPerPage")
                        }
                    }
                }
                .settingHelp(L("Die Suche schickt nur die relevantesten Absätze mit Quellennummer [W#] an das Modell. Kleinere Werte sparen Kontext, größere geben mehr Material."))
            }

            SettingsDisclosureSection(title: L("Domain-Gewichtung & Filter"), subtitle: L("Seiten bevorzugen oder ausschließen")) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    domainField(L("Vertrauenswürdig (stärkerer Bonus)"), \.trustedDomains)
                    domainField(L("Gute Quellen (leichter Bonus)"), \.goodDomains)
                    domainField(L("Blockierte Domains"), \.blockedDomains)
                }
                .settingHelp(L("Domains mit Komma trennen. Unterseiten zählen mit (z. B. „wikipedia.org“)."))
            }

            SettingsDisclosureSection(
                title: L("Erweitert (Recherche & Ranking)"),
                subtitle: L("Download-Timeouts, Dateigrößen, Reranker-Fenster und Cache-Dauer"),
                icon: "slider.horizontal.3",
                tint: DS.Accent.cyan
            ) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Zeitbudget für die Quellen"),
                        subtitle: L("Wer bis dahin nicht antwortet, wird bei dieser Suche übersprungen."),
                        icon: "hourglass",
                        tint: DS.Accent.cyan,
                        help: L("Alle Quellen laufen gleichzeitig; die Suche wartet höchstens so lange auf sie (10–120 s, Standard 30 s).")
                    ) {
                        stepperBadge("\(Int(viewModel.research.sourceBudgetSeconds)) s", value: Binding(
                            get: { Int(viewModel.research.sourceBudgetSeconds) },
                            set: { viewModel.research.sourceBudgetSeconds = Double($0) }
                        ), range: 10...120, step: 5)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Früher Abschluss ab … Treffern"),
                        subtitle: L("Haben die Quellen zusammen so viele Treffer, wartet die Suche auf langsame Quellen nur noch 3 s."),
                        icon: "flag.checkered",
                        tint: DS.Accent.cyan,
                        help: L("Nachzügler werden dann nicht abgewartet; das zählt nicht als Ausfall. 0 = immer das volle Zeitbudget abwarten (Standard 12).")
                    ) {
                        stepperBadge(viewModel.research.earlyFinishHits == 0 ? L("aus") : "\(viewModel.research.earlyFinishHits)",
                                     value: $viewModel.research.earlyFinishHits, range: 0...60, step: 2)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Pause nach Anfragegrenze oder Ausfall"),
                        subtitle: L("So lange wird eine Quelle nicht gefragt – nach einem Rate-Limit sofort, nach zwei Ausfällen hintereinander."),
                        icon: "pause.circle",
                        tint: DS.Accent.cyan,
                        help: L("Eine einzelne Störung überspringt die Quelle nur bei dieser Suche. Leere Ergebnisse zählen nicht als Fehler (1–30 min, Standard 4 min).")
                    ) {
                        stepperBadge(L("\(Int(viewModel.research.sourcePauseMinutes)) min"), value: Binding(
                            get: { Int(viewModel.research.sourcePauseMinutes) },
                            set: { viewModel.research.sourcePauseMinutes = Double($0) }
                        ), range: 1...30, step: 1)
                    }

                    PausedSourcesList()

                    SettingsHairline()

                    SettingsRow(
                        title: L("SearXNG-Timeout"),
                        subtitle: L("Maximalzeit, die SearXNG für eine Suche bekommt."),
                        icon: "timer",
                        tint: DS.Accent.cyan,
                        help: L("SearXNG wartet intern auf langsame Suchmaschinen. Das Zeitbudget für die Quellen gilt zusätzlich (10–120 s, Standard 70 s).")
                    ) {
                        stepperBadge("\(Int(viewModel.research.searxngTimeout)) s", value: Binding(
                            get: { Int(viewModel.research.searxngTimeout) },
                            set: { viewModel.research.searxngTimeout = Double($0) }
                        ), range: 10...120, step: 5)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Webseiten-Download-Timeout"),
                        subtitle: L("Maximalzeit für das Laden einer Webseite oder eines Online-PDFs."),
                        icon: "timer",
                        tint: DS.Accent.cyan,
                        help: L("Höhere Werte helfen bei langsamen Servern oder unzuverlässiger Internetverbindung (5–60 s, Standard 15 s).")
                    ) {
                        stepperBadge("\(Int(viewModel.research.fetchTimeout)) s", value: Binding(
                            get: { Int(viewModel.research.fetchTimeout) },
                            set: { viewModel.research.fetchTimeout = Double($0) }
                        ), range: 5...60, step: 5)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Max. Download-Größe"),
                        subtitle: L("Maximale Dateigröße für Webseiten und PDFs bei der Recherche."),
                        icon: "arrow.down.doc",
                        tint: DS.Accent.cyan,
                        help: L("Schützt vor übermäßig großen Downloads bei der Websuche (1–50 MB, Standard 10 MB).")
                    ) {
                        stepperBadge(L("\(Int(viewModel.research.maxDownloadMB)) MB"), value: Binding(
                            get: { Int(viewModel.research.maxDownloadMB) },
                            set: { viewModel.research.maxDownloadMB = Double($0) }
                        ), range: 1...50, step: 5)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Reranker-Kandidatenfenster"),
                        subtitle: L("So viele Textstellen der Vorauswahl beurteilt der Reranker."),
                        icon: "list.number",
                        tint: DS.Accent.emerald,
                        help: L("Mehr Textstellen dauern länger und bringen selten bessere Belege (10–200, Standard 30).")
                    ) {
                        stepperBadge("\(viewModel.research.rerankerWindow)", value: $viewModel.research.rerankerWindow, range: 10...200, step: 10)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Reranker-Timeout"),
                        subtitle: L("Danach sortiert Verso nach Stichwörtern."),
                        icon: "hourglass",
                        tint: DS.Accent.emerald,
                        help: L("Längste Wartezeit auf den Reranker je Suche (2–30 s, Standard 8 s).")
                    ) {
                        stepperBadge("\(Int(viewModel.research.rerankerTimeout)) s", value: Binding(
                            get: { Int(viewModel.research.rerankerTimeout) },
                            set: { viewModel.research.rerankerTimeout = Double($0) }
                        ), range: 2...30, step: 1)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Suchergebnisse merken"),
                        subtitle: L("Dieselbe Suche fragt in dieser Zeit nicht noch einmal nach."),
                        icon: "clock.arrow.circlepath",
                        tint: DS.Accent.cyan,
                        help: L("Wiederholte Suchen nach denselben Themen nutzen den Cache (1–60 min, Standard 10 min).")
                    ) {
                        stepperBadge(L("\(viewModel.research.cacheMinutes) min"), value: $viewModel.research.cacheMinutes, range: 1...60, step: 5)
                    }
                }
            }
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int = 1) -> some View {
        SettingsRow(title: title) {
            HStack(spacing: DS.Space.s) {
                Text(Loc.number(value.wrappedValue))
                    .uiFont(.caption, weight: .semibold, design: .monospaced)
                    .foregroundStyle(DS.Ink.text(DS.Accent.indigo))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Surface.control))
                Stepper("", value: value, in: range, step: step)
                    .labelsHidden()
            }
        }
    }

    private func domainField(_ title: String, _ keyPath: WritableKeyPath<ResearchSettings, [String]>) -> some View {
        labeledField(title) {
            TextField(L("domain.de, …"), text: Binding(
                get: { viewModel.research[keyPath: keyPath].joined(separator: ", ") },
                set: { viewModel.research[keyPath: keyPath] = Self.list($0) }), axis: .vertical)
                .modifier(SettingsFieldStyle())
                .lineLimit(1...4)
        }
    }

    static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }
}

/// Nutzung einer Quelle oder eines Werkzeugs: heute, Monat, gesamt. Immer sichtbar, auch mit 0.
/// Große Zahlen werden gekürzt („1,2k“), damit die Zeile nie umbricht.
struct UsageBadge: View {
    let counts: UsageCounts
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 6) {
            part(L("heute"), counts.today)
            Text("·").foregroundStyle(.tertiary)
            part(L("Monat"), counts.month)
            Text("·").foregroundStyle(.tertiary)
            part(L("gesamt"), counts.total)
        }
        .uiFont(size: 11, weight: .medium, design: .rounded).monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.10)))
        .help(L("Von Verso genutzt: heute \(counts.today), diesen Monat \(counts.month), insgesamt \(counts.total)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Heute \(counts.today), diesen Monat \(counts.month), insgesamt \(counts.total)"))
    }

    private func part(_ label: String, _ value: Int) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            Text(Self.compact(value)).fontWeight(.semibold).foregroundStyle(tint == .secondary ? Color.primary : tint)
        }
    }

    /// 999 → „999“, 1.234 → „1,2k“, 12.345 → „12k“, 1.234.567 → „1,2M“.
    static func compact(_ value: Int) -> String {
        func format(_ v: Double, _ suffix: String) -> String {
            (v < 10 ? v.formatted(.number.precision(.fractionLength(0...1)).rounded(rule: .down).locale(Loc.locale)) : String(Int(v))) + suffix
        }
        switch value {
        case ..<1_000: return "\(value)"
        case ..<1_000_000: return format(Double(value) / 1_000, "k")
        default: return format(Double(value) / 1_000_000, "M")
        }
    }
}

/// Gerade pausierte Recherche-Quellen mit „Pause aufheben“.
private struct PausedSourcesList: View {
    @State private var pauses: [(source: ResearchSource, pause: SourceHealth.Pause)] = []

    var body: some View {
        Group {
            if !pauses.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(L("Gerade pausiert"))
                        .uiFont(.caption, weight: .semibold)
                        .foregroundStyle(.secondary)
                    ForEach(pauses, id: \.source) { item in
                        HStack(spacing: DS.Space.s) {
                            Image(systemName: item.pause.reason == .rateLimit ? "gauge.with.dots.needle.100percent" : "wifi.exclamationmark")
                                .foregroundStyle(DS.Accent.amber)
                            Text(item.source.shortName).uiFont(size: 12.5, weight: .medium)
                            Text(item.pause.reason == .rateLimit ? L("Anfragegrenze") : L("nicht erreichbar"))
                                .uiFont(.caption).foregroundStyle(.secondary)
                            Text(L("bis \(item.pause.until.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Loc.locale)))"))
                                .uiFont(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button(L("Pause aufheben")) {
                                Task {
                                    await SourceHealth.shared.resume(item.source)
                                    await reload()
                                }
                            }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.cyan))
                        }
                    }
                }
                .padding(.top, DS.Space.xs)
            }
        }
        .task { await reload() }
    }

    private func reload() async {
        let all = await SourceHealth.shared.allPauses()
        pauses = all.map { (source: $0.key, pause: $0.value) }.sorted { $0.source.rawValue < $1.source.rawValue }
    }
}
