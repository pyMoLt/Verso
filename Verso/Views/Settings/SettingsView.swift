import SwiftUI
import AppKit

// MARK: - SettingsView

/// Einstellungsfenster mit eigener, leichter Navigation statt einer verschachtelten AppKit-List.
/// Damit bleiben Auswahl, Scrollen und der Layout-Host vollständig in SwiftUI und die einzelne
/// Content-ScrollView ist die einzige scrollbare Ebene der Tab-Inhalte.
struct SettingsView: View {
    @ObservedObject var viewModel: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: SettingsTab
    @State private var isHelpModeActive = false
    @State private var searchText = ""
    /// Sprungziel der Suche (Titel und Abschnitt in der aktuellen Sprache).
    @State private var highlight: String? = nil
    @State private var highlightSection: String? = nil
    @AppStorage("hasSeenHelpIntro") private var hasSeenHelpIntro = false

    /// Zurück zum vorherigen Ziel im Hauptfenster.
    var onClose: (() -> Void)? = nil
    /// Reiter, den die Route verlangt (z. B. aus einem Verbindungs-Hinweis); wechselt auch,
    /// wenn die Einstellungen schon offen sind.
    let requestedTab: String?
    /// Schmales Fenster: Navigation nur als Symbolspalte.
    @State private var width: CGFloat = 1000
    /// Schmal heißt: neben der Navigation bliebe zu wenig Platz (hängt auch an der Schriftgröße).
    private var isCompact: Bool { width < 760 * max(1, viewModel.chatFontSize) }
    /// Niedriges Fenster (Standardgröße 800×600): Zeilen enger, damit alle Bereiche ohne Scrollen zu sehen sind.
    @State private var isLow = false
    @State private var scrollPosition = ScrollPosition()
    @State private var restored = false

