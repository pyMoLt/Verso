import SwiftUI

/// Einstellungen → Modelle → Modell & KI → „Hilfsmodelle (optional)“: Hintergrundmodell und Reranker.
/// Zugeklappt zeigt die Zeile, was gerade gilt.
struct HelperModelsSection: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var store = LocalRerankerStore.shared

    private var status: String {
        L("Hintergrund: \(BackgroundModelSettings.status(viewModel))") + " · " + L("Reranker: \(RerankerSettings.status(viewModel))")
    }

    var body: some View {
        SettingsDisclosureSection(title: L("Hilfsmodelle (optional)"), subtitle: status, icon: "square.stack.3d.up", isInitiallyExpanded: false) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                Text(L("Kleine Modelle für Nebenaufgaben. Ohne sie erledigt alles das Hauptmodell; Sprachmodelle zum Vorlesen und Diktieren stehen unter „Sprache & Audio“."))
                    .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HelperHeading(text: L("Hintergrundmodell"))
                BackgroundModelSettings(viewModel: viewModel)
                SettingsHairline()
                HelperHeading(text: L("Reranker"))
                RerankerSettings(viewModel: viewModel)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct HelperHeading: View {
    let text: String
    var body: some View {
        Text(text).uiFont(size: 13.5, weight: .semibold, design: .rounded).foregroundStyle(DS.Ink.primary)
            .accessibilityAddTraits(.isHeader)
            .modifier(SearchHighlight(title: text))
    }
}

// MARK: - Hintergrundmodell

struct BackgroundModelSettings: View {
    @ObservedObject var viewModel: ChatViewModel

    /// Der Server, dessen Hintergrundmodell hier eingestellt wird.
    private var index: Int? {
        let id = viewModel.backgroundProfileID ?? viewModel.activeProfileID
        return viewModel.profiles.firstIndex { $0.id == id } ?? viewModel.profiles.indices.first
    }

    static func status(_ viewModel: ChatViewModel) -> String {
        guard let main = viewModel.activeProfile else { return L("kein Server") }
        let profile = viewModel.backgroundProfile(for: main)
        let model = ChatRequestBuilder(profile: profile).model(for: .background(useBackgroundModel: true, disableThinking: false))
        if profile.id == main.id { return model == main.model ? L("wie Hauptmodell") : model }
        return "\(model) (\(profile.name))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(L("Schreibt Chat-Titel, Bildbeschreibungen und Zusammenfassungen. Antwortet es nicht, übernimmt das Hauptmodell."))
                .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let index {
                HStack(alignment: .top, spacing: DS.Space.m) {
                    labeledField(L("Server")) {
                        ServerMenu(viewModel: viewModel, selection: $viewModel.backgroundProfileID)
                    }
                    .frame(width: 210)
                    labeledField(L("Modell für Hintergrund-Aufgaben")) {
                        ModelNameField(text: $viewModel.profiles[index].backgroundJobModel,
                                       placeholder: L("Leer = \(viewModel.profiles[index].model)"),
                                       models: viewModel.cachedModelsByProfile[viewModel.profiles[index].id] ?? [],
                                       emptyOptionLabel: L("Modell des Servers verwenden (Standard)"))
                            .settingHelp(L("Spart Zeit bei Hintergrund-Jobs. Quiz und Karteikarten nutzen weiterhin immer das Haupt-Modell."))
                    }
                    .frame(maxWidth: .infinity)
                }
                .task(id: viewModel.profiles[index].id) {
                    let profile = viewModel.profiles[index]
                    if (viewModel.cachedModelsByProfile[profile.id] ?? []).isEmpty { await viewModel.loadModelsForProfile(profile) }
                }
            }
        }
    }
}

// MARK: - Reranker

