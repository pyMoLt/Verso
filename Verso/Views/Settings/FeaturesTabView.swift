import SwiftUI

// MARK: - Funktionen
//
// Wenige Schalter für das, was Verso kann. Aus heißt: Werkzeug und Knöpfe im Chat
// verschwinden, die Einstellungsseite bleibt. Die Details liegen in den Bereichen Recherche, Werkzeuge und MCP-Server.

enum Feature: String, CaseIterable, Identifiable {
    case research, python, tools, mcp, readAloud, transcription, overlay
    var id: String { rawValue }

    var title: String {
        switch self {
        case .research: L("Web-Recherche")
        case .python: L("Dateien & Python")
        case .tools: L("Werkzeuge")
        case .mcp: L("MCP-Server und CLI")
        case .readAloud: L("Vorlesen")
        case .transcription: L("Transkription")
        case .overlay: L("Overlay")
        }
    }

    var summary: String {
        switch self {
        case .research: L("Suche im Netz und Webseiten lesen, für belegte Antworten")
        case .python: L("Diagramme, Datenauswertung und Dateien im Arbeitsordner")
        case .tools: L("Rechner, frühere Screenshots ansehen, Quiz-Karten")
        case .mcp: L("Eigene Werkzeuge anschließen")
        case .readAloud: L("Antworten und Karten auf dem Gerät vorlesen")
        case .transcription: L("Diktat und Audiodateien auf dem Gerät")
        case .overlay: L("Verso über jedem Dokument: vorlesen lassen, markieren, fragen")
        }
    }

    /// Was der Schalter im Chat bewirkt.
    var effect: String {
        switch self {
        case .research: L("Schaltet Websuche und „Webseiten lesen“ zusammen. Einzeln geht es weiter unten.")
        case .python: L("Das Modell darf Dateien schreiben und in der Sandbox ausführen.")
        case .tools: L("Rechner, Quiz-Karten und Rückfragen im Chat.")
        case .mcp: L("Eigene Werkzeug-Server im Chat. Nur im agentischen Modus.")
        case .readAloud: L("Lautsprecher unter jeder Antwort und beim Lernen. Ein Modell lädt erst, wenn du es benutzt.")
        case .transcription: L("Mikrofon in der Eingabe und Audiodateien als Anhang. Ein Modell lädt erst, wenn du es benutzt.")
        case .overlay: L("Rahmen um PDF, Webseite oder Scan, mit kleinem Fenster zum Hören und Fragen. Fragen landen in normalen Chats.")
        }
    }

    var icon: String {
        switch self {
        case .research: "globe"
        case .python: "terminal"
        case .tools: "wrench.and.screwdriver"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .readAloud: "speaker.wave.2"
        case .transcription: "waveform"
        case .overlay: "viewfinder"
        }
    }
}

enum FeatureSwitches {
    /// Eingebaute Werkzeuge je Schalter (Web-Recherche läuft über `searchEnabled`).
    static func toolNames(_ feature: Feature) -> [String] {
        switch feature {
        case .research: ["web_search", "browse_url"]
        case .python: ToolRegistry.fileTools
        case .tools: ["calculate", "recall_screenshot", "quiz_card", "ask_user"]
        case .mcp, .readAloud, .transcription, .overlay: []
        }
    }

    static func isOn(_ feature: Feature, _ viewModel: ChatViewModel) -> Bool {
        switch feature {
        case .research: viewModel.searchEnabled
        case .mcp: viewModel.mcpEnabled
        case .readAloud: viewModel.readAloudEnabled
        case .transcription: viewModel.transcriptionEnabled
        case .overlay: viewModel.overlayEnabled
        case .python, .tools:
            toolNames(feature).contains { ToolRegistry.shared.tool(named: $0)?.isEnabled == true }
        }
    }

    static func set(_ feature: Feature, _ on: Bool, _ viewModel: ChatViewModel) {
        switch feature {
        case .research:
            viewModel.setSearchAndBrowsingEnabled(on)
            return
        case .mcp:
            viewModel.mcpEnabled = on
        case .readAloud:
            viewModel.readAloudEnabled = on
            if on { viewModel.adoptSpeechModels() }
        case .transcription:
            viewModel.transcriptionEnabled = on
            if on { viewModel.adoptSpeechModels() }
        case .overlay:
            viewModel.overlayEnabled = on
            if on { OverlayWarmup.runIfNeeded() }
        case .python, .tools:
            for name in toolNames(feature) { ToolRegistry.shared.tool(named: name)?.isEnabled = on }
        }
        viewModel.syncToolRegistry()
        viewModel.saveSettings()
    }
}