    init(viewModel: ChatViewModel, initialTab: String? = nil, onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.viewModel = viewModel
        self.requestedTab = initialTab
        self._selectedTab = State(initialValue: SettingsTab(rawValue: initialTab ?? "") ?? .endpoints)
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                navigation
                content
            }
            helpIntro
        }
        .background {
            ColorFieldBackground(accent: viewModel.appearance.accent, background: viewModel.appearance.background)
        }
        .appAppearance(viewModel.appearance, language: viewModel.appLanguage, scale: viewModel.chatFontSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.height < 860 } action: { isLow = $0 }
        // Der offene Bereich steht in der Route: Sprach- und Farbwechsel bauen das Fenster neu auf.
        .onChange(of: selectedTab) { _, tab in
            viewModel.settingsScroll = nil
            viewModel.openSettings(tab: tab.rawValue)
        }
        .onChange(of: requestedTab) { _, tab in
            if let tab, let target = SettingsTab(rawValue: tab) { selectedTab = target }
        }
        .onReceive(NotificationCenter.default.publisher(for: .debugSwitchSettingsTab)) { note in
            if let rawTab = note.userInfo?["tab"] as? String,
               let tab = SettingsTab(rawValue: rawTab) {
                selectedTab = tab
            }
        }
        .onDisappear { viewModel.saveSettings() }
        .environment(\.isHelpModeActive, isHelpModeActive)
    }

    // MARK: Seitenleiste

    private var navigation: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            BackBar(title: viewModel.backTitle, compact: isCompact) { finish() }

            if !isCompact { searchField }

            if !isCompact, searchText.trimmingCharacters(in: .whitespaces).count >= 2 {
                searchResults
            } else {
                groupNavigation
            }
            Spacer(minLength: 0)
            if !isCompact, !isLow {
                Text(AppVersion.display)
                    .uiFont(.caption2)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .padding(.horizontal, DS.Space.s)
            }
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.bottom, DS.Space.m)
        .frame(width: isCompact ? 56 : 236 * max(1, viewModel.chatFontSize), alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        // Karte unter der Ampel, bis unten, rundum gleicher Rand.
        .floatingSidebarCard()
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: Suche

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").uiFont(size: 12).foregroundStyle(.secondary)
            TextField(L("Einstellungen durchsuchen"), text: $searchText)
                .textFieldStyle(.plain)
                .uiFont(size: 13, design: .rounded)
            if !searchText.isEmpty {
                Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Suche leeren"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DS.Surface.control))
        .padding(.bottom, DS.Space.xs)
    }

    /// Treffer in der aktuellen Sprache (Titel und Untertitel; deutsche Begriffe finden immer).
    private var matches: [SettingsSearchIndex.Entry] {
        let words = searchText.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return SettingsSearchIndex.entries.filter { entry in
            let text = (L(dynamic: entry.title) + " " + L(dynamic: entry.subtitle) + " " + entry.title).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    private var searchResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                let found = matches
                if found.isEmpty {
                    Text(L("Keine Treffer")).uiFont(.caption).foregroundStyle(.secondary).padding(DS.Space.s)
                }
                ForEach(found, id: \.self) { entry in
                    Button {
                        jump(to: entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L(dynamic: entry.title))
                                .uiFont(size: 13, weight: .medium, design: .rounded)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(SettingsTab.from(index: entry.tab).map { tab in
                                tab.group.title + (tab.group.allSections.count > 1 ? " › " + tab.title : "")
                            } ?? "")
                                .uiFont(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DS.Space.s)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func jump(to entry: SettingsSearchIndex.Entry) {
        guard let tab = SettingsTab.from(index: entry.tab) else { return }
        withAnimation(.snappy(duration: 0.2)) { selectedTab = tab }
        highlightSection = entry.section.map { L(dynamic: $0) }
        highlight = L(dynamic: entry.title)
        searchText = ""
    }

    /// Alle Bereiche stehen dauerhaft da, nach Gruppen geordnet, auch bei ausgeschalteten Funktionen.
    private var groupNavigation: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: isCompact ? DS.Space.s : DS.Space.m) {
                ForEach(SettingsGroup.allCases) { group in
                    VStack(alignment: .leading, spacing: 1) {
                        if isCompact {
                            if group != SettingsGroup.allCases.first { SettingsHairline() }
                        } else {
                            Text(group.title)
                                .uiFont(size: 11.5, weight: .semibold, design: .rounded)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, DS.Space.s)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(group.allSections) { tab in navigationRow(tab) }
                    }
                }
            }
            .padding(.vertical, 2)
            .padding(.bottom, DS.Space.m)
        }
        // Niedriges Fenster: lieber scrollen als quetschen; der Verlauf unten zeigt, dass es weitergeht.
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }

    private func navigationRow(_ tab: SettingsTab) -> some View {
        let isSelected = selectedTab == tab
        let isOff = tab.feature.map { !FeatureSwitches.isOn($0, viewModel) } ?? false
        return Button {
            withAnimation(.snappy(duration: 0.2)) { selectedTab = tab }
        } label: {
            HStack(spacing: DS.Space.s + 2) {
                Image(systemName: tab.icon)
                    .uiFont(size: 13, weight: .medium)
                    .foregroundStyle(isSelected ? DS.Ink.accent : .secondary)
                    .frame(width: 20)
                if !isCompact {
                    Text(tab.title)
                        .uiFont(size: 13.5, weight: isSelected ? .semibold : .regular, design: .rounded)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isOff {
                        Text(L("aus")).uiFont(size: 10.5, weight: .medium, design: .rounded).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? DS.Accent.brand.opacity(0.14) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isCompact ? tab.title : "")
        .accessibilityLabel(isOff ? L("\(tab.title), ausgeschaltet") : tab.title)
        .accessibilityIdentifier("settings-tab-\(tab.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Inhalt mit großem Kopf

    private var content: some View {
        VStack(spacing: 0) {
            if pinsPreview {
                VStack(alignment: .leading, spacing: DS.Space.l) { pageHeader; lookPreview }
                    .frame(maxWidth: DS.Layout.contentMaxWidth, alignment: .leading)
                    .padding(.horizontal, isCompact ? DS.Space.l : DS.Space.xxl)
                    .padding(.top, 34)
                    .padding(.bottom, DS.Space.m)
            }
            scrollingContent
        }
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
    }

    /// In „Darstellung“ bleibt die Vorschau über den Reglern stehen, wenn das Fenster hoch genug ist.
    private var pinsPreview: Bool { selectedTab == .appearance && !isLow }

    private var lookPreview: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            AppLookPreview(appearance: viewModel.appearance, fontScale: viewModel.chatFontSize,
                           followsTopic: viewModel.colorFieldFollowsTopic)
            AppPlacementPreview(viewModel: viewModel)
        }
    }

    private var scrollingContent: some View {
        ScrollViewReader { proxy in
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                if !pinsPreview { pageHeader }
                if selectedTab == .appearance, !pinsPreview { lookPreview }
                if let feature = selectedTab.feature { FeatureSwitchCard(viewModel: viewModel, feature: feature) }
                selectedTabContent
                    .environment(\.settingsHighlight, highlight)
                    .environment(\.settingsHighlightSection, highlightSection)
            }
            .frame(maxWidth: DS.Layout.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, isCompact ? DS.Space.l : DS.Space.xxl)
            .padding(.top, pinsPreview ? DS.Space.s : 34)
            .padding(.bottom, DS.Space.xxl)
            .frame(maxWidth: .infinity)
            .background(DiscreetScrollers())
        }
        .scrollContentBackground(.hidden)
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGPoint.self) { CGPoint(x: $0.contentInsets.top, y: $0.contentOffset.y) } action: { _, point in
            // Beim Auf- und Abbau meldet die Fläche einmal genau 0 (ganz oben ist wegen des Titelbereichs negativ).
            if restored, point.y != 0 { viewModel.settingsScroll = (selectedTab.rawValue, point.y + point.x) }
        }
        .task {
            // Beim Neuaufbau dorthin zurück, wo man war.
            if let saved = viewModel.settingsScroll, saved.tab == selectedTab.rawValue, saved.y > 0 {
                // Erst wenn der Inhalt seine Höhe hat, sonst bleibt es bei 0.
                try? await Task.sleep(for: .milliseconds(60))
                scrollPosition.scrollTo(y: saved.y)
                try? await Task.sleep(for: .milliseconds(60))
            }
            restored = true
        }
        // Jeder Bereich beginnt oben – sonst bleibt die Scrollposition des vorigen stehen.
        .id(selectedTab)
        .onChange(of: highlight) { _, target in
            guard let target else { return }
            // Erst nach dem Tab-Wechsel bzw. Aufklappen scrollen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("setting-" + target, anchor: .center) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                if highlight == target { highlight = nil; highlightSection = nil }
            }
        }
        }
    }

    private var pageHeader: some View {
        HStack(alignment: .center, spacing: DS.Space.l) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(DS.Accent.brandGradient)
                .frame(width: 58, height: 58)
                .overlay(
                    Image(systemName: selectedTab.icon)
                        .uiFont(size: 25, weight: .semibold)
                        .foregroundStyle(.white)
                )
                .shadow(color: DS.Accent.brand.opacity(0.28), radius: 10, y: 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(selectedTab.title)
                    .uiFont(size: 28, weight: .bold, design: .rounded)
                Text(selectedTab.navigationSubtitle)
                    .uiFont(size: 13.5)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: DS.Space.m)

            Button {
                withAnimation(.easeInOut(duration: 0.18)) { isHelpModeActive.toggle() }
            } label: {
                Image(systemName: isHelpModeActive ? "info.circle.fill" : "info.circle")
                    .uiFont(size: 15, weight: .medium)
                    .foregroundStyle(isHelpModeActive ? DS.Ink.accent : .secondary)
                    .frame(width: 32, height: 32)
                    .glassSurface(Circle())
            }
            .buttonStyle(.plain)
            .help(L("Info-Modus: Erklärungen zu jeder Einstellung beim Überfahren"))
            .accessibilityLabel(isHelpModeActive ? L("Info-Modus ausschalten") : L("Info-Modus einschalten"))
        }
        .padding(.bottom, DS.Space.xs)
    }

    @ViewBuilder
    private var selectedTabContent: some View {
        switch selectedTab {
        case .endpoints: EndpointsTabView(viewModel: viewModel)
        case .model: ModelTabView(viewModel: viewModel)
        case .models: ModelsTabView(viewModel: viewModel)
        case .learning: LearningModeTabView(viewModel: viewModel)
        case .search: SearchTabView(viewModel: viewModel)
        case .hotkeys: HotkeysTabView(viewModel: viewModel)
        case .tools: ToolsTabView(viewModel: viewModel)
        case .advanced: AdvancedTabView(viewModel: viewModel) { tab in
            withAnimation(.snappy(duration: 0.2)) { selectedTab = tab }
        }
        case .data: DataSettingsView(viewModel: viewModel)
        case .appearance: AppearanceTabView(viewModel: viewModel)
        case .features: FeaturesTabView(viewModel: viewModel) { tab in
            withAnimation(.snappy(duration: 0.2)) { selectedTab = tab }
        }
        case .mcp: MCPServersView(viewModel: viewModel)
        case .readAloud: ReadAloudSettingsView(viewModel: viewModel)
        case .transcription: TranscriptionSettingsView(viewModel: viewModel)
        case .overlay: OverlaySettingsView(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var helpIntro: some View {
        if isHelpModeActive && !hasSeenHelpIntro {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .allowsHitTesting(true)

            VStack(spacing: DS.Space.l) {
                Image(systemName: "questionmark.circle.fill")
                    .uiFont(size: 38)
                    .foregroundStyle(DS.Accent.brandGradient)
                Text(L("Hilfe-Modus aktiviert"))
                    .uiFont(.title3, weight: .semibold, design: .rounded)
                Text(L("Bewege den Mauszeiger über eine Einstellung, um ihre Erklärung zu sehen. Bedienelemente mit Erklärung sind in diesem Modus gesperrt, damit du nichts versehentlich änderst."))
                    .multilineTextAlignment(.center)
                    .uiFont(.callout)
                    .foregroundStyle(.secondary)
                Button(L("Verstanden")) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        hasSeenHelpIntro = true
                    }
                }
                .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.indigo, prominent: true))
            }
            .padding(DS.Space.xxl)
            .frame(width: 410)
            .background(AppCard { EmptyView() })
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func finish() {
        viewModel.saveSettings()
        if let onClose { onClose() } else { dismiss() }
    }
}