/// Auswahl des Rerankers. Steht unter „Modell & KI“ und unter „Recherche“; beide zeigen dieselbe Einstellung.
struct RerankerSettings: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var store = LocalRerankerStore.shared
    @State private var serverModels: [String] = []
    @State private var serverNote: String?
    @State private var testResult: String?
    @State private var isTesting = false

    private enum Choice: Hashable { case off, mac, server }

    private var choice: Binding<Choice> {
        Binding(get: {
            guard viewModel.research.rerankerMode == .auto else { return .off }
            return viewModel.research.rerankerPlace == .mac ? .mac : .server
        }, set: { value in
            var research = viewModel.research
            research.rerankerMode = value == .off ? .off : .auto
            if value != .off { research.rerankerPlace = value == .mac ? .mac : .server }
            viewModel.research = research
            testResult = nil
        })
    }

    static func status(_ viewModel: ChatViewModel) -> String {
        let research = viewModel.research
        guard research.rerankerMode == .auto else { return L("aus") }
        switch research.rerankerPlace {
        case .mac:
            guard let model = research.localReranker, model.isInstalled else { return L("keiner geladen") }
            return model.title
        case .server:
            guard !research.rerankerModel.isEmpty, let profile = viewModel.rerankerProfile else { return L("keiner gewählt") }
            return "\(research.rerankerModel) (\(profile.name))"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Prüft bei der Websuche, welche Textstellen wirklich zur Frage passen, und sortiert Unpassendes aus. Ohne Reranker entscheidet die Vorauswahl nach Stichwörtern."))
                .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.m) {
                PillPicker(options: [Choice.off, .mac, .server], selection: choice, label: {
                    switch $0 {
                    case .off: L("Aus")
                    case .mac: L("Auf diesem Mac")
                    case .server: L("Server")
                    }
                }, compact: true)
                .accessibilityLabel(L("Reranker"))
                Spacer(minLength: 0)
                if choice.wrappedValue != .off {
                    Button(action: test) {
                        if isTesting { ProgressView().controlSize(.mini) } else { Text(L("Testen")) }
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.emerald))
                    .disabled(isTesting || viewModel.selectedReranker == nil)
                }
            }
            if let testResult {
                Text(testResult).uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            switch choice.wrappedValue {
            case .off: EmptyView()
            case .mac: localModels
            case .server: serverChoice
            }
        }
    }

    private var localModels: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: DS.Space.m, alignment: .top)], spacing: DS.Space.m) {
                ForEach(LocalRerankerID.allCases) { model in
                    RerankerCard(model: model, state: store.state(model), isUsed: viewModel.research.localReranker == model,
                                 use: { use(model) },
                                 load: { store.install(model) { if viewModel.research.localReranker?.isInstalled != true { use(model) } } },
                                 cancel: { store.cancel(model) },
                                 remove: { remove(model) })
                }
            }
            Text(L("Tempo, Genauigkeit und Speicher sind gerundete Stufen aus eigenen Messungen auf einem M5 Pro. Der Arbeitsspeicher wird eine Minute nach der letzten Suche wieder frei."))
                .uiFont(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var serverChoice: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .top, spacing: DS.Space.m) {
                labeledField(L("Server")) {
                    ServerMenu(viewModel: viewModel, selection: $viewModel.research.rerankerProfileID)
                }
                .frame(width: 210)
                labeledField(L("Reranker-Modell")) {
                    ModelNameField(text: $viewModel.research.rerankerModel, placeholder: L("z. B. Qwen3-Reranker-0.6B"),
                                   models: serverModels.map { ($0, nil) })
                }
                .frame(maxWidth: .infinity)
            }
            if let serverNote {
                Label(serverNote, systemImage: "info.circle").uiFont(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: viewModel.rerankerProfile?.id) { await loadServerModels() }
    }

    private func use(_ model: LocalRerankerID) {
        var research = viewModel.research
        research.localReranker = model
        viewModel.research = research
        testResult = nil
    }

    private func remove(_ model: LocalRerankerID) {
        if viewModel.research.localReranker == model { viewModel.research.localReranker = nil }
        Task { await store.remove(model) }
    }

    private func loadServerModels() async {
        serverModels = []
        serverNote = nil
        guard let profile = viewModel.rerankerProfile else { return }
        guard ProviderAdapters.adapter(for: profile.provider).rerankURL(base: "http://server") != nil else {
            serverNote = L("\(profile.provider.displayName) kann keine Texte nachsortieren. Nimm einen anderen Server oder einen Reranker auf diesem Mac.")
            return
        }
        do {
            let models = try await EndpointManager.fetchProviderModels(for: profile)
            guard !Task.isCancelled else { return }
            serverModels = models.filter(\.isReranker).map(\.id)
            if serverModels.isEmpty { serverNote = L("\(profile.name) meldet keinen Reranker. Lade dort einen oder nimm einen auf diesem Mac.") }
        } catch {
            guard !Task.isCancelled else { return }
            serverNote = L("\(profile.name) ist gerade nicht erreichbar.")
        }
    }

    private func test() {
        guard let reranker = viewModel.selectedReranker else { return }
        isTesting = true
        testResult = nil
        Task {
            let start = Date()
            do {
                let scores = try await reranker.scores(query: "Wo findet der Citratzyklus statt?", documents: [
                    "Der Citratzyklus läuft in der Mitochondrienmatrix ab.", "Paris ist die Hauptstadt Frankreichs.",
                ])
                let seconds = Date().timeIntervalSince(start).formatted(.number.precision(.fractionLength(1)).locale(Loc.locale))
                testResult = scores.count == 2 && scores[0] > scores[1]
                    ? L("Funktioniert: Der passende Text steht vorn (\(seconds) s).")
                    : L("Der Reranker antwortet, bewertet aber falsch. Nimm ein anderes Modell.")
            } catch {
                testResult = L("Fehler: \(UserFacingError.message(error))")
            }
            isTesting = false
        }
    }
}

