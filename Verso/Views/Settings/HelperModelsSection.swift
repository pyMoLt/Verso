import SwiftUI

/// Einstellungen → Server & KI: Hintergrundmodell und Reranker.
struct HelperModelsSection: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var background = LocalBackgroundModelStore.shared
    @ObservedObject private var reranker = LocalRerankerStore.shared

    var body: some View {
        settingsSection(icon: "square.stack.3d.up", title: L("Hintergrundmodell"), trailing: { StatusText(BackgroundModelSettings.status(viewModel)) }) {
            BackgroundModelSettings(viewModel: viewModel)
        }
        settingsSection(icon: "arrow.up.arrow.down", title: L("Reranker"), trailing: { StatusText(RerankerSettings.status(viewModel)) }) {
            RerankerSettings(viewModel: viewModel)
        }
    }

    /// Was gerade gilt, neben der Überschrift.
    private struct StatusText: View {
        let text: String
        init(_ text: String) { self.text = text }
        var body: some View { Text(text).uiFont(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
    }
}

// MARK: - Hintergrundmodell

struct BackgroundModelSettings: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var store = LocalBackgroundModelStore.shared
    @State private var testResult: String?
    @State private var isTesting = false

    /// Der Server, dessen Hintergrundmodell hier eingestellt wird.
    private var profile: EndpointProfile? { viewModel.activeProfile.map(viewModel.backgroundProfile) }

    static func status(_ viewModel: ChatViewModel) -> String {
        if viewModel.backgroundModelSource == .onDevice {
            guard let model = viewModel.localBackgroundModelID, model.isInstalled else { return L("keines gewählt") }
            return model.title
        }
        guard let main = viewModel.activeProfile else { return L("kein Server") }
        let profile = viewModel.backgroundProfile(for: main)
        let model = ChatRequestBuilder(profile: profile).model(for: .background(useBackgroundModel: true, disableThinking: false))
        if profile.id == main.id { return model == main.model ? L("wie Hauptmodell") : model }
        return "\(model) (\(profile.name))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Schreibt Chat-Titel, ordnet Themen zu und sammelt Glossare. Antwortet es nicht, übernimmt das Hauptmodell."))
                .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            FlowModeStrip(options: BackgroundModelSource.allCases, selection: $viewModel.backgroundModelSource, label: \.title, explanation: explanation)
                .accessibilityLabel(L("Hintergrundmodell"))
            switch viewModel.backgroundModelSource {
            case .sameEndpoint: modelField
            case .otherEndpoint:
                AdaptiveColumns {
                    labeledField(L("Server")) { ServerMenu(viewModel: viewModel, selection: $viewModel.backgroundProfileID) }
                    modelField
                }
            case .onDevice: localModels
            }
        }
        .task(id: profile?.id) {
            guard let profile, (viewModel.cachedModelsByProfile[profile.id] ?? []).isEmpty else { return }
            await viewModel.loadModelsForProfile(profile)
        }
    }

    private func explanation(_ source: BackgroundModelSource) -> String {
        switch source {
        case .sameEndpoint: L("Derselbe Server, auf Wunsch mit einem kleineren Modell.")
        case .otherEndpoint: L("Ein anderer eingerichteter Server, damit das Hauptmodell frei bleibt.")
        case .onDevice: L("Ein kleines Modell auf diesem Mac. Bilder beschreibt weiterhin das Hauptmodell.")
        }
    }

    @ViewBuilder
    private var modelField: some View {
        if let profile {
            labeledField(L("Modell für Hintergrund-Aufgaben")) {
                ModelNameField(text: viewModel.binding(for: profile).backgroundJobModel,
                               placeholder: L("Leer = \(profile.model)"),
                               models: viewModel.cachedModelsByProfile[profile.id] ?? [],
                               emptyOptionLabel: L("Modell des Servers verwenden (Standard)"))
                    .settingHelp(L("Spart Zeit bei Hintergrund-Jobs. Quiz und Karteikarten nutzen weiterhin immer das Haupt-Modell."))
            }
        }
    }

    // MARK: Auf diesem Mac

    private var recommended: LocalBackgroundModelID {
        let hardware = PowerManager.shared.hardware
        return .recommended(for: hardware.resolvedMemoryClass(for: viewModel.energy.hardwareMemoryTier), physicalGB: hardware.physicalMemoryGB)
    }

    private var localModels: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            CardGrid(items: LocalBackgroundModelID.allCases, minWidth: 250, maxColumns: 2) { model in
                ModelCard(title: model.title, isRecommended: model == recommended, summary: model.summary, license: model.license,
                          downloadBytes: model.file.bytes, state: store.state(model), isUsed: viewModel.localBackgroundModelID == model,
                          actions: .init(use: { use(model) },
                                         load: { store.install(model) { if viewModel.localBackgroundModelID?.isInstalled != true { use(model) } } },
                                         cancel: { store.cancel(model) }, remove: { remove(model) })) {
                    ModelBadge(text: "", bolts: model.speed, help: L("Tempo"))
                    ModelBadge(text: "", stars: model.accuracy, help: L("Genauigkeit"))
                    ModelBadge(text: L("\(FileSize.text(Int64(model.memoryMB) * 1_000_000)) RAM"), symbol: "memorychip")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                Text(testResult ?? L("Nach getaner Arbeit gibt das Modell den Speicher wieder frei."))
                    .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: test) { if isTesting { ProgressView().controlSize(.mini) } else { Text(L("Testen")) } }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.emerald))
                    .disabled(isTesting || viewModel.localBackgroundModelID?.isInstalled != true)
            }
        }
    }

    private func use(_ model: LocalBackgroundModelID) {
        viewModel.localBackgroundModelID = model
        testResult = nil
    }

    private func remove(_ model: LocalBackgroundModelID) {
        if viewModel.localBackgroundModelID == model { viewModel.localBackgroundModelID = nil }
        testResult = nil
        Task { await store.remove(model) }
    }

    /// Ein echter Titel mit Fach, samt Dauer.
    private func test() {
        guard let model = viewModel.localBackgroundModelID else { return }
        isTesting = true
        testResult = nil
        Task {
            let start = Date()
            do {
                let raw = try await LocalBackgroundLLMEngine.shared.complete(model, messages: [
                    LocalLLMMessage(role: "system", content: ChatViewModel.backgroundSystemPrompt),
                    LocalLLMMessage(role: "user", content: L("Warum hemmt ATP die Phosphofructokinase in der Glykolyse?") + "\n\n" +
                                    "Gib diesem Gespräch einen Titel aus 2–4 Wörtern und ordne es einem Fach zu. Antworte nur mit JSON: {\"title\": \"…\", \"subject\": \"…\"}"),
                ], maxTokens: 128, wantsJSON: true)
                let seconds = Date().timeIntervalSince(start).formatted(.number.precision(.fractionLength(1)).locale(Loc.locale))
                if let parsed = ChatViewModel.parseTitleAndSubject(raw), !parsed.title.isEmpty {
                    testResult = L("Funktioniert (\(seconds) s): „\(parsed.title)“, Fach „\(parsed.subject ?? "–")“")
                } else {
                    testResult = L("Das Modell antwortet, aber nicht im verlangten Format. Nimm ein größeres.")
                }
            } catch {
                testResult = L("Fehler: \(UserFacingError.message(error))")
            }
            isTesting = false
        }
    }
}