/// Gruppen der Einstellungen: Überschriften in der Seitenleiste.
enum SettingsGroup: String, CaseIterable, Identifiable {
    case general, models, speech, learning, features, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L("Allgemein")
        case .models: L("Modelle")
        case .speech: L("Sprache & Audio")
        case .learning: L("Lernen")
        case .features: L("Funktionen & Werkzeuge")
        case .advanced: L("System")
        }
    }

    var allSections: [SettingsTab] {
        switch self {
        case .general: [.appearance, .hotkeys]
        case .models: [.endpoints, .model, .models]
        case .speech: [.readAloud, .transcription]
        case .learning: [.learning]
        case .features: [.features, .overlay, .search, .tools, .mcp]
        case .advanced: [.advanced, .data]
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case endpoints = "Endpoints"
    case model = "Model"
    case models = "Models"
    case learning = "Learning"
    case search = "Search"
    case hotkeys = "Hotkeys"
    case tools = "Tools"
    case advanced = "Advanced"
    case appearance = "Appearance"
    case features = "Features"
    case mcp = "MCP"
    case readAloud = "ReadAloud"
    case transcription = "Transcription"
    case data = "Data"
    case overlay = "Overlay"

    /// Funktion mit Haupt-Schalter oben auf der Seite.
    var feature: Feature? {
        switch self {
        case .search: .research
        case .mcp: .mcp
        case .readAloud: .readAloud
        case .transcription: .transcription
        case .overlay: .overlay
        default: nil
        }
    }

    var id: String { rawValue }

    var group: SettingsGroup {
        SettingsGroup.allCases.first { $0.allSections.contains(self) } ?? .general
    }

    /// Reiter aus dem Suchindex („endpoints“, „model“ …).
    static func from(index name: String) -> SettingsTab? {
        allCases.first { $0.rawValue.lowercased() == name.lowercased() }
    }

    var title: String {
        switch self {
        case .endpoints: L("Endpunkte")
        case .model: L("Modell & KI")
        case .models: L("Pro Modell")
        case .learning: L("Lernmodus")
        case .search: L("Recherche")
        case .hotkeys: L("Kurzbefehle")
        case .tools: L("Werkzeuge & Python")
        case .advanced: L("Erweitert")
        case .appearance: L("Darstellung")
        case .features: L("Ein- und ausschalten")
        case .mcp: L("MCP-Server")
        case .readAloud: L("Vorlesen")
        case .transcription: L("Transkription")
        case .overlay: L("Overlay")
        case .data: L("Daten & Speicher")
        }
    }

    var icon: String {
        switch self {
        case .endpoints: "network"
        case .model: "cpu"
        case .models: "cube"
        case .learning: "brain"
        case .search: "magnifyingglass"
        case .hotkeys: "keyboard"
        case .tools: "wrench.and.screwdriver"
        case .advanced: "gearshape.2"
        case .appearance: "paintpalette"
        case .features: "square.grid.2x2"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .readAloud: "speaker.wave.2"
        case .transcription: "waveform"
        case .overlay: "viewfinder"
        case .data: "internaldrive"
        }
    }

    var tint: Color {
        switch self {
        case .endpoints: DS.Accent.blue
        case .model: DS.Accent.indigo
        case .models: DS.Accent.indigo
        case .learning: DS.Accent.amber
        case .search: DS.Accent.cyan
        case .hotkeys: DS.Accent.rose
        case .tools: DS.Accent.emerald
        case .advanced: DS.Accent.indigo
        case .appearance: DS.Accent.cyan
        case .features: DS.Accent.emerald
        case .mcp: DS.Accent.indigo
        case .readAloud: DS.Accent.indigo
        case .transcription: DS.Accent.cyan
        case .overlay: DS.Accent.brand
        case .data: DS.Accent.blue
        }
    }

    var navigationSubtitle: String {
        switch self {
        case .endpoints: L("Server-Verbindungen, Profile und direkte Modellwahl")
        case .model: L("Modell-Parameter, Kontextfenster und Hintergrund-Jobs")
        case .models: L("Einstellungen pro Modell: Denken, Denkstärke, Sampling und Sonderschalter")
        case .learning: L("Didaktik, Lernstil und Antwortverhalten")
        case .search: L("Alles, was ins Netz geht: Suche, Webseiten und Fachquellen")
        case .hotkeys: L("Globale Tastenkürzel für schnellen Zugriff")
        case .tools: L("Alles, was auf dem Mac läuft: Rechner, Quiz, Dateien und Python")
        case .advanced: L("Berechtigungen, Hintergrundaufgaben, Kontext und alle Feinregler")
        case .appearance: L("Hell oder dunkel, Akzentfarbe, Glas, Farbfeld und Bewegung")
        case .features: L("Was Verso kann – ein- und ausschalten")
        case .mcp: L("Eigene Werkzeuge über MCP anschließen")
        case .readAloud: L("Antworten auf dem Gerät vorlesen")
        case .transcription: L("Diktat und Audiodateien auf dem Gerät")
        case .overlay: L("Vorlesen, markieren und fragen über jedem Dokument")
        case .data: L("Speicherorte, Arbeitsordner und Zurücksetzen")
        }
    }
}


/// Versionsanzeige aus dem App-Bundle (MARKETING_VERSION + Build).
enum AppVersion {
    static var display: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return L("Verso \(version) (\(build))")
    }
}