/// Ein Reranker zum Laden: was er kann, was er kostet und ob er in Benutzung ist.
private struct RerankerCard: View {
    let model: LocalRerankerID
    let state: LocalRerankerStore.State
    let isUsed: Bool
    let use: () -> Void, load: () -> Void, cancel: () -> Void, remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(model.title).uiFont(size: 14, weight: .semibold, design: .rounded)
                if model == .recommended { Badge(text: L("Empfohlen"), symbol: "hand.thumbsup", tint: DS.Accent.emerald) }
            }
            Text(model.origin).uiFont(.caption2).foregroundStyle(.secondary)
            Text(model.summary).uiFont(.caption).fixedSize(horizontal: false, vertical: true)
            FlowRow(spacing: 5) {
                Badge(text: L("Genauigkeit"), symbol: nil, stars: model.accuracy)
                Badge(text: speed.text, symbol: speed.symbol)
                Badge(text: L("\(FileSize.text(Int64(model.memoryMB) * 1_000_000)) RAM"), symbol: "memorychip")
                Badge(text: model.isPrivateUseOnly ? L("\(model.license) · nur privat") : model.license, symbol: "doc.text",
                      tint: model.isPrivateUseOnly ? DS.Accent.amber : nil)
            }
            Spacer(minLength: 0)
            Divider().opacity(0.4)
            controls
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
        .overlay {
            if isUsed, state == .ready {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Ink.accent.opacity(0.6), lineWidth: 1.5)
            }
        }
    }

    private var speed: (text: String, symbol: String) {
        switch model.speed {
        case .veryFast: (L("Sehr schnell"), "hare.fill")
        case .fast: (L("Schnell"), "hare")
        case .medium: (L("Mittel"), "gauge.with.dots.needle.50percent")
        case .slow: (L("Langsam"), "tortoise")
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: DS.Space.s) {
            switch state {
            case .notInstalled:
                loadButton(model.copyOnThisMac == nil ? L("Laden · \(FileSize.text(model.download.bytes))") : L("Übernehmen (liegt schon auf diesem Mac)"))
            case .downloading(let progress):
                ProgressView(value: progress).frame(maxWidth: 110)
                Text(progress < 1 ? "\(Int(progress * 100)) %" : L("Prüfe …")).uiFont(.caption2).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(L("Abbrechen"), action: cancel).buttonStyle(SoftActionButtonStyle())
            case .ready:
                if isUsed {
                    Label(L("In Benutzung"), systemImage: "checkmark.circle.fill").uiFont(.caption, weight: .semibold).foregroundStyle(DS.Accent.emerald)
                } else {
                    Button(L("Verwenden"), action: use).buttonStyle(SoftActionButtonStyle(prominent: true))
                }
                Spacer(minLength: 0)
                Button(L("Löschen"), role: .destructive, action: remove).buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
            case .failed(let message):
                Text(message).uiFont(.caption2).foregroundStyle(DS.Accent.rose).lineLimit(3).help(message)
                Spacer(minLength: 0)
                loadButton(L("Erneut"))
            }
        }
        .frame(minHeight: 28)
    }

    private func loadButton(_ title: String) -> some View {
        Button(action: load) { Label(title, systemImage: "arrow.down.circle") }.buttonStyle(SoftActionButtonStyle(prominent: true))
    }

    private struct Badge: View {
        let text: String
        let symbol: String?
        var tint: Color?
        var stars: Int?

        var body: some View {
            HStack(spacing: 4) {
                if let stars {
                    HStack(spacing: 1) {
                        ForEach(1...3, id: \.self) { Image(systemName: $0 <= stars ? "star.fill" : "star").uiFont(size: 8.5) }
                    }
                }
                if let symbol { Image(systemName: symbol).uiFont(size: 9.5) }
                Text(text).uiFont(size: 11, weight: .medium, design: .rounded)
            }
            .foregroundStyle(tint.map { AnyShapeStyle(DS.Ink.text($0)) } ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill((tint ?? Color.secondary).opacity(0.12)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stars.map { L("\(text): \($0) von 3") } ?? text)
        }
    }
}