// MARK: - Reranker

/// Auswahl des Rerankers. Die Seite „Recherche“ verweist hierher.
struct RerankerSettings: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var store = LocalRerankerStore.shared
    @State private var serverModels: [String] = []
    @State private var serverNote: String?
    @State private var testResult: String?
    @State private var isTesting = false
    @State private var showsAllModels = false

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
            guard let model = research.localReranker, model.isInstalled else { return L("keiner gewählt") }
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
            FlowModeStrip(options: [Choice.off, .mac, .server], selection: choice, label: {
                switch $0 {
                case .off: L("Aus")
                case .mac: L("Auf diesem Mac")
                case .server: L("Server")
                }
            })
            .accessibilityLabel(L("Reranker"))
            switch choice.wrappedValue {
            case .off: EmptyView()
            case .mac: localModels
            case .server: serverChoice
            }
            if choice.wrappedValue != .off {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                    Text(testResult ?? "").uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: test) { if isTesting { ProgressView().controlSize(.mini) } else { Text(L("Testen")) } }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.emerald))
                        .disabled(isTesting || viewModel.selectedReranker == nil)
                }
            }
        }
    }

    /// Zuerst die empfohlenen und alles, was geladen oder in Benutzung ist; der Rest auf Wunsch.
    private var visibleModels: [LocalRerankerID] {
        guard !showsAllModels else { return LocalRerankerID.allCases }
        return LocalRerankerID.allCases.filter {
            [.recommended, .bgeM3CoreML].contains($0) || $0 == viewModel.research.localReranker || store.state($0) != .notInstalled
        }
    }

    private var localModels: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            CardGrid(items: visibleModels, minWidth: 250, maxColumns: 2) { model in
                ModelCard(title: model.title, isRecommended: model == .recommended, origin: model.origin, summary: model.summary, license: model.license,
                          downloadBytes: model.downloadBytes, state: store.state(model), isUsed: viewModel.research.localReranker == model,
                          actions: .init(use: { use(model) },
                                         load: { store.install(model) { if viewModel.research.localReranker?.isInstalled != true { use(model) } } },
                                         cancel: { store.cancel(model) }, remove: { remove(model) })) {
                    ModelBadge(text: model.speed.text, symbol: model.speed.symbol, help: L("Tempo: \(model.speed.text)"))
                    ModelBadge(text: "", stars: model.accuracy, help: L("Genauigkeit"))
                    ModelBadge(text: L("\(FileSize.text(Int64(model.memoryMB) * 1_000_000)) RAM"), symbol: "memorychip")
                    if model.runtime == .coreMLANE {
                        ModelBadge(text: L("Neural Engine"), symbol: "leaf", help: L("Rechnet auf der Neural Engine: schont den Akku und lässt die GPU frei."))
                    }
                }
            }
            if visibleModels.count < LocalRerankerID.allCases.count || showsAllModels {
                Button(showsAllModels ? L("Weniger zeigen") : L("Alle \(LocalRerankerID.allCases.count) Reranker zeigen")) {
                    withAnimation(.easeInOut(duration: 0.18)) { showsAllModels.toggle() }
                }
                .buttonStyle(SoftActionButtonStyle())
            }
            Text(L("Tempo, Genauigkeit und Speicher sind gerundete Stufen. Kurz nach der letzten Suche wird der Arbeitsspeicher wieder frei; wie schnell, bestimmt der Energiemodus."))
                .uiFont(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var serverChoice: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            AdaptiveColumns {
                labeledField(L("Server")) {
                    ServerMenu(viewModel: viewModel, selection: $viewModel.research.rerankerProfileID)
                }
                labeledField(L("Reranker-Modell")) {
                    ModelNameField(text: $viewModel.research.rerankerModel, placeholder: L("z. B. Qwen3-Reranker-0.6B"),
                                   models: serverModels.map { ($0, nil) })
                }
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
                                        Text(L("\(model.id) (\(window / 1024)k ctx)"))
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
                    .foregroundStyle(DS.Ink.text(DS.Accent.indigo))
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