/// Haupt-Schalter oben auf der Seite einer Funktion.
struct FeatureSwitchCard: View {
    @ObservedObject var viewModel: ChatViewModel
    let feature: Feature

    var body: some View {
        let isOn = FeatureSwitches.isOn(feature, viewModel)
        AppCard {
            HStack(spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isOn ? L("\(feature.title): an") : L("\(feature.title): aus"))
                        .uiFont(size: 14, weight: .semibold, design: .rounded)
                    Text(feature.effect).uiFont(size: 12).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.Space.m)
                Toggle("", isOn: Binding(get: { isOn }, set: { FeatureSwitches.set(feature, $0, viewModel) }))
                    .toggleStyle(.switch)
                    .controlSize(.large)
                    .labelsHidden()
                    .accessibilityLabel(feature.title)
            }
        }
    }
}

struct FeaturesTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    /// Springt zu den Details eines Schalters (Bereich der Gruppe „Funktionen“).
    let showDetails: (SettingsTab) -> Void
    /// Werkzeug-Schalter sind nicht @Published: neu lesen nach jeder Änderung.
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            settingsSection(icon: "square.grid.2x2.fill", title: L("Funktionen"), tint: DS.Accent.emerald) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    row(.research, icon: "globe", tint: DS.Accent.cyan,
                        title: L("Web-Recherche"), subtitle: L("Suche im Netz und Webseiten lesen, für belegte Antworten"),
                        details: .search)
                    SettingsHairline()
                    row(.python, icon: "terminal", tint: DS.Accent.indigo,
                        title: Feature.python.title, subtitle: Feature.python.summary,
                        details: .tools)
                    SettingsHairline()
                    row(.tools, icon: "wrench.and.screwdriver", tint: DS.Accent.emerald,
                        title: L("Werkzeuge"), subtitle: L("Rechner, frühere Screenshots ansehen, Quiz-Karten"),
                        details: .tools)
                    SettingsHairline()
                    row(.mcp, icon: "point.3.connected.trianglepath.dotted", tint: DS.Accent.indigo,
                        title: L("MCP-Server und CLI"),
                        subtitle: viewModel.mcpServers.isEmpty
                            ? L("Eigene Werkzeuge anschließen – noch kein Server eingetragen")
                            : L("Eigene Werkzeuge anschließen – \(viewModel.mcpServers.filter(\.isEnabled).count) von \(viewModel.mcpServers.count) Servern an"),
                        details: .mcp)
                    SettingsHairline()
                    row(.readAloud, icon: "speaker.wave.2", tint: DS.Accent.indigo,
                        title: L("Vorlesen"), subtitle: L("Antworten und Karten auf dem Gerät vorlesen"),
                        details: .readAloud)
                    SettingsHairline()
                    row(.transcription, icon: "waveform", tint: DS.Accent.cyan,
                        title: L("Transkription"), subtitle: L("Diktat und Audiodateien auf dem Gerät"),
                        details: .transcription)
                    SettingsHairline()
                    row(.overlay, icon: "viewfinder", tint: DS.Accent.brand,
                        title: L("Overlay"), subtitle: L("Verso über jedem Dokument: vorlesen lassen, markieren, fragen"),
                        details: .overlay)
                }
                .id(revision)
            }
            Text(L("Ausgeschaltete Funktionen verschwinden aus dem Chat und aus dem Modell-Auftrag. Ihre Einstellungen bleiben in der Seitenleiste erreichbar."))
                .uiFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ feature: Feature, icon: String, tint: Color, title: String, subtitle: String,
                     details: SettingsTab) -> some View {
        let isOn = FeatureSwitches.isOn(feature, viewModel)
        return SettingsRow(title: title, subtitle: subtitle, icon: icon, tint: tint) {
            HStack(spacing: DS.Space.m) {
                Group {
                    Button {
                        showDetails(details)
                    } label: {
                        HStack(spacing: 2) {
                            Text(L("Details"))
                            Image(systemName: "chevron.right").uiFont(size: 9, weight: .bold)
                        }
                        .uiFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundStyle(DS.Ink.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Details zu \(title)"))
                }
                Toggle("", isOn: Binding(
                    get: { isOn },
                    set: { value in
                        FeatureSwitches.set(feature, value, viewModel)
                        revision += 1
                    }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel(title)
            }
        }
    }
}