// MARK: - Bausteine

/// Welcher eingerichtete Server eine Aufgabe übernimmt; `nil` = derselbe wie beim Hauptmodell.
struct ServerMenu: View {
    @ObservedObject var viewModel: ChatViewModel
    @Binding var selection: UUID?

    var body: some View {
        SoftDropdownMenu(label: viewModel.profiles.first { $0.id == selection }?.name ?? L("Wie Hauptmodell"), icon: "server.rack") {
            item(L("Wie Hauptmodell (\(viewModel.activeProfile?.name ?? "–"))"), nil)
            Divider()
            ForEach(viewModel.profiles) { item($0.name, $0.id) }
        }
        .accessibilityLabel(L("Server"))
    }

    private func item(_ title: String, _ id: UUID?) -> some View {
        Button { selection = id } label: {
            if selection == id { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// Modellname zum Eintippen, mit der Liste des Servers zum Auswählen.
struct ModelNameField: View {
    @Binding var text: String
    let placeholder: String
    let models: [(id: String, contextWindow: Int?)]
    var emptyOptionLabel: String?
    var onPick: ((id: String, contextWindow: Int?)) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .uiFont(size: 12.5, design: .monospaced)

            if !models.isEmpty {
                Menu {
                    if let emptyOptionLabel {
                        Button(emptyOptionLabel) { text = "" }
                        Divider()
                    }
                    Section(L("Vom Server gemeldete Modelle (\(models.count))")) {
                        ForEach(models, id: \.id) { model in
                            Button {
                                text = model.id
                                onPick(model)
                            } label: {
                                HStack {
                                    if text == model.id { Image(systemName: "checkmark") }
                                    if let window = model.contextWindow {
                                        Text(L("\(model.id)  (\(window / 1024)k ctx)"))
                                    } else {
                                        Text(model.id)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(models.count)").uiFont(size: 10, weight: .bold, design: .rounded)
                        Image(systemName: "chevron.down").uiFont(size: 10, weight: .bold)
                    }
                    .foregroundStyle(DS.Accent.indigo)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(DS.Accent.indigo.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(L("Modell aus Server-Liste auswählen"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 30)
        .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(DS.Surface.control))
    }
}
